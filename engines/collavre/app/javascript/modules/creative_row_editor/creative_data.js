import apiQueue from '../../lib/api/queue_manager';
import creativesApi from '../../lib/api/creatives';
import { needsCreativeReconciliation, fetchReconciledCreative } from '../../lib/api/queue_reconciliation';
import { rememberAcknowledgedPosition } from '../recovered_creative_position';
import { recoverFailedCreative, needsCreativeSaveRetry } from '../failed_creative_save';
import { queuedCreativeStatus } from '../queued_creative_row';
import { initializeEditorForm } from '../creative_inline_dataset';
import { takeFailedDraft, isMarkdownSourceDraft, fillFailedDraftForm } from '../background_creative_create';
import { updateRowFromData, inlinePayloadFromTree } from '../creative_inline_payload';
import { treeRowElement, hasDatasetValue } from '../creative_row_editor_helpers';
import { setSaveStatus } from './editing_presence';
import { activateMarkdownMode, deactivateMarkdownMode, markRichMarkdown } from './markdown_mode';
import { setProgressState, updateProgressInputAvailability } from './progress_input';
import { reloadOpenMetadata } from './metadata_popup';
import { lockSlideDescription } from './slide_lock';

// Loading a creative into the shared editor form: from the row's cached
// payload, from the server, or from a failed background create's draft.

// Markdown is the canonical storage format for BOTH editors now. Which
// surface opens is decided by the persisted editor preference: only
// explicitly rich-authored Markdown reopens in Lexical; "source" and
// legacy (no preference) Markdown reopen in the advanced textarea.
// Returns whether the textarea surface is the one showing.
function loadEditorSurface(session, data, content) {
  const isMarkdown = data.content_type === 'markdown';
  const useTextarea = isMarkdown && data.markdown_editor !== 'rich';
  if (useTextarea) {
    activateMarkdownMode(session, data.markdown_source || '');
    // Also load Lexical with HTML for fallback/switching
    session.lexicalEditor.load(content, `creative-${data.id}-${Date.now()}`);
  } else {
    deactivateMarkdownMode(session);
    if (isMarkdown) {
      // Rich-authored Markdown: prime the hidden fields so a no-edit save
      // (move, progress toggle) preserves Markdown canonical instead of
      // demoting back to HTML before the first Lexical change fires.
      markRichMarkdown(session, data.markdown_source || '');
    }
    session.lexicalEditor.load(content, `creative-${data.id}-${Date.now()}`);
  }
  return useTextarea;
}

function applyProgressData(session, data) {
  const progressNumber = Number(data.progress ?? 0);
  const normalizedProgress = Number.isNaN(progressNumber) ? 0 : progressNumber;
  setProgressState(session, normalizedProgress);
  updateProgressInputAvailability(session, normalizedProgress);
  return normalizedProgress;
}

function applyPlacementData(session, data, tree) {
  // parentId convention: `data-parent-id` is always present ("" === root),
  // so this DOM fallback is unambiguous when server data lacks parent_id.
  const fallbackParent = tree?.dataset?.parentId || '';
  session.parentInput.value = data.parent_id ?? fallbackParent ?? '';
  session.beforeInput.value = '';
  session.afterInput.value = '';
  if (session.childInput) session.childInput.value = '';
}

function applyOriginData(session, data) {
  const { originIdInput, linkBtn, unlinkBtn, unconvertBtn } = session;
  const originId = data.origin_id || '';
  if (originIdInput) {
    originIdInput.value = originId;
  }
  session.originalOriginId = originId;
  if (linkBtn) linkBtn.style.display = originId ? 'none' : '';
  if (unlinkBtn) unlinkBtn.style.display = originId ? '' : 'none';
  const effectiveParent = session.parentInput.value;
  if (unconvertBtn) unconvertBtn.style.display = effectiveParent ? '' : 'none';
}

