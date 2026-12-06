import apiQueue from '../../lib/api/queue_manager';
import { queuedCreativePosition } from '../recovered_creative_position';
import { updateQueuedCreativeRow, queuedCreativeCompletion, enqueueCreativeSnapshot, cacheSavedMarkdownSource } from '../queued_creative_row';
import {
  applyCreativeSaveResponse, captureQueuedCreativeSaveSnapshot,
  creativeSaveSnapshotIsEmpty, resetCreativeSaveState,
} from '../creative_save_state';
import { setSaveStatus } from './editing_presence';
import { syncMarkdownToForm } from './markdown_mode';
import { readProgressValue, progressValueChanged } from './progress_input';
import { waitForUploads } from './upload_state';
import { refreshRow, refreshChildren } from './tree_refresh';

// The autosave path: edits to a persisted creative are queued as PATCHes on
// the api queue, so UI operations proceed without waiting for the server.

export function requestSave(session, tree = session.currentTree, parentId = session.parentInput.value) {
  if (session.form.dataset.creativeId && session.typeEditor.value === undefined && !session.saveQueue.saving) {
    return persistQueuedSave(session, tree);
  }
  return session.saveForm(tree, parentId);
}

export function scheduleSave(session, { immediate = false } = {}) {
  session.editorRevision += 1;
  // Skip scheduling save for already-destroyed creatives
  const creativeId = session.form.dataset?.creativeId;
  if (creativeId && session.destroyedCreativeIds.has(String(creativeId))) return;

  session.pendingSave = true;
  // A prior "saved"/"failed" label would otherwise claim the freshly edited
  // buffer is persisted during the 5s debounce window, so reflect the pending
  // save the moment the buffer diverges from what was last stored. The request
  // hasn't started yet, so this is "pending" (waiting), not "saving". Gate on
  // pendingSave (just set true), not isDirty: structure-only changes (level
  // up/down, reorder) schedule a save without setting isDirty, and must not
  // keep showing the previous "saved" label.
  setSaveStatus('pending');
  if (!immediate) return session.saveQueue.schedule(() => requestSave(session));
  const tree = session.currentTree;
  session.saveQueue.runImmediately(
    // The earlier save can acknowledge the type while the body stays dirty.
    () => tree === session.currentTree && (session.typeEditor.value !== undefined || session.isDirty) && requestSave(session, tree),
    () => { if (tree === session.currentTree) setSaveStatus('error'); });
}

export function captureBufferSnapshot(session, contentType = session.contentTypeInput?.value) {
  if (session.markdownMode) syncMarkdownToForm(session);
  return captureQueuedCreativeSaveSnapshot({
    content: session.descriptionInput.value,
    contentType,
    markdownSource: session.markdownSourceInput?.value,
    markdownEditor: session.markdownEditorInput?.value,
    progress: readProgressValue(session),
    persistProgress: progressValueChanged(session),
    originId: session.originIdInput?.value,
  });
}

/**
 * Queue save if content has been modified
 * This allows UI operations to proceed without waiting for API response
 * IMPORTANT: Waits for pending uploads to complete before queueing
 * @param {Element} tree - The tree element whose row should be updated (defaults to currentTree)
 */
export async function persistQueuedSave(session, tree = session.currentTree) {
  try { return await queueSaveIfDirty(session, tree); } catch (error) {
    tree.dataset.saveState = 'error';
    setSaveStatus('error');
    return { ok: false };
  }
}

// Build request body
// Note: before_id and after_id must be top-level params, not nested under creative[]
// because CreativesController reads params[:before_id] and params[:after_id] for positioning
function queuedSaveBody(session, snapshot, position) {
  const body = {
    'creative[description]': snapshot.content,
    'creative[content_type_input]': snapshot.contentType
  };
  if (snapshot.contentType === 'markdown') {
    body['creative[markdown_source]'] = snapshot.markdownSource;
    if (snapshot.markdownEditor) {
      body['creative[markdown_editor]'] = snapshot.markdownEditor;
    }
  }

  if (snapshot.persistProgress) {
    body['creative[progress]'] = snapshot.progress;
  }

  Object.assign(body, position);
  body['creative[origin_id]'] = snapshot.originId;
  if (session.historyAnchorInput?.value) body.history_anchor_id = session.historyAnchorInput.value;
  if (session.changeGroupTokenInput?.value) body.change_group_token = session.changeGroupTokenInput.value;
  return body;
}

// Capture deleted attachments to delete AFTER successful save
// Store as data (not callback) so it can be serialized to localStorage
function deletedAttachmentIdsFor(session) {
  const { lexicalEditor } = session;
  let deletedAttachmentIds = null;
  if (lexicalEditor && typeof lexicalEditor.getDeletedAttachments === 'function') {
    deletedAttachmentIds = lexicalEditor.getDeletedAttachments();
    // Only include if there are actual IDs to delete
    if (deletedAttachmentIds && deletedAttachmentIds.length === 0) {
      deletedAttachmentIds = null;
    }
  }
  return deletedAttachmentIds;
}

