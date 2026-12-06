import apiQueue from '../../lib/api/queue_manager';
import creativesApi from '../../lib/api/creatives';
import { retryFailedCreativeBeforeSave } from '../failed_creative_save';
import { cacheSavedMarkdownSource } from '../queued_creative_row';
import { trackNewRowSave, releaseFailedRows } from '../background_creative_create';
import { progressBaselineValueFrom } from '../creative_progress';
import {
  applyCreativeSaveResponse, captureDirectCreativeSaveSnapshot,
  creativeSaveSnapshotIsEmpty, resetCreativeSaveState,
} from '../creative_save_state';
import { setSaveStatus } from './editing_presence';
import { syncMarkdownToForm } from './markdown_mode';
import { readProgressValue, progressValueChanged, suspendProgressInputs } from './progress_input';
import { waitForUploads } from './upload_state';
import { refreshRow, refreshChildren } from './tree_refresh';
import { adoptCreatedTree } from './row_creation';

// The direct (blocking) save: submits the shared form itself rather than
// queueing a PATCH, and is what new rows, structure moves and close-on-flush
// use.

function captureDirectSnapshot(session) {
  if (session.markdownMode) syncMarkdownToForm(session);

  const persistProgress = progressValueChanged(session), progress = persistProgress ? readProgressValue(session) : progressBaselineValueFrom(session.originalProgress);
  return captureDirectCreativeSaveSnapshot({
    markdownMode: session.markdownMode, markdownContent: session.markdownTextarea?.value,
    htmlContent: session.descriptionInput.value, contentType: session.contentTypeInput?.value,
    markdownSource: session.markdownSourceInput?.value,
    markdownEditor: session.markdownEditorInput?.value,
    progress,
    persistProgress,
    originId: session.originIdInput?.value, creativeType: session.typeEditor.value,
  });
}

function parseSaveBody(text) {
  try { return text ? JSON.parse(text) : {}; } catch (e) { return {}; }
}

function applySavedMarkdown(session, save, data) {
  const { markdownTextarea } = session;
  const applied = applyCreativeSaveResponse(save.snapshot, data, {
    applyCachedMarkdownSource: cacheSavedMarkdownSource(save.tree),
    currentMarkdownSource: session.markdownMode ? markdownTextarea?.value : undefined,
    applyCurrentMarkdownSource: (source) => {
      markdownTextarea.value = source;
      syncMarkdownToForm(session);
    },
  });
  return session.typeEditor.acknowledgeSave(applied.snapshot, data, session.currentTree, save.tree);
}

function resetAfterSave(session, snapshot) {
  const reset = resetCreativeSaveState(snapshot, {
    content: session.markdownMode ? (session.markdownTextarea?.value || '') : session.descriptionInput.value,
    progress: readProgressValue(session),
    originId: session.originIdInput?.value || '', creativeType: session.typeEditor.selectedValue,
  }, session.isDirty);
  session.originalContent = reset.originalContent;
  if (reset.originalProgress !== undefined) session.originalProgress = reset.originalProgress;
  session.originalOriginId = reset.originalOriginId;
  session.isDirty = reset.isDirty;
}

function adoptSaveResult(session, save, data) {
  const { tree, method } = save;
  if (method === 'POST' && data.id) {
    session.form.action = `/creatives/${data.id}`;
    session.methodInput.value = 'patch';
    session.form.dataset.creativeId = data.id;
    adoptCreatedTree(session, tree, data, { parentId: save.sentParentId, fallbackRow: session.currentRowElement });
  } else if (method === 'PATCH') {
    refreshRow(tree);
  }
  if (save.cascadeProgressUpdate && tree) {
    refreshChildren(tree);
    session.completionCascadePending = false;
  }
}

function deleteRemovedAttachments(session) {
  const { lexicalEditor } = session;
  if (lexicalEditor && typeof lexicalEditor.getDeletedAttachments === 'function') {
    const deletedIds = lexicalEditor.getDeletedAttachments();
    if (deletedIds && deletedIds.length > 0) {
      deletedIds.forEach(session.deleteAttachment);
    }
  }
}