export function applyCreativeData(session, data, tree) {
  const creativeId = data?.id;
  if (!creativeId) return;
  data = recoverFailedCreative(apiQueue, data, tree);
  initializeEditorForm(session.form, session.methodInput, data);
  session.typeEditor.load(data);
  const content = data.description_raw_html || data.description || '';
  session.descriptionInput.value = content;
  // A slide never reaches Lexical or the textarea: either would drop its layout.
  const slideLocked = lockSlideDescription(session, data, content);
  const useTextarea = !slideLocked && loadEditorSurface(session, data, content);

  session.pendingSave = needsCreativeSaveRetry(apiQueue, creativeId, tree);
  // Dirty detection is HTML-based for the rich surface (compares the editor's
  // HTML projection), and Markdown-source-based for the textarea surface.
  session.originalContent = useTextarea ? (data.markdown_source || '') : content;
  session.isDirty = session.pendingSave;
  setSaveStatus(queuedCreativeStatus(tree));
  const normalizedProgress = applyProgressData(session, data);
  session.completionCascadePending = false;
  applyPlacementData(session, data, tree);
  applyOriginData(session, data);
  session.originalProgress = normalizedProgress;
  // Focus the Lexical editor whenever it is the active surface. Gating on
  // `!isMarkdown` was correct when `content_type === 'markdown'` always meant
  // the textarea surface, but rich-authored Markdown now reopens in Lexical
  // (markdown_editor === 'rich'), so use `!useTextarea` to also focus it.
  // The textarea surface focuses itself in activateMarkdownMode().
  if (slideLocked) {
    session.slideNotice?.focus();
  } else if (!useTextarea) {
    session.lexicalEditor.focus();
  }
  session.updateActionButtonStates();
  reloadOpenMetadata(session, creativeId, data);
}

function applyFetchedCreative(session, data, tree, revision) {
  if (session.currentTree !== tree || session.editorRevision !== revision) return false;
  rememberAcknowledgedPosition(tree, data);
  updateRowFromData(treeRowElement(tree), data);
  applyCreativeData(session, data, tree);
  return true;
}

export function loadCreative(session, tree) {
  if (!tree) return;
  const id = tree.dataset?.id;
  if (!id) return restoreFailedCreate(session, tree);

  // Try to use cached data from the row first for instant loading
  // BUT only if we have actual content in the dataset
  // We must check the DOM element directly because inlinePayloadFromTree defaults missing values
  const row = treeRowElement(tree);
  const hasDescription = hasDatasetValue(row, 'descriptionRawHtml') || hasDatasetValue(row, 'descriptionHtml');
  const hasProgress = hasDatasetValue(row, 'progressValue');

  const inlineData = inlinePayloadFromTree(tree);
  const revision = ++session.editorRevision;
  // Bind the shared form before exposing it, even while a fresh read is pending.
  applyCreativeData(session, inlineData, tree);

  // CRITICAL: Require BOTH description AND progress to be present in the dataset
  // If either is missing, inlinePayloadFromTree defaults it (e.g. progress=0),
  // which would overwrite the real value on the server if we saved it.
  if (inlineData && inlineData.id && hasDescription && hasProgress && !needsCreativeReconciliation(apiQueue, id, row)) {
    console.log('✅ Using cached data for creative', id, '- NO API CALL');
    return;
  }

  // Fallback: if no cached data or incomplete data, fetch from API
  // This happens for lazily loaded children or rows without inline_editor_payload
  console.warn('⚠️ Incomplete or missing cached data for creative', id, '- making API call');
  fetchReconciledCreative(apiQueue, id, row, {
    fetch: id => creativesApi.get(id),
    apply: data => applyFetchedCreative(session, data, tree, revision),
  });
}

// A row whose background create failed reopens as a new creative holding
// the rejected draft, so closing or Enter retries the create.
function restoreFailedCreate(session, tree) {
  const draft = takeFailedDraft(tree);
  if (!draft) return;
  session.typeEditor.load();
  resetOriginTracking(session);
  if (isMarkdownSourceDraft(draft.snapshot)) activateMarkdownMode(session, draft.snapshot.markdownSource); else deactivateMarkdownMode(session);
  fillFailedDraftForm(session.form, tree, draft, session);
  session.lexicalEditor.load(draft.snapshot.content, `new-${Date.now()}`);
  setProgressState(session, draft.snapshot.progress);
  updateProgressInputAvailability(session, draft.snapshot.progress);
  session.originalProgress = 0;
  // A new creative always saves on close, so the draft just has to read as unsaved.
  session.isDirty = true;
  session.pendingSave = true;
  setSaveStatus('pending');
  session.updateActionButtonStates();
}

export function resetOriginTracking(session) {
  if (session.originIdInput) session.originIdInput.value = '';
  session.originalOriginId = '';
  if (session.linkBtn) session.linkBtn.style.display = '';
  if (session.unlinkBtn) session.unlinkBtn.style.display = 'none';
}