function applyQueuedMarkdownResponse(session, save, data) {
  const { markdownTextarea } = session;
  const canApplyToCurrentEditor = session.form.dataset.creativeId === save.creativeId
    && session.markdownMode
    && markdownTextarea;
  const applied = applyCreativeSaveResponse(save.snapshot, data, {
    currentMarkdownSource: canApplyToCurrentEditor ? markdownTextarea.value : undefined,
    applyCurrentMarkdownSource: (source) => {
      markdownTextarea.value = source;
      syncMarkdownToForm(session);
    },
    applyCachedMarkdownSource: cacheSavedMarkdownSource(save.tree),
  });
  if (canApplyToCurrentEditor && applied.currentApplied) {
    session.originalContent = applied.snapshot.content;
  }
}

// Queue the save request
// Store deletedAttachmentIds as data, not as callback, so it can be serialized
// Capture per-enqueue values for the onSuccess closure so concurrent edits
// on a different creative don't get clobbered when the response comes back.
function enqueueQueuedSave(session, save) {
  const { tree, creativeId, snapshot } = save;
  const deletedAttachmentIds = deletedAttachmentIdsFor(session);
  const cascade = session.completionCascadePending;
  session.completionCascadePending = false;
  const complete = queuedCreativeCompletion(tree, () => {
    if (cascade) refreshChildren(tree);
    if (session.form.dataset.creativeId === creativeId) setSaveStatus(session.isDirty || session.pendingSave ? 'pending' : 'saved');
  }, refreshRow, snapshot.persistProgress);
  if (session.form.dataset.creativeId === creativeId) setSaveStatus('pending');
  enqueueCreativeSnapshot(apiQueue, {
    path: `/creatives/${creativeId}`,
    method: 'PATCH',
    body: save.body,
    dedupeKey: `creative_${creativeId}`,
    deletedAttachmentIds: deletedAttachmentIds,  // Store as data for serialization
    onSuccess: function (data) {
      if (!complete(data)) return;
      if (!save.isMarkdownSave) return;
      applyQueuedMarkdownResponse(session, save, data);
    }
  }, complete, tree);
}

function skipQueuedSave(session, creativeId) {
  // Skip save for already-destroyed creatives (prevents 404 after deletion)
  if (!session.destroyedCreativeIds.has(String(creativeId))) return false;
  session.isDirty = false;
  session.pendingSave = null;
  return true;
}

export async function queueSaveIfDirty(session, tree = session.currentTree) {
  // Check both isDirty (text changes) and pendingSave (progress/structure changes)
  if (!session.isDirty && !session.pendingSave) return;

  const creativeId = session.form.dataset?.creativeId;
  if (!creativeId || skipQueuedSave(session, creativeId)) return;

  // CRITICAL: Capture ALL values BEFORE awaiting, because the editor may switch
  // to a different creative while we're waiting for uploads
  // Both editor surfaces persist Markdown now. The textarea surface
  // (markdownMode) syncs its value to the hidden fields here; the rich
  // surface already kept them current via onLexicalChange/applyCreativeData.
  let snapshot = captureBufferSnapshot(session);
  const isMarkdownSave = snapshot.contentType === 'markdown';
  const position = queuedCreativePosition(tree);
  if (creativeSaveSnapshotIsEmpty(snapshot)) {
    session.pendingSave = false;
    return;
  }

  // CRITICAL: Wait for uploads to complete before queueing
  // But we already captured the values above, so switching editors won't affect us
  if (session.uploadsPending) await waitForUploads(session);

  // If we are still on the same creative (e.g. move awaited us), refresh the content
  // This ensures we capture the final HTML with signed IDs instead of blob URLs.
  // Markdown saves regenerate description from creative[markdown_source] server-side,
  // so we must re-sync and re-capture the latest textarea value too — otherwise edits
  // made during the upload wait get overwritten by the stale pre-wait source.
  if (session.form.dataset.creativeId === creativeId) snapshot = captureBufferSnapshot(session, snapshot.contentType);

  const body = queuedSaveBody(session, snapshot, position);
  updateQueuedCreativeRow(tree, snapshot);
  enqueueQueuedSave(session, { tree, creativeId, snapshot, body, isMarkdownSave });

  const reset = resetCreativeSaveState(snapshot);
  session.originalContent = session.markdownMode ? snapshot.markdownSource : reset.originalContent;
  if (reset.originalProgress !== undefined) session.originalProgress = reset.originalProgress;
  session.isDirty = reset.isDirty;
  session.pendingSave = reset.pendingSave;
  session.saveQueue.cancelTimer();
}