function applySavedData(session, save, data) {
  resetAfterSave(session, applySavedMarkdown(session, save, data));
  adoptSaveResult(session, save, data);
  deleteRemovedAttachments(session);
  session.updateActionButtonStates();
  // Only announce "saved" when the current buffer still matches what we
  // just persisted. Text edits during the in-flight save keep isDirty
  // true; a non-text change (e.g. a second progress toggle) re-arms
  // pendingSave while this early-returns on the shared promise. Either
  // means the latest value isn't persisted, so show "pending".
  save.applySaveStatus((session.isDirty || session.pendingSave) ? 'pending' : 'saved');
}

// Build and run the persist request under the queue's single-flight
// guard: runExclusive cancels any pending debounce, invokes performSave,
// and (only when it returns a request for non-empty content) holds the
// in-flight state until that request settles. Returning null keeps the
// queue idle without ever flipping the in-flight flag.
function performSave(session, tree) {
  const { form } = session;
  const snapshot = captureDirectSnapshot(session);
  if (creativeSaveSnapshotIsEmpty(snapshot)) {
    session.pendingSave = false;
    // Nothing to persist — don't strand the "pending" label set above.
    if (tree === session.currentTree) setSaveStatus('');
    return null;
  }

  // The parent this request is sent with: a reparent while the save waited
  // on its anchor changed the form, so the pre-wait argument is stale.
  const method = session.methodInput.value === 'patch' ? 'PATCH' : 'POST', sentParentId = session.parentInput.value;
  session.pendingSave = false;
  if (!form.action) return null;
  // Only reflect this save's outcome while the editor is still bound to the
  // creative it started on. If the user navigates to another row mid-flight
  // (move() reattaches the shared #inline-save-status span to the new row),
  // a late completion must not mislabel the newly opened row.
  const applySaveStatus = function (state) {
    if (tree === session.currentTree) setSaveStatus(state);
  };
  applySaveStatus('saving');

  const save = { tree, method, sentParentId, snapshot, applySaveStatus, cascadeProgressUpdate: session.completionCascadePending };
  const restoreProgressInputs = suspendProgressInputs(session, snapshot.persistProgress);

  return creativesApi.save(form.action, method, form).then(function (r) {
    if (!r.ok) {
      applySaveStatus('error');
      return session.typeEditor.failed(r);
    }
    return r.text().then(parseSaveBody).then((data) => applySavedData(session, save, data));
  }).catch(function (err) {
    // Preserve existing rejection propagation; only surface save status.
    applySaveStatus('error');
    throw err;
  }).finally(restoreProgressInputs);
}

// `parentId` is kept for callers' symmetry with requestSave(); the request
// reads the parent from the form when it is sent.
export function saveForm(session, tree, parentId) {
  // Reflect the in-flight save immediately, *before* awaiting pending uploads.
  // Direct-save callers (progress checkbox, structure moves) bypass
  // scheduleSave(), so without this an attachment upload still in flight would
  // let the toolbar keep a stale "saved" label for the whole upload window.
  // Gated on the editor still being bound to this row (mirrors applySaveStatus).
  if (tree === session.currentTree && (session.pendingSave || session.saveQueue.saving || session.isDirty)) setSaveStatus('pending');
  const run = () => performSave(session, tree);
  return trackNewRowSave(tree, Promise.all([waitForUploads(session), retryFailedCreativeBeforeSave(apiQueue, session.form.dataset.creativeId, () => session.queueSaveIfDirty(tree), tree)]).then(function () {
    // Waiting for the previous row's id counts as saving, so an Enter
    // meanwhile joins this save rather than POSTing the row again.
    return session.saveQueue.runExclusive(() => session.applyDeferredAnchor(tree)?.then(run) ?? run());
  }).finally(() => releaseFailedRows(tree)));
}
