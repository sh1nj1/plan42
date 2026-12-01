import { updateRemovalButtons, destroyedEventDetail, promotesChildrenToRoot as removalPromotesChildren, shouldRefreshRemovalParent } from './creative_removal'
import { needsCreativeReconciliation, fetchReconciledCreative } from '../lib/api/queue_reconciliation'
import { queuedCreativePosition, rememberAcknowledgedPosition } from './recovered_creative_position'
import { recoverFailedCreative, retryFailedCreativeBeforeSave, needsCreativeSaveRetry } from './failed_creative_save'
import { updateQueuedCreativeRow, revealCreativeRow, queuedCreativeCompletion, queuedCreativeStatus, enqueueCreativeSnapshot, cacheSavedMarkdownSource, rowRefreshGuard } from './queued_creative_row'
import { copyEditorIcons, initializeEditorForm, nextEditorTree } from './creative_inline_dataset'
import { CreativeTypeEditor } from './creative_type_editor'
import { trackCreate, postNewCreative, deferRowAnchor, dropDeferredAnchor, takeDeferredAnchor, takeFailedDraft, createEditTickets, isMarkdownSourceDraft, fillFailedDraftForm, takeRetryDeletedIds, releaseFailedRows, holdRenderForCreates, trackNewRowSave, warnBeforeUnload, purgeOnUnload } from './background_creative_create'
import { bindPersistedTree } from './persisted_creative_tree'
import creativesApi from '../lib/api/creatives'
import apiQueue from '../lib/api/queue_manager'
import { $getSelection } from 'lexical'
import { isSelectionAtDocumentStart, isSelectionAtDocumentEnd } from '../lib/lexical/selection_boundary'
import { createInlineEditor } from './lexical_inline_editor'
import { markdownCreativeCommandRange, openCreativeLinkPicker } from './creative_link_picker'
import { renderCreativeTree, dispatchCreativeTreeUpdated } from '../creatives/tree_renderer'
import { isProgressComplete, progressBaselineValueFrom, progressValueChangedFrom } from './creative_progress'
import { renderMarkdown } from '../lib/utils/markdown'
import { restoreRowDraggable } from '../components/creative_tree_row_document_view'
import { CreativeSaveQueue } from './creative_save_queue'
import { isHtmlEmpty } from './html_content_empty'
import {
  applyCreativeSaveResponse, captureDirectCreativeSaveSnapshot, captureQueuedCreativeSaveSnapshot,
  creativeSaveSnapshotIsEmpty, resetCreativeSaveState,
} from './creative_save_state'
import { createListenerRegistry } from './dom_listener_registry'
import { createDelegatedClickHandler } from './creative_row_editor_delegated_clicks'
import { confirmDialog, alertDialog } from '../lib/utils/dialog'
import { serverErrorMessage } from '../lib/api/api_error'
import yaml from 'js-yaml'
import {
  treeRowElement, hasDatasetValue, readRowLevel, editorPaddingForLevel,
} from './creative_row_editor_helpers'
import {
  creativeTreeElement,
  creativeIdFrom,
  siblingTreeRow,
  siblingOrderingForRow,
  treeContainerElement,
  nodeAfterTreeBlock,
  normalizeRowNode,
  childrenContainerForTree,
  ensureChildrenContainer,
  expandChildrenContainer,
  moveTreeBlock,
  listAllTreeNodes,
  findPreviousTree,
  getTreeLevel,
  updateTreeLevels,
  setTreeLevel,
  removeTreeElement,
} from './creative_tree_dom'
import {
  updateRowFromData,
  inlinePayloadFromTree,
} from './creative_inline_payload'
import { hideTreeEmptyState } from './creative_tree_empty_state'
// Import Stimulus application from the global window (set by host app)
const application = window.Stimulus

let initialized = false;
// The template node the current editor session was built against. Workspace
// frame swaps replace the template without firing turbo:load, so the session
// must be rebuilt whenever a different template node is in the document.
let activeTemplate = null;
let destroyActiveEditor = null;
// Frame-only swaps rebuild the session (see initializeCreativeRowEditor)
// without the outgoing session ever calling hideCurrent()/move(), so the
// editing ping interval it may have started has no other path to stop.
let stopActiveEditingPing = null;
const globalListeners = createListenerRegistry();

function teardownEditorSession() {
  globalListeners.releaseAll();
  if (stopActiveEditingPing) {
    try {
      stopActiveEditingPing();
    } catch (e) {
      console.error('CreativeRowEditor: Failed to stop editing ping', e);
    }
    stopActiveEditingPing = null;
  }
  if (destroyActiveEditor) {
    try {
      destroyActiveEditor();
    } catch (e) {
      console.error('CreativeRowEditor: Failed to destroy inline editor', e);
    }
    destroyActiveEditor = null;
  }
  activeTemplate = null;
}

function deleteAttachment(signedId, { keepalive = false } = {}) {
  if (!signedId) return;
  const csrfToken = document.querySelector('meta[name="csrf-token"]')?.content;
  fetch(`/attachments/${signedId}`, {
    method: 'DELETE',
    headers: {
      'X-CSRF-Token': csrfToken,
    },
    keepalive,
  }).catch(err => console.error('Error deleting attachment:', err));
}

export function initializeCreativeRowEditor() {
  // Rebuild the session on every call: the Stimulus wrapper controller
  // reconnects whenever the workspace center frame swaps its content, which
  // is the only lifecycle signal for non-promoted frame navigations.
  setupEditorSession();
  if (initialized) return;
  initialized = true;

  document.addEventListener('turbo:load', setupEditorSession);
}

function setupEditorSession() {
    const template = document.getElementById('inline-edit-form');
    if (template && template === activeTemplate) return;
    teardownEditorSession();
    if (!template) return;
    activeTemplate = template;

    initializeEventListeners();

    // Listen for attachment deletions from queue manager
    globalListeners.add(window, 'api-queue-attachments-deleted', (event) => {
      const attachmentIds = event.detail?.attachmentIds;
      if (attachmentIds && attachmentIds.length > 0) {
        attachmentIds.forEach(deleteAttachment);
      }
    });

    // Listen for failed requests to prevent silent data loss
    globalListeners.add(window, 'api-queue-request-failed', (event) => {
      const { item, error } = event.detail;
      console.error('Queue request failed permanently:', item, error);

      // Alert the user
      // In a real app, use a toast notification. For now, alert is safe.
      // Suppress 404 errors for PATCH requests, as this likely means the item was deleted
      // and we don't need to alert the user about it.
      const is404 = (error && error.status === 404) || (error && error.toString().includes('404'));
      const isPatch = item && item.method === 'PATCH';

      if (!(is404 && isPatch)) {
        // Prefer the server's own error message (e.g. "Description cannot be
        // changed directly for GitHub synced content") and fall back to the
        // generic copy only when the failure carries no usable payload.
        const serverMessage = serverErrorMessage(error);
        alertDialog(serverMessage || 'Failed to save changes. Please check your connection and try again.');
      }

      // If the failed item matches the current creative, mark it as dirty so it can be retried.
      // Match the id exactly — a substring test (e.g. path.includes("23")) also matches
      // "/creatives/123", flagging the wrong row's toolbar as failed.
      const failedCreativeId = (item.path.match(/\/creatives\/(\d+)/) || [])[1];
      const failedTree = document.getElementById(`creative-${failedCreativeId}`);
      if (failedTree) failedTree.dataset.saveState = 'error';
      if (form.dataset.creativeId && failedCreativeId === form.dataset.creativeId) {
        console.log('Restoring dirty state for current creative');
        isDirty = true;
        pendingSave = true;
        setSaveStatus('error');
        updateActionButtonStates();
      }
    });

    // ... rest of initialization

    // Reflect the inline editor's save lifecycle in the toolbar row.
    // Plain JS controller can't call the i18n `t()` helper, so the localized
    // strings are carried on the span's data-* attributes (set in the ERB).
    // state: 'pending' | 'saving' | 'saved' | 'error' | '' (cleared).
    // 'pending' = dirty, waiting out the debounce; 'saving' = request in flight.
    function setSaveStatus(state) {
      const el = document.getElementById('inline-save-status');
      if (!el) return;
      const label = state ? el.dataset[`label${state.charAt(0).toUpperCase()}${state.slice(1)}`] : '';
      el.textContent = label || '';
      el.dataset.state = state || '';
    }

    const form = document.getElementById('inline-edit-form-element');
    const descriptionInput = document.getElementById('inline-creative-description');
    const editorContainer = template.querySelector('[data-lexical-editor-root]');
    const progressInput = document.getElementById('inline-creative-progress');
    const progressValue = document.getElementById('inline-progress-value');
    const progressCompleteLabel = progressInput?.dataset.completeLabel || 'Complete';
    const progressIncompleteLabel = progressInput?.dataset.incompleteLabel || 'Incomplete';
    const progressHiddenInput = document.querySelector('input[type="hidden"][name="creative[progress]"]');
    const upBtn = document.getElementById('inline-move-up');
    const downBtn = document.getElementById('inline-move-down');
    const addBtn = document.getElementById('inline-add');
    const levelDownBtn = document.getElementById('inline-level-down');
    const levelUpBtn = document.getElementById('inline-level-up');
    const deletePopupToggle = document.getElementById('inline-delete-popup-toggle');
    const archiveBtn = document.getElementById('inline-archive');
    const deleteBtn = document.getElementById('inline-delete');
    const deleteWithChildrenBtn = document.getElementById('inline-delete-with-children');
    const linkBtn = document.getElementById('inline-link');
    const unlinkBtn = document.getElementById('inline-unlink');
    const unconvertBtn = document.getElementById('inline-unconvert');
    const closeBtn = document.getElementById('inline-close');
    const methodInput = document.getElementById('inline-method');
    const parentInput = document.getElementById('inline-parent-id');
    const beforeInput = document.getElementById('inline-before-id');
    const afterInput = document.getElementById('inline-after-id');
    const childInput = document.getElementById('inline-child-id');
    const originIdInput = document.getElementById('inline-origin-id');
    const historyAnchorInput = document.getElementById('inline-history-anchor-id');
    const changeGroupTokenInput = document.getElementById('inline-change-group-token');
    const metadataBtn = document.getElementById('inline-metadata-btn');
    const metadataPopup = document.getElementById('metadata-popup');
    const metadataEditor = document.getElementById('metadata-yaml-editor');
    const metadataSaveBtn = document.getElementById('metadata-save-btn');
    const metadataCloseBtn = document.getElementById('metadata-popup-close');

    // Markdown editor elements
    const contentTypeInput = document.getElementById('inline-content-type');
    const markdownEditorInput = document.getElementById('inline-markdown-editor');
    const markdownSourceInput = document.getElementById('inline-markdown-source');
    const markdownWrapper = document.getElementById('markdown-editor-wrapper');
    const markdownTextarea = document.getElementById('markdown-editor-textarea');
    const markdownPreview = document.getElementById('markdown-preview');
    const toggleMarkdownBtn = document.getElementById('inline-toggle-markdown');
    let markdownMode = false;
    let markdownPreviewTimer = null;

    let lexicalEditor = null;
    if (editorContainer) {
      try {
        lexicalEditor = createInlineEditor(editorContainer, {
          onChange: onLexicalChange,
          onKeyDown: handleEditorKeyDown,
          onEnterKey: handleEditorEnterKey,
          onUploadStateChange: handleUploadStateChange
        });
        destroyActiveEditor = () => {
          typeEditor.dispose();
          if (lexicalEditor && typeof lexicalEditor.destroy === 'function') lexicalEditor.destroy();
        };
      } catch (e) {
        console.error('CreativeRowEditor: Failed to create inline editor', e);
      }
    }

    // Initialize queue with current user ID to prevent cross-account data leakage
    try {
      const currentUserId = document.body.dataset.currentUserId;
      if (apiQueue) {
        apiQueue.initialize(currentUserId);
        apiQueue.start();
      } else {
        console.error('CreativeRowEditor: apiQueue is undefined');
      }
    } catch (e) {
      console.error('CreativeRowEditor: Error initializing apiQueue:', e);
    }

    let currentTree = null;
    let currentRowElement = null;
    // Owns the autosave request lifecycle: the debounce timer and the
    // single-flight guard around the in-flight request. `pendingSave` /
    // `isDirty` remain the editor's dirty-tracking flags (what changed), while
    // the queue governs when the request runs. See creative_save_queue.js.
    const saveQueue = new CreativeSaveQueue();
    let pendingSave = false;
    let uploadsPending = false;
    let uploadCompletionPromise = null;
    let resolveUploadCompletion = null;
    let addNewInProgress = false;
    // hideCurrent() clears currentTree and hides the shared form before its
    // close save settles. Without a separate transition guard, that temporary
    // "no editor" state lets another row or Add reuse the form while the old
    // save still owns its completion and recovery callbacks.
    let closeSaveInProgress = false;
    const editTickets = createEditTickets();
    let originalContent = '';
    let originalProgress = 0;
    let originalOriginId = '';
    let isDirty = false;
    let editorRevision = 0;
    let completionCascadePending = false;
    let editingPingInterval = null;

    function stopEditingPing() {
      if (editingPingInterval) {
        clearInterval(editingPingInterval);
        editingPingInterval = null;
      }
    }

    // Announces that a creative is being edited and keeps re-announcing it: the
    // sync controller expires the lock when the pings stop, so a single event
    // is not enough. Every path that puts the editor on a persisted row must go
    // through this.
    function startEditingPresence(creativeId) {
      const parsedId = parseInt(creativeId, 10);
      if (Number.isNaN(parsedId)) return;
      const announce = () => document.dispatchEvent(new CustomEvent('creative-editing:start', {
        detail: { creativeId: parsedId }
      }));
      announce();
      stopEditingPing();
      editingPingInterval = setInterval(announce, 3000);
    }

    // Clean up editing ping on Turbo navigation to prevent interval leak
    globalListeners.add(document, 'turbo:before-cache', () => stopEditingPing());
    // A render flushes the open row's edits; when that fails and the user keeps
    // them, the row holds later renders too, as long as they stay unsaved. A
    // chosen type alone is worth saving, as saveForm() would.
    let keptUnsavedTree = null;
    const flushOpenRow = (target, tree = currentTree) => (isDirty || pendingSave) && target.contains(tree) && !creativeSaveSnapshotIsEmpty({ ...captureBufferSnapshot(), creativeType: typeEditor.value }) ? saveForm(tree, parentInput.value).then(isFailedSaveResult, () => true).then((failed) => ((keptUnsavedTree = failed ? tree : null), failed)) : null;
    const openRow = { flush: flushOpenRow, keptUnsaved: (target) => !!keptUnsavedTree && keptUnsavedTree === currentTree && (isDirty || pendingSave) && target.contains(currentTree), keep: () => !editingPingInterval && currentTree && startEditingPresence(form.dataset.creativeId), release: (target) => purgeOpenDraft(target) };
    // Closing is a later edit request too: a click still waiting on a pending
    // create must not reopen the editor after it.
    const closeByUser = (event) => editTickets.take() && hideCurrent(event);
    // So is an action confirmed on the open row: the waiting click must not move
    // the editor while the dialog is up, or the action would hit the wrong row.
    const confirmForCurrent = (message, options) => editTickets.take() && confirmDialog(message, options);
    // Discarding the open new row's draft also deletes the uploads removed from
    // it since it opened: nothing on the server refers to them. A saved row's
    // removed uploads stay, as its saved content still does.
    const purgeOpenDraft = (target, remove = deleteAttachment) => !form.dataset.creativeId && target.contains(currentTree) && lexicalEditor.getDeletedAttachments?.().forEach((id) => remove(id));
    const holdRender = (event) => holdRenderForCreates(event, () => confirmDialog(form.dataset.discardFailedDraftMessage, { danger: true }).then((agreed) => (agreed && purgeOpenDraft(event.target), agreed)), openRow, deleteAttachment);
    globalListeners.add(document, 'turbo:before-frame-render', holdRender);
    globalListeners.add(document, 'turbo:before-render', holdRender);
    globalListeners.add(window, 'beforeunload', (event) => warnBeforeUnload(event, openRow));
    // The page is gone before these deletes finish, so they must outlive it.
    const deleteOnUnload = (id) => deleteAttachment(id, { keepalive: true });
    globalListeners.add(window, 'pagehide', (event) => purgeOnUnload(event, () => purgeOpenDraft(document, deleteOnUnload), deleteOnUnload));

    // Registered with the module-level teardown so a workspace frame swap —
    // which rebuilds the session without ever calling hideCurrent()/move() on
    // the outgoing one — still stops this session's ping and reports the
    // creative it was pinging for as no longer being edited.
    stopActiveEditingPing = () => {
      if (!editingPingInterval) return;
      const editCreativeId = form.dataset.creativeId;
      stopEditingPing();
      if (editCreativeId) {
        document.dispatchEvent(new CustomEvent('creative-editing:stop', {
          detail: { creativeId: parseInt(editCreativeId, 10) }
        }));
      }
    };

    const destroyedCreativeIds = new Set();

    function formatProgressDisplay(value) {
      return isProgressComplete(value) ? progressCompleteLabel : progressIncompleteLabel;
    }

    function readProgressValue() {
      if (!progressInput) return 0;
      return progressInput.checked ? 1 : 0;
    }

    function progressValueChanged() {
      if (!progressInput) return false;
      return progressValueChangedFrom(originalProgress, progressInput.checked);
    }

    function setProgressState(value) {
      if (!progressInput) return;
      const complete = isProgressComplete(value);
      progressInput.checked = complete;
      if (progressValue) {
        progressValue.textContent = formatProgressDisplay(value);
      }
    }

    function updateProgressInputAvailability(value) {
      if (!progressInput) return;
      const hasChildren = currentRowHasChildren();
      const complete = isProgressComplete(value);
      const shouldDisable = hasChildren && complete;
      progressInput.disabled = shouldDisable;
      if (progressHiddenInput) {
        progressHiddenInput.disabled = false;
        progressHiddenInput.value = shouldDisable ? '1' : '0';
      }
    }

    // The server's answer, carried on the row by TreeBuilder's `has_children`. It is
    // set whether or not the children have been fetched, so it is the only reliable
    // source for a collapsed node — its children container is rendered empty with
    // `data-loaded="false"` until the user expands it.
    function rowFlagHasChildren(row) {
      return !!(row && (row.hasChildren || row.getAttribute?.('has-children')));
    }

    function currentRowHasChildren() {
      return rowFlagHasChildren(currentRowElement || (currentTree ? treeRowElement(currentTree) : null));
    }

    function activateMarkdownMode(source) {
      markdownMode = true;
      if (contentTypeInput) contentTypeInput.value = 'markdown';
      if (markdownEditorInput) markdownEditorInput.value = 'source';
      if (markdownTextarea) markdownTextarea.value = source || '';
      if (markdownWrapper) markdownWrapper.style.display = '';
      if (editorContainer) editorContainer.style.display = 'none';
      if (markdownPreview) markdownPreview.innerHTML = source ? renderMarkdown(source) : '';
      if (toggleMarkdownBtn) {
        toggleMarkdownBtn.textContent = toggleMarkdownBtn.dataset.labelRichtext || 'Rich Text';
        toggleMarkdownBtn.classList.add('active');
      }
      if (markdownTextarea) markdownTextarea.focus();
    }

    function deactivateMarkdownMode() {
      markdownMode = false;
      if (contentTypeInput) contentTypeInput.value = 'html';
      if (markdownEditorInput) markdownEditorInput.value = '';
      if (markdownSourceInput) markdownSourceInput.value = '';
      if (markdownWrapper) markdownWrapper.style.display = 'none';
      if (editorContainer) editorContainer.style.display = '';
      if (toggleMarkdownBtn) {
        toggleMarkdownBtn.textContent = toggleMarkdownBtn.dataset.labelMarkdown || 'MD';
        toggleMarkdownBtn.classList.remove('active');
      }
    }

    function syncMarkdownToForm() {
      if (!markdownMode) return;
      const md = markdownTextarea ? markdownTextarea.value : '';
      if (markdownSourceInput) markdownSourceInput.value = md;
      if (descriptionInput) descriptionInput.value = renderMarkdown(md);
    }

    const typeEditor = new CreativeTypeEditor(form, scheduleSave, () => saveQueue.saving);

    function applyCreativeData(data, tree) {
      const creativeId = data?.id;
      if (!creativeId) return;
      data = recoverFailedCreative(apiQueue, data, tree);
      initializeEditorForm(form, methodInput, data);
      typeEditor.load(data);
      const content = data.description_raw_html || data.description || '';
      descriptionInput.value = content;

      // Markdown is the canonical storage format for BOTH editors now. Which
      // surface opens is decided by the persisted editor preference: only
      // explicitly rich-authored Markdown reopens in Lexical; "source" and
      // legacy (no preference) Markdown reopen in the advanced textarea.
      const isMarkdown = data.content_type === 'markdown';
      const useTextarea = isMarkdown && data.markdown_editor !== 'rich';
      if (useTextarea) {
        activateMarkdownMode(data.markdown_source || '');
        // Also load Lexical with HTML for fallback/switching
        lexicalEditor.load(content, `creative-${creativeId}-${Date.now()}`);
      } else {
        deactivateMarkdownMode();
        if (isMarkdown) {
          // Rich-authored Markdown: prime the hidden fields so a no-edit save
          // (move, progress toggle) preserves Markdown canonical instead of
          // demoting back to HTML before the first Lexical change fires.
          if (contentTypeInput) contentTypeInput.value = 'markdown';
          if (markdownSourceInput) markdownSourceInput.value = data.markdown_source || '';
          if (markdownEditorInput) markdownEditorInput.value = 'rich';
        }
        lexicalEditor.load(content, `creative-${creativeId}-${Date.now()}`);
      }

      pendingSave = needsCreativeSaveRetry(apiQueue, creativeId, tree);
      // Dirty detection is HTML-based for the rich surface (compares the editor's
      // HTML projection), and Markdown-source-based for the textarea surface.
      originalContent = useTextarea ? (data.markdown_source || '') : content;
      isDirty = pendingSave;
      setSaveStatus(queuedCreativeStatus(tree));
      const progressNumber = Number(data.progress ?? 0);
      const normalizedProgress = Number.isNaN(progressNumber) ? 0 : progressNumber;
      setProgressState(normalizedProgress);
      updateProgressInputAvailability(normalizedProgress);
      completionCascadePending = false;
      // parentId convention: `data-parent-id` is always present ("" === root),
      // so this DOM fallback is unambiguous when server data lacks parent_id.
      const fallbackParent = tree?.dataset?.parentId || '';
      parentInput.value = data.parent_id ?? fallbackParent ?? '';
      beforeInput.value = '';
      afterInput.value = '';
      if (childInput) childInput.value = '';
      const originId = data.origin_id || '';
      if (originIdInput) {
        originIdInput.value = originId;
      }
      originalOriginId = originId;
      if (linkBtn) linkBtn.style.display = originId ? 'none' : '';
      if (unlinkBtn) unlinkBtn.style.display = originId ? '' : 'none';
      const effectiveParent = parentInput.value;
      if (unconvertBtn) unconvertBtn.style.display = effectiveParent ? '' : 'none';
      originalProgress = normalizedProgress;
      // Focus the Lexical editor whenever it is the active surface. Gating on
      // `!isMarkdown` was correct when `content_type === 'markdown'` always meant
      // the textarea surface, but rich-authored Markdown now reopens in Lexical
      // (markdown_editor === 'rich'), so use `!useTextarea` to also focus it.
      // The textarea surface focuses itself in activateMarkdownMode().
      if (!useTextarea) {
        lexicalEditor.focus();
      }
      updateActionButtonStates();
      reloadOpenMetadata(creativeId, data);
    }

    // Reload metadata if the popup is open, now for the row the editor opened.
    function reloadOpenMetadata(creativeId, data) {
      if (!isMetadataPopupVisible()) return;
      metadataPopup.dataset.creativeId = creativeId || '';
      if (data.data !== undefined) {
        // Use data already fetched from API response — avoids extra request
        metadataEditor.value = yaml.dump(data.data || {}, { lineWidth: -1 });
      } else {
        loadMetadataForCreative(creativeId);
      }
    }

    function updateParentChildrenState(parentId) {
      if (!parentId) return;
      const parentTree = document.getElementById(`creative-${parentId}`);
      if (!parentTree) return;
      const parentRow = treeRowElement(parentTree);
      if (!parentRow) return;
      const container = childrenContainerForTree(parentTree);
      const hasChildren = Boolean(container && container.querySelector('creative-tree-row'));
      if (hasChildren) {
        parentRow.setAttribute('has-children', '');
        parentRow.hasChildren = true;
        expandChildrenContainer(container);
      } else {
        parentRow.removeAttribute('has-children');
        parentRow.hasChildren = false;
        if (container) container.style.display = 'none';
      }
      parentRow.requestUpdate?.();
    }

    function persistStructureChange(newParentId, { beforeId = '', afterId = '' } = {}) {
      dropDeferredAnchor(currentTree);
      parentInput.value = newParentId || '';
      beforeInput.value = beforeId || '';
      afterInput.value = afterId || '';
      if (childInput) childInput.value = '';
      pendingSave = true;
      scheduleSave();
    }

    function computeNewRowLevel(parentId, referenceNode, afterId) {
      if (parentId) {
        const parentRow = document.querySelector(`creative-tree-row[creative-id="${parentId}"]`);
        if (parentRow) {
          return readRowLevel(parentRow) + 1;
        }
        const parentTree = document.getElementById(`creative-${parentId}`);
        if (parentTree?.dataset?.level) {
          const parsed = Number(parentTree.dataset.level);
          if (!Number.isNaN(parsed)) return parsed + 1;
        }
        console.log('use default level 2')
        return 2;
      }
      const normalized = normalizeRowNode(referenceNode) || (afterId ? treeRowElement(document.getElementById(`creative-${afterId}`)) : null);
      return readRowLevel(normalized);
    }

    function syncInlineEditorPadding(source) {
      if (!template) return;
      let level = null;
      if (typeof source === 'number') {
        level = source;
      } else if (source) {
        level = readRowLevel(source);
      }
      const paddingValue = editorPaddingForLevel(level);
      template.style.paddingLeft = paddingValue;
    }

    function getUploadCompletion() {
      if (!uploadCompletionPromise) {
        uploadCompletionPromise = new Promise(resolve => {
          resolveUploadCompletion = resolve;
        });
      }
      return uploadCompletionPromise;
    }

    function updateActionButtonStates() {
      const hasCurrent = Boolean(currentTree);
      const trees = hasCurrent ? listAllTreeNodes() : [];
      const index = hasCurrent ? trees.indexOf(currentTree) : -1;
      const hasCreativeId = Boolean(form.dataset?.creativeId);

      if (upBtn) upBtn.disabled = !(hasCurrent && index > 0);
      if (downBtn) downBtn.disabled = !(hasCurrent && index >= 0 && index < trees.length - 1);

      let canLevelDown = false;
      if (hasCurrent) {
        const previousTree = findPreviousTree(currentTree);
        const previousId = previousTree?.dataset?.id;
        canLevelDown = Boolean(previousTree && previousId && previousId !== currentTree.dataset?.parentId);
      }
      if (levelDownBtn) levelDownBtn.disabled = !canLevelDown;

      let canLevelUp = false;
      if (hasCurrent) {
        const parentId = currentTree.dataset?.parentId;
        const parentTree = parentId ? document.getElementById(`creative-${parentId}`) : null;
        const targetContainer = parentTree ? treeContainerElement(parentTree) : null;
        canLevelUp = Boolean(parentId && parentTree && targetContainer);
      }
      if (levelUpBtn) levelUpBtn.disabled = !canLevelUp;

      if (deletePopupToggle) deletePopupToggle.disabled = !hasCreativeId;
      if (archiveBtn) {
        archiveBtn.disabled = !hasCreativeId;
        // Toggle label between Archive / Restore based on creative state
        const targetRow = hasCreativeId ? document.querySelector(`creative-tree-row[creative-id="${form.dataset.creativeId}"]`) : null;
        const isArchived = targetRow?.hasAttribute('archived');
        archiveBtn.textContent = isArchived ? (archiveBtn.dataset.restoreLabel || 'Restore') : (archiveBtn.dataset.archiveLabel || 'Archive');
      }
      updateRemovalButtons(deleteBtn, deleteWithChildrenBtn, Boolean(originalOriginId));
      if (deleteBtn) deleteBtn.disabled = !hasCreativeId;
      if (deleteWithChildrenBtn) deleteWithChildrenBtn.disabled = !hasCreativeId;
      if (linkBtn) linkBtn.disabled = !hasCreativeId || linkBtn.style.display === 'none';
      if (unlinkBtn) unlinkBtn.disabled = !hasCreativeId || unlinkBtn.style.display === 'none';
      if (unconvertBtn) {
        const unconvertVisible = unconvertBtn.style.display !== 'none';
        const hasParent = Boolean(parentInput.value);
        unconvertBtn.disabled = !(hasCreativeId && hasParent && unconvertVisible);
      }

      if (addBtn) addBtn.disabled = !hasCurrent;
      if (closeBtn) closeBtn.disabled = uploadsPending || !hasCurrent;
    }

    function waitForUploads() {
      return uploadsPending ? getUploadCompletion() : Promise.resolve();
    }

    function handleUploadStateChange(pending) {
      uploadsPending = Boolean(pending);
      if (closeBtn) closeBtn.disabled = uploadsPending;
      if (template) {
        if (uploadsPending) {
          template.dataset.uploading = 'true';
        } else {
          delete template.dataset.uploading;
        }
      }
      if (uploadsPending) {
        getUploadCompletion();
      } else if (resolveUploadCompletion) {
        resolveUploadCompletion();
        uploadCompletionPromise = null;
        resolveUploadCompletion = null;
      }
      updateActionButtonStates();
    }

    function attachTemplate(tree) {
      if (!tree) return;
      const childrenContainer = tree.querySelector('.creative-children');
      if (childrenContainer && childrenContainer.parentNode === tree) {
        tree.insertBefore(template, childrenContainer);
      } else {
        tree.appendChild(template);
      }
    }

    async function handleEditButtonClick(tree) {
      if (!tree) return;
      // Do not let a second session take over the shared form while an earlier
      // close still owns it. The initiating switch continues below after its
      // own hideCurrent() resolves; only later, competing clicks are ignored.
      if (closeSaveInProgress) return;
      const wait = editTickets.waitToEdit(tree);
      if (wait && await wait) return;

      if (currentTree === tree) {
        await hideCurrent();
        return;
      }
      if (currentTree) {
        // A failed save keeps the editor on the outgoing row with the draft the
        // server rejected; loadCreative() below would replace the shared form
        // buffer and destroy it, so the switch is abandoned instead.
        if (await hideCurrent(false, { switching: true }) === SAVE_FAILED) return;
      }
      currentTree = tree;
      currentRowElement = treeRowElement(tree);
      syncInlineEditorPadding(currentRowElement);
      hideRow(tree);
      tree.draggable = false;
      attachTemplate(tree);
      template.style.display = 'block';
      loadCreative(tree);
      updateActionButtonStates();

      // Notify sync controller that editing started + periodic ping
      startEditingPresence(tree.dataset.id || currentRowElement?.getAttribute('creative-id'));
    }

    function initializeEventListeners() {
      globalListeners.add(document, 'creative-edit-click', function (event) {
        const tree = event.detail?.treeElement || event.detail?.button?.closest('.creative-tree');
        if (!tree) return;
        event.preventDefault();
        handleEditButtonClick(tree);
      });

      globalListeners.add(document, 'keydown', function (event) {
        if (event.defaultPrevented || event.isComposing) return;
        if (event.key !== 'Enter' || event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return;
        const target = event.target;
        const interactiveSelector = 'input, textarea, select, button, a, [contenteditable="true"], [data-lexical-editor-root]';
        if (target && target.closest && target.closest(interactiveSelector)) return;
        if (target && target.isContentEditable) return;
        const addButton = document.querySelector('.creative-actions-row .add-creative-btn, .creative-actions-row .new-root-creative-btn');
        if (!addButton) return;
        event.preventDefault();
        addButton.click();
      });

      globalListeners.add(document.body, 'click', createDelegatedClickHandler({
        template,
        startNew,
        hideCurrent: () => closeByUser(),
        handleEditButtonClick,
      }));
    }

    function hideRow(tree) {
      const row = tree.querySelector('.creative-row');
      if (row) row.style.display = 'none';
    }

    function showRow(tree) {
      const row = tree.querySelector('.creative-row');
      if (row) row.style.display = '';
    }

    function refreshRow(tree) {
      if (!tree) return;
      const id = tree.dataset?.id;
      if (!id) return;
      if (tree.dataset.saveState) return;
      const rowEl = treeRowElement(tree);
      const current = rowRefreshGuard(tree);
      creativesApi.get(id)
        .then(data => {
          if (current()) updateRowFromData(rowEl, data);
        });
    }

    function refreshChildren(tree) {
      const container = tree.querySelector('.creative-children');
      if (!container) { return Promise.resolve(); }
      const url = container.dataset.loadUrl;
      if (!url) { return Promise.resolve(); }
      return creativesApi.loadChildren(url)
        .then(data => {
          const nodes = Array.isArray(data?.creatives) ? data.creatives : [];
          renderCreativeTree(container, nodes, { replace: false });
          container.dataset.loaded = 'true';
          dispatchCreativeTreeUpdated(container);
        });
    }

    function requestSave(tree = currentTree, parentId = parentInput.value) {
      if (form.dataset.creativeId && typeEditor.value === undefined && !saveQueue.saving) {
        return persistQueuedSave(tree);
      }
      return saveForm(tree, parentId);
    }

    function saveForm(tree, parentId) {
      // Reflect the in-flight save immediately, *before* awaiting pending uploads.
      // Direct-save callers (progress checkbox, structure moves) bypass
      // scheduleSave(), so without this an attachment upload still in flight would
      // let the toolbar keep a stale "saved" label for the whole upload window.
      // Gated on the editor still being bound to this row (mirrors applySaveStatus).
      if (tree === currentTree && (pendingSave || saveQueue.saving || isDirty)) setSaveStatus('pending');
      // Build and run the persist request under the queue's single-flight
      // guard: runExclusive cancels any pending debounce, invokes performSave,
      // and (only when it returns a request for non-empty content) holds the
      // in-flight state until that request settles. Returning null keeps the
      // queue idle without ever flipping the in-flight flag.
      function performSave() {
        if (markdownMode) syncMarkdownToForm();

        const persistProgress = progressValueChanged(), progress = persistProgress ? readProgressValue() : progressBaselineValueFrom(originalProgress);
        let snapshot = captureDirectCreativeSaveSnapshot({
          markdownMode, markdownContent: markdownTextarea?.value,
          htmlContent: descriptionInput.value, contentType: contentTypeInput?.value,
          markdownSource: markdownSourceInput?.value,
          markdownEditor: markdownEditorInput?.value,
          progress,
          persistProgress,
          originId: originIdInput?.value, creativeType: typeEditor.value,
        });
        if (creativeSaveSnapshotIsEmpty(snapshot)) {
          pendingSave = false;
          // Nothing to persist — don't strand the "pending" label set above.
          if (tree === currentTree) setSaveStatus('');
          return null;
        }

        // The parent this request is sent with: a reparent while the save waited
        // on its anchor changed the form, so the pre-wait argument is stale.
        const method = methodInput.value === 'patch' ? 'PATCH' : 'POST', sentParentId = parentInput.value;
        pendingSave = false;
        if (!form.action) return null;
        // Only reflect this save's outcome while the editor is still bound to the
        // creative it started on. If the user navigates to another row mid-flight
        // (move() reattaches the shared #inline-save-status span to the new row),
        // a late completion must not mislabel the newly opened row.
        const applySaveStatus = function (state) {
          if (tree === currentTree) setSaveStatus(state);
        };
        applySaveStatus('saving');

        const shouldPersistProgress = snapshot.persistProgress;
        const cascadeProgressUpdate = completionCascadePending;
        const progressInputsDisabled = progressInput?.disabled ?? false;
        const hiddenProgressDisabled = progressHiddenInput?.disabled ?? false;

        if (!shouldPersistProgress) {
          if (progressInput) progressInput.disabled = true;
          if (progressHiddenInput) progressHiddenInput.disabled = true;
        }

        return creativesApi.save(form.action, method, form).then(function (r) {
          if (!r.ok) {
            applySaveStatus('error');
            return typeEditor.failed(r);
          }
          return r.text().then(function (text) {
            try { return text ? JSON.parse(text) : {}; } catch (e) { return {}; }
          }).then(function (data) {
            const applied = applyCreativeSaveResponse(snapshot, data, {
              applyCachedMarkdownSource: cacheSavedMarkdownSource(tree),
              currentMarkdownSource: markdownMode ? markdownTextarea?.value : undefined,
              applyCurrentMarkdownSource: (source) => {
                markdownTextarea.value = source;
                syncMarkdownToForm();
              },
            });
            snapshot = typeEditor.acknowledgeSave(applied.snapshot, data, currentTree, tree);
            const reset = resetCreativeSaveState(snapshot, {
              content: markdownMode ? (markdownTextarea?.value || '') : descriptionInput.value,
              progress: readProgressValue(),
              originId: originIdInput?.value || '', creativeType: typeEditor.selectedValue,
	    }, isDirty);
            originalContent = reset.originalContent;
            if (reset.originalProgress !== undefined) originalProgress = reset.originalProgress;
            originalOriginId = reset.originalOriginId;
            isDirty = reset.isDirty;

            if (method === 'POST' && data.id) {
              form.action = `/creatives/${data.id}`;
              methodInput.value = 'patch';
              form.dataset.creativeId = data.id;
              adoptCreatedTree(tree, data, sentParentId, currentRowElement);
            } else if (method === 'PATCH') {
              refreshRow(tree);
            }
            if (cascadeProgressUpdate && tree) {
              refreshChildren(tree);
              completionCascadePending = false;
            }

            if (lexicalEditor && typeof lexicalEditor.getDeletedAttachments === 'function') {
              const deletedIds = lexicalEditor.getDeletedAttachments();
              if (deletedIds && deletedIds.length > 0) {
                deletedIds.forEach(deleteAttachment);
              }
            }
            updateActionButtonStates();
            // Only announce "saved" when the current buffer still matches what we
            // just persisted. Text edits during the in-flight save keep isDirty
            // true; a non-text change (e.g. a second progress toggle) re-arms
            // pendingSave while this early-returns on the shared promise. Either
            // means the latest value isn't persisted, so show "pending".
            applySaveStatus((isDirty || pendingSave) ? 'pending' : 'saved');
          });
        }).catch(function (err) {
          // Preserve existing rejection propagation; only surface save status.
          applySaveStatus('error');
          throw err;
        }).finally(function () {
          if (!shouldPersistProgress) {
            if (progressInput) progressInput.disabled = progressInputsDisabled;
            if (progressHiddenInput) progressHiddenInput.disabled = hiddenProgressDisabled;
          }
        });
      }
      return trackNewRowSave(tree, Promise.all([waitForUploads(), retryFailedCreativeBeforeSave(apiQueue, form.dataset.creativeId, () => queueSaveIfDirty(tree), tree)]).then(function () {
        // Waiting for the previous row's id counts as saving, so an Enter
        // meanwhile joins this save rather than POSTing the row again.
        return saveQueue.runExclusive(() => applyDeferredAnchor(tree)?.then(performSave) ?? performSave());
      }).finally(() => releaseFailedRows(tree)));
    }

    function adoptCreatedTree(tree, data, parentId, fallbackRow) {
      bindPersistedTree(tree, data, parentId, fallbackRow);
      takeRetryDeletedIds(tree).forEach(deleteAttachment);
      const parentTree = parentId ? document.getElementById(`creative-${parentId}`) : null;
      if (parentTree) refreshRow(parentTree);
    }

    function applyDeferredAnchor(tree) {
      return takeDeferredAnchor(tree)?.then((anchor) => {
        if (!anchor || form.dataset.creativeId) return;
        afterInput.value = anchor.afterId;
        beforeInput.value = anchor.beforeId;
      });
    }

    // Enter on a new creative: paint its row from the buffer, release the
    // editor, and POST in the background so the next row opens at once.
    // Returns the anchor promise the next row is positioned after, or null when
    // the blocking path must handle it (empty, uploading, typed, or mid-save).
    function createInBackground(tree, parentId) {
      if (uploadsPending || saveQueue.saving || typeEditor.value !== undefined) return null;
      const snapshot = captureBufferSnapshot();
      if (creativeSaveSnapshotIsEmpty(snapshot)) return null;
      const body = new FormData(form);
      if (!snapshot.persistProgress) body.delete('creative[progress]');
      const request = { action: form.action, body, snapshot, deletedIds: lexicalEditor.getDeletedAttachments?.() || [] };
      revealCreativeRow(tree, snapshot);
      tree.dataset.saveState = 'pending';
      isDirty = false;
      pendingSave = false;
      saveQueue.cancelTimer();
      currentTree = null;
      currentRowElement = null;
      template.style.display = 'none';
      document.dispatchEvent(new CustomEvent('creative-editing:stop', { detail: { creativeId: null } }));
      return trackCreate(tree, postNewCreative(tree, request, { afterId: afterInput.value, beforeId: beforeInput.value }, {
        save: creativesApi.save,
        // The open row's level-down may depend on the id this row just got.
        created: (data) => { adoptCreatedTree(tree, data, parentId, null); restoreRowDraggable(tree); refreshRow(tree); request.deletedIds.forEach(deleteAttachment); if (currentTree) updateActionButtonStates(); },
        failed: () => form.dataset.saveFailedMessage && alertDialog(form.dataset.saveFailedMessage),
      }));
    }

    // The save request resolves with the raw Response (see creativesApi.save),
    // so an HTTP error arrives on the *fulfilled* path with `ok === false` — it
    // is just as much a failure as a rejection. Everything else that reaches
    // here is a success: performSave returns null for empty content and
    // finalizeHide substitutes Promise.resolve() when no save was needed, both
    // of which settle as undefined.
    function isFailedSaveResult(result) {
      return !!result && typeof result === 'object' && result.ok === false;
    }

    // Resolved by hideCurrent() when the flush-on-close save failed and the
    // editor was left open on the outgoing row with the user's draft.
    const SAVE_FAILED = 'save-failed';

    // `switching` marks the calls that immediately open another row: the caller
    // reassigns currentTree and moves the shared template as soon as the
    // returned promise settles. It is deliberately a separate option rather
    // than another meaning for the `event === false` argument, which only
    // suppresses preventDefault(). Those callers MUST abort when hideCurrent
    // resolves with SAVE_FAILED — the editor is still bound to the outgoing row
    // holding the unsaved draft, and switching anyway would overwrite it.
    function hideCurrent(event, { switching = false, waitForServer = false } = {}) {
      if (event?.preventDefault) {
        event.preventDefault();
      }
      if (!currentTree) return Promise.resolve();
      const tree = currentTree;
      const parentId = parentInput.value;
      const wasNew = !form.dataset.creativeId;
      closeSaveInProgress = true;

      const editCreativeId = form.dataset.creativeId;

      // Announcing "editing stopped" is what releases the row to everything
      // that defers work while it is being edited — the sync controller's lock,
      // and the tree controller, which holds a pending reload and drains it into
      // a 300ms debounce on this event. So it must not be said until the row is
      // genuinely released, which is only once the flush below has succeeded.
      // Saying it up front (as this used to) handed out the all-clear while the
      // editor still held the user's text: a save slower than that debounce let
      // the deferred reload replace the whole container, taking the row and the
      // editor attached inside it out of the document, and
      // recoverFromFailedSave() then re-attached the editor to a detached row.
      // On failure it is never announced at all — the editor stays open on the
      // row, so presence was never interrupted and there is nothing to restore.
      const releaseEditingPresence = function () {
        stopEditingPing();
        document.dispatchEvent(new CustomEvent('creative-editing:stop', {
          detail: { creativeId: editCreativeId ? parseInt(editCreativeId, 10) : null }
        }));
      };

      currentTree = null;
      currentRowElement = null;
      restoreRowDraggable(tree);
      updateActionButtonStates();

      // A failed save leaves the editor hidden and currentTree cleared, so the
      // DOM has to be reconciled here. The buffer in the editor is the user's
      // only copy of what they typed — the server rejected it, and for an
      // existing row loadCreative() would overwrite the buffer with the stored
      // copy the moment another row is opened. Losing it would also be silent,
      // because saveForm's own 'error' status is gated on `tree === currentTree`
      // (already null by now) and creativesApi.save calls csrfFetch directly,
      // bypassing the api queue whose 'api-queue-request-failed' listener is
      // what normally alerts the user. So the draft is always kept: the editor
      // is re-bound to the row it was typed in, whether or not that row was ever
      // persisted, and the save is re-armed so the next close retries it.
      const recoverFromFailedSave = function () {
        currentTree = tree;
        currentRowElement = treeRowElement(tree) || currentRowElement;
        tree.draggable = false;
        attachTemplate(tree);
        template.style.display = 'block';
        // The rendered row stays hidden underneath, as it is while editing —
        // the editor is visible on top of it, so nothing is blank. The
        // empty-state card likewise stays hidden: the row still exists.
        hideRow(tree);
        isDirty = true;
        pendingSave = true;
        setSaveStatus('error');
        updateActionButtonStates();
        // Nothing to do about presence here: releaseEditingPresence() is only
        // called on the success path, so the ping never stopped and the row was
        // never announced as free. That also covers a never-persisted draft,
        // which has no id to re-announce with.

        if (switching) {
          // The caller was about to open another row; it aborts on this result,
          // so the editor keeps the draft. Without an alert that click would
          // look like it did nothing, so say why out loud. The localized string
          // is carried on the form's data-* attribute (set in the ERB) because
          // plain JS can't call the i18n `t()` helper.
          const message = form.dataset.saveFailedMessage;
          if (message) alertDialog(message);
        }
      };

      const finalizeHide = function () {
        template.style.display = 'none';
        const p = flushOnClose(tree, parentId, editCreativeId, waitForServer);
        return p.then((result) => {
          if (isFailedSaveResult(result)) {
            recoverFromFailedSave();
            return SAVE_FAILED;
          }
          releaseEditingPresence();
          if (wasNew && !form.dataset.creativeId) {
            discardEmptiedDraft(tree);
          } else if (!tree.querySelector('.creative-row')) {
            const parentTree = parentId ? document.getElementById(`creative-${parentId}`) : null;
            if (parentTree) {
              refreshChildren(parentTree);
            }
          } else {
            showRow(tree);
            refreshRow(tree);
          }
        }, () => {
          // Rethrowing here would only strand an unhandled rejection: the
          // callers that must react to a failed save read the resolved value
          // instead, and the rest are fire-and-forget.
          recoverFromFailedSave();
          return SAVE_FAILED;
        });
      };

      const closePromise = uploadsPending ? waitForUploads().then(finalizeHide) : finalizeHide();
      return Promise.resolve(closePromise).finally(() => { closeSaveInProgress = false; });
    }

    // An emptied new row is discarded: no create will drain the uploads removed
    // from it, whether by an earlier failed create or since. removeTreeElement()
    // restores the placeholder when this leaves the tree empty — see
    // creative_tree_dom.js.
    const discardEmptiedDraft = (tree) => { [...takeRetryDeletedIds(tree), ...(lexicalEditor.getDeletedAttachments?.() || [])].forEach(deleteAttachment); removeTreeElement(tree); };

    function flushOnClose(tree, parentId, editCreativeId, waitForServer) {
      if (!typeEditor.needsFlush(pendingSave, saveQueue.saving)) return apiQueue.waitFor(waitForServer ? `creative_${editCreativeId}` : null);
      // The buffer is what is being saved, so show it now instead of waiting on the server.
      revealCreativeRow(tree, captureBufferSnapshot());
      const flushBuffer = () => typeEditor.flush(() => waitForServer ? saveForm(tree, parentId) : requestSave(tree, parentId));
      if (!saveQueue.saving) return flushBuffer();
      // An in-flight save swallows the next request without sending it, so let it
      // settle first and then save the edits made since.
      return saveQueue.promise.then((result) => isFailedSaveResult(result) || !typeEditor.needsFlush(isDirty || pendingSave, false) ? result : flushBuffer());
    }

    // Tears the session down for a row that is already gone from the DOM, so
    // hideCurrent() is not usable: its flush would try to save — and then
    // re-show and refresh — a detached row. The archive handler has always
    // called this, but it was never defined anywhere in the module, so
    // archiving threw a ReferenceError inside its .then() and silently left the
    // editor bound to the removed row.
    function closeEditor() {
      isDirty = false;
      pendingSave = null;
      stopEditingPing();
      const editCreativeId = form.dataset.creativeId;
      if (editCreativeId) {
        document.dispatchEvent(new CustomEvent('creative-editing:stop', {
          detail: { creativeId: parseInt(editCreativeId, 10) }
        }));
      }
      currentTree = null;
      currentRowElement = null;
      template.style.display = 'none';
      updateActionButtonStates();
    }

    function applyFetchedCreative(data, tree, revision) {
      if (currentTree !== tree || editorRevision !== revision) return false;
      rememberAcknowledgedPosition(tree, data);
      updateRowFromData(treeRowElement(tree), data);
      applyCreativeData(data, tree);
      return true;
    }

    function loadCreative(tree) {
      if (!tree) return;
      const id = tree.dataset?.id;
      if (!id) return restoreFailedCreate(tree);

      // Try to use cached data from the row first for instant loading
      // BUT only if we have actual content in the dataset
      // We must check the DOM element directly because inlinePayloadFromTree defaults missing values
      const row = treeRowElement(tree);
      const hasDescription = hasDatasetValue(row, 'descriptionRawHtml') || hasDatasetValue(row, 'descriptionHtml');
      const hasProgress = hasDatasetValue(row, 'progressValue');

      const inlineData = inlinePayloadFromTree(tree);
      const revision = ++editorRevision;
      // Bind the shared form before exposing it, even while a fresh read is pending.
      applyCreativeData(inlineData, tree);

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
	apply: data => applyFetchedCreative(data, tree, revision),
      });
    }

    // A row whose background create failed reopens as a new creative holding
    // the rejected draft, so closing or Enter retries the create.
    function restoreFailedCreate(tree) {
      const draft = takeFailedDraft(tree);
      if (!draft) return;
      typeEditor.load();
      resetOriginTracking();
      if (isMarkdownSourceDraft(draft.snapshot)) activateMarkdownMode(draft.snapshot.markdownSource); else deactivateMarkdownMode();
      fillFailedDraftForm(form, tree, draft, { methodInput, parentInput, afterInput, beforeInput, childInput, originIdInput, descriptionInput, contentTypeInput, markdownSourceInput, markdownEditorInput });
      lexicalEditor.load(draft.snapshot.content, `new-${Date.now()}`);
      setProgressState(draft.snapshot.progress);
      updateProgressInputAvailability(draft.snapshot.progress);
      originalProgress = 0;
      // A new creative always saves on close, so the draft just has to read as unsaved.
      isDirty = true;
      pendingSave = true;
      setSaveStatus('pending');
      updateActionButtonStates();
    }

    // Flushes a never-saved row before the editor leaves it. A failed create
    // resolves false with the draft kept open on the row (see hideCurrent), so
    // the caller stays put instead of removing the only copy and moving on.
    function beforeNewOrMove() {
      return hideCurrent(false, { switching: true }).then((result) => result !== SAVE_FAILED);
    }

    /**
     * Queue save if content has been modified
     * This allows UI operations to proceed without waiting for API response
     * IMPORTANT: Waits for pending uploads to complete before queueing
     * @param {Element} tree - The tree element whose row should be updated (defaults to currentTree)
     */
    async function persistQueuedSave(tree = currentTree) {
      try { return await queueSaveIfDirty(tree); } catch (error) {
        tree.dataset.saveState = 'error';
        setSaveStatus('error');
        return { ok: false };
      }
    }

    function captureBufferSnapshot(contentType = contentTypeInput?.value) {
      if (markdownMode) syncMarkdownToForm();
      return captureQueuedCreativeSaveSnapshot({
        content: descriptionInput.value,
        contentType,
        markdownSource: markdownSourceInput?.value,
        markdownEditor: markdownEditorInput?.value,
        progress: readProgressValue(),
        persistProgress: progressValueChanged(),
        originId: originIdInput?.value,
      });
    }

    async function queueSaveIfDirty(tree = currentTree) {
      // Check both isDirty (text changes) and pendingSave (progress/structure changes)
      if (!isDirty && !pendingSave) return;

      const creativeId = form.dataset?.creativeId;
      if (!creativeId) return;

      // Skip save for already-destroyed creatives (prevents 404 after deletion)
      if (destroyedCreativeIds.has(String(creativeId))) {
        isDirty = false;
        pendingSave = null;
        return;
      }

      // CRITICAL: Capture ALL values BEFORE awaiting, because the editor may switch
      // to a different creative while we're waiting for uploads
      // Both editor surfaces persist Markdown now. The textarea surface
      // (markdownMode) syncs its value to the hidden fields here; the rich
      // surface already kept them current via onLexicalChange/applyCreativeData.
      let snapshot = captureBufferSnapshot();
      const isMarkdownSave = snapshot.contentType === 'markdown';
      const position = queuedCreativePosition(tree);
      const startCreativeId = creativeId;
      if (creativeSaveSnapshotIsEmpty(snapshot)) {
        pendingSave = false;
        return;
      }

      // CRITICAL: Wait for uploads to complete before queueing
      // But we already captured the values above, so switching editors won't affect us
      if (uploadsPending) await waitForUploads();

      // If we are still on the same creative (e.g. move awaited us), refresh the content
      // This ensures we capture the final HTML with signed IDs instead of blob URLs.
      // Markdown saves regenerate description from creative[markdown_source] server-side,
      // so we must re-sync and re-capture the latest textarea value too — otherwise edits
      // made during the upload wait get overwritten by the stale pre-wait source.
      if (form.dataset.creativeId === startCreativeId) snapshot = captureBufferSnapshot(snapshot.contentType);

      // Build request body
      // Note: before_id and after_id must be top-level params, not nested under creative[]
      // because CreativesController reads params[:before_id] and params[:after_id] for positioning
      const body = {
        'creative[description]': snapshot.content,
        'creative[content_type_input]': snapshot.contentType
      };
      if (isMarkdownSave) {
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
      if (historyAnchorInput?.value) body.history_anchor_id = historyAnchorInput.value;
      if (changeGroupTokenInput?.value) body.change_group_token = changeGroupTokenInput.value;

      updateQueuedCreativeRow(tree, snapshot);

      // Capture deleted attachments to delete AFTER successful save
      // Store as data (not callback) so it can be serialized to localStorage
      let deletedAttachmentIds = null;
      if (lexicalEditor && typeof lexicalEditor.getDeletedAttachments === 'function') {
        deletedAttachmentIds = lexicalEditor.getDeletedAttachments();
        // Only include if there are actual IDs to delete
        if (deletedAttachmentIds && deletedAttachmentIds.length === 0) {
          deletedAttachmentIds = null;
        }
      }

      // Queue the save request
      // Store deletedAttachmentIds as data, not as callback, so it can be serialized
      // Capture per-enqueue values for the onSuccess closure so concurrent edits
      // on a different creative don't get clobbered when the response comes back.
      const onSuccessCreativeId = startCreativeId;
      const onSuccessTree = tree;
      const onSuccessSnapshot = snapshot;
      const cascade = completionCascadePending;
      completionCascadePending = false;
      const complete = queuedCreativeCompletion(tree, () => {
        if (cascade) refreshChildren(tree);
        if (form.dataset.creativeId === startCreativeId) setSaveStatus(isDirty || pendingSave ? 'pending' : 'saved');
      }, refreshRow, snapshot.persistProgress);
      if (form.dataset.creativeId === startCreativeId) setSaveStatus('pending');
      enqueueCreativeSnapshot(apiQueue, {
        path: `/creatives/${creativeId}`,
        method: 'PATCH',
        body: body,
        dedupeKey: `creative_${creativeId}`,
        deletedAttachmentIds: deletedAttachmentIds,  // Store as data for serialization
        onSuccess: function (data) {
          if (!complete(data)) return;
          if (!isMarkdownSave) return;
          const canApplyToCurrentEditor = form.dataset.creativeId === onSuccessCreativeId
            && markdownMode
            && markdownTextarea;
          const applied = applyCreativeSaveResponse(onSuccessSnapshot, data, {
            currentMarkdownSource: canApplyToCurrentEditor ? markdownTextarea.value : undefined,
            applyCurrentMarkdownSource: (source) => {
              markdownTextarea.value = source;
              syncMarkdownToForm();
            },
            applyCachedMarkdownSource: cacheSavedMarkdownSource(onSuccessTree),
          });
          if (canApplyToCurrentEditor && applied.currentApplied) {
            originalContent = applied.snapshot.content;
          }
        }
      }, complete, tree);
      // console.warn('apiQueue.enqueue disabled for debugging');

      const reset = resetCreativeSaveState(snapshot);
      originalContent = markdownMode ? snapshot.markdownSource : reset.originalContent;
      if (reset.originalProgress !== undefined) originalProgress = reset.originalProgress;
      isDirty = reset.isDirty;
      pendingSave = reset.pendingSave;
      saveQueue.cancelTimer();
    }

    async function move(delta) {
      if (!currentTree) return;
      const target = nextEditorTree(currentTree, delta);
      // A row still being created has no id to load the editor from yet.
      if (await editTickets.waitToEdit(target)) return;

      const prev = currentTree;
      if (!(await typeEditor.beforeMove(() => hideCurrent(false, { switching: true })))) return;
      const wasNew = !form.dataset.creativeId;

      // Queue save if dirty (non-blocking unless uploading)
      // CRITICAL: Pass 'prev' tree explicitly because currentTree will be updated immediately after
      if (wasNew ? !(await beforeNewOrMove()) : isFailedSaveResult(await persistQueuedSave(prev))) return;

      // Update UI immediately
      currentTree = target;
      currentRowElement = treeRowElement(target);
      syncInlineEditorPadding(currentRowElement);
      hideRow(target);
      attachTemplate(target);
      template.style.display = 'block';

      // Handle new creative cleanup or show previous row
      const focusAfterMove = () => {
        if (delta < 0 && lexicalEditor.focusAtStart) {
          lexicalEditor.focusAtStart();
        } else {
          lexicalEditor.focus();
        }
      };

      // Notify editing stopped on previous creative
      stopEditingPing();
      const prevCreativeId = prev.dataset?.id || form.dataset?.creativeId;
      if (prevCreativeId) {
        document.dispatchEvent(new CustomEvent('creative-editing:stop', {
          detail: { creativeId: parseInt(prevCreativeId, 10) }
        }));
      }

      // A new row was already flushed and shown (or discarded) above.
      if (!wasNew && prev.querySelector('.creative-row')) {
        showRow(prev);
      }
      loadCreative(target);
      focusAfterMove();
      // Notify editing started on new creative + start ping
      startEditingPresence(target.dataset?.id || currentRowElement?.getAttribute('creative-id'));
      updateActionButtonStates();
    }

    async function addNew() {
      if (!currentTree) return;

      // Prevent multiple simultaneous calls to addNew (e.g., from Lexical onChange + keyboard event)
      if (addNewInProgress) return;
      addNewInProgress = true;
      setTimeout(() => { addNewInProgress = false; }, 300);
      // Claimed before the awaits below so a click still waiting on a pending
      // create yields to this Enter instead of rebinding the form under it.
      editTickets.take();

      const prev = currentTree;
      if (!(await typeEditor.beforeMove(() => hideCurrent(false, { switching: true })))) return;
      const wasNew = !form.dataset.creativeId;
      const prevParent = parentInput.value;

      // Queue save if dirty (non-blocking unless uploading)
      // CRITICAL: Pass 'prev' tree explicitly
      if (!wasNew && isFailedSaveResult(await persistQueuedSave(prev))) return;

      // Editing is NOT announced as stopped here. Both branches below end in
      // startNew(), which flushes the previous row through hideCurrent() and
      // announces the stop itself once that flush succeeds. Doing it here as
      // well released the row while the flush was still in flight — the same
      // window that let a deferred tree reload delete the open editor — and,
      // for a row that had never been persisted, said nothing at all because
      // there was no id to report. addChild() has always relied on hideCurrent()
      // for this.

      const handleAddNew = (anchor) => {
        const prevCreativeId = prev.dataset.id;

        const childContainer = document.getElementById('creative-children-' + prevCreativeId);
        const isCollapsed = childContainer && childContainer.style.display === 'none';
        const firstChild = childContainer && childContainer.querySelector('.creative-tree');
        let parentId, container, insertBefore,
          beforeId = '', afterId = '';
        if (firstChild && !isCollapsed) {
          parentId = prevCreativeId;
          container = childContainer;
          insertBefore = normalizeRowNode(firstChild);
          beforeId = insertBefore ? creativeIdFrom(insertBefore) : '';
        } else {
          // parentId convention: `data-parent-id` is always present; "" means
          // root. Normalize to '' so an absent attribute (legacy DOM) and a
          // real root are treated identically, and a real parent id is kept.
          parentId = prev.dataset.parentId || '';
          container = treeContainerElement(prev);
          afterId = anchor || prev.dataset.id;
          insertBefore = nodeAfterTreeBlock(prev);
        }
        startNew(parentId, container, insertBefore, beforeId, afterId);
      };

      if (wasNew) {
        // A new creative with content saves in the background; anything else
        // (empty, uploading, ...) still saves or cleans up before moving on.
        const anchor = createInBackground(prev, prevParent);
        (anchor ? Promise.resolve(true) : beforeNewOrMove()).then((moved) => moved && handleAddNew(anchor)).finally(() => {
          addNewInProgress = false;
        });
      } else {
        // For existing creatives, show the row if it exists and proceed
        if (prev.querySelector('.creative-row')) {
          showRow(prev);
        }
        handleAddNew();
        addNewInProgress = false;
      }
    }

    async function addChild() {
      if (!currentTree) return;
      editTickets.take();
      const prev = currentTree;
      if (!(await typeEditor.beforeMove(() => hideCurrent(false, { switching: true })))) return;
      const wasNew = !form.dataset.creativeId;

      // Queue save if dirty (non-blocking unless uploading)
      // CRITICAL: Pass 'prev' tree explicitly
      if (!wasNew && isFailedSaveResult(await persistQueuedSave(prev))) return;

      const handleAddChild = () => {
        const parentId = prev.dataset.id;
        let container = document.getElementById('creative-children-' + parentId);
        if (!container) {
          container = document.createElement('div');
          container.className = 'creative-children';
          container.id = 'creative-children-' + parentId;
          prev.appendChild(container);
        }
        const insertBefore = container.firstElementChild;
        const beforeId = insertBefore ? creativeIdFrom(insertBefore) : '';
        startNew(parentId, container, insertBefore, beforeId);
      };

      if (wasNew) {
        // For new creatives, still need to save or cleanup
        beforeNewOrMove().then((moved) => moved && handleAddChild());
      } else {
        // For existing creatives, show the row if it exists and proceed
        if (prev.querySelector('.creative-row')) {
          showRow(prev);
        }
        handleAddChild();
      }
    }

    function levelDown() {
      if (!currentTree) return;
      const previousTree = findPreviousTree(currentTree);
      if (!previousTree) return;
      const previousId = previousTree.dataset?.id;
      // A row above still being created: level down once it has its id, unless
      // another edit request (open, close, add, ...) came in meanwhile or the
      // open row was moved (level up, move up/down) from right below it.
      if (!previousId) return editTickets.afterCreate(previousTree, () => findPreviousTree(currentTree) === previousTree && levelDown());
      if (previousId === currentTree.dataset?.id || currentTree.dataset?.parentId === previousId) return;
      const targetContainer = ensureChildrenContainer(previousTree);
      if (!targetContainer) return;
      expandChildrenContainer(targetContainer);
      const oldParentId = currentTree.dataset?.parentId || '';
      moveTreeBlock(currentTree, targetContainer);
      currentTree.dataset.parentId = previousId;
      if (currentRowElement) {
        currentRowElement.setAttribute('parent-id', previousId);
        currentRowElement.parentId = previousId;
        currentRowElement.removeAttribute('is-root');
        currentRowElement.isRoot = false;
        currentRowElement.requestUpdate?.();
      }
      updateParentChildrenState(previousId);
      if (oldParentId) updateParentChildrenState(oldParentId);
      const newLevel = getTreeLevel(previousTree) + 1;
      setTreeLevel(currentTree, newLevel);
      syncInlineEditorPadding(newLevel);
      const row = treeRowElement(currentTree);
      const ordering = siblingOrderingForRow(row);
      persistStructureChange(previousId, ordering);
      lexicalEditor.focus();
      updateActionButtonStates();
    }

    function levelUp() {
      if (!currentTree) return;
      const parentId = currentTree.dataset?.parentId;
      if (!parentId) return;
      const parentTree = document.getElementById(`creative-${parentId}`);
      if (!parentTree) return;
      const targetContainer = treeContainerElement(parentTree);
      if (!targetContainer) return;
      const insertionPoint = nodeAfterTreeBlock(parentTree);
      moveTreeBlock(currentTree, targetContainer, insertionPoint || null);
      const grandParentId = parentTree.dataset?.parentId || '';
      if (grandParentId) {
        currentTree.dataset.parentId = grandParentId;
      } else {
        delete currentTree.dataset.parentId;
      }
      if (currentRowElement) {
        if (grandParentId) {
          currentRowElement.setAttribute('parent-id', grandParentId);
          currentRowElement.parentId = grandParentId;
          currentRowElement.removeAttribute('is-root');
          currentRowElement.isRoot = false;
        } else {
          currentRowElement.removeAttribute('parent-id');
          currentRowElement.parentId = null;
          currentRowElement.setAttribute('is-root', '');
          currentRowElement.isRoot = true;
        }
        currentRowElement.requestUpdate?.();
      }
      updateParentChildrenState(parentId);
      updateParentChildrenState(grandParentId);
      if (targetContainer.classList?.contains('creative-children')) {
        expandChildrenContainer(targetContainer);
      }
      const grandParentTree = grandParentId ? document.getElementById(`creative-${grandParentId}`) : null;
      const newLevel = grandParentTree ? getTreeLevel(grandParentTree) + 1 : 1;
      setTreeLevel(currentTree, newLevel);
      syncInlineEditorPadding(newLevel);
      const row = treeRowElement(currentTree);
      const ordering = siblingOrderingForRow(row);
      persistStructureChange(grandParentId, ordering);
      lexicalEditor.focus();
      updateActionButtonStates();
    }

    // Mirrors move(1)'s own lookup, so "would move(1) actually move?" is answered
    // by the same question move() asks rather than by a list captured earlier.
    function hasNextTree(tree) {
      const trees = Array.from(document.querySelectorAll('.creative-tree'));
      const index = trees.indexOf(tree);
      return index !== -1 && !!trees[index + 1];
    }

    // Root-level equivalent of refreshChildren(parentTree): the server is the only
    // place that knows what the root tree looks like now, so ask the tree controller
    // to refetch it. Returns false when the controller is not reachable, leaving the
    // caller's DOM as-is.
    //
    // Looks `window.Stimulus` up on each call rather than using the module-level
    // `application`, which is captured at import time and so is undefined whenever
    // this module is loaded before the host app starts Stimulus. The archive handler
    // resolves its controller the same way.
    //
    // requestReload(), not load(): a reload replaces the whole container, so it
    // detaches whichever row the editor is currently sitting on together with the
    // unsaved draft in it. The controller knows whether a row is being edited and
    // holds the refetch until it is not.
    function creativeTreeController() {
      const container = document.getElementById('creatives');
      if (!container) return null;
      return window.Stimulus?.getControllerForElementAndIdentifier?.(container, 'creatives--tree') || null;
    }

    function reloadCreativeTree() {
      const controller = creativeTreeController();
      if (typeof controller?.requestReload !== 'function') return false;
      controller.requestReload();
      return true;
    }

    // A successful close releases any pending tree reload, but archive still has
    // to land before that reload is safe: otherwise it can render the pre-archive
    // server state and replace the row reference the response handler later removes.
    function holdCreativeTreeReload() {
      const controller = creativeTreeController();
      if (typeof controller?.beginReloadHold !== 'function' ||
          typeof controller?.endReloadHold !== 'function') return function () {};
      controller.beginReloadHold();
      return function () { controller.endReloadHold(); };
    }

    function deleteCurrent(withChildren) {
      if (!currentTree || !form.dataset.creativeId) return;
      const id = form.dataset.creativeId;
      const tree = currentTree;
      // A link displays its origin's children, but removing it only deletes the shell.
      const isLink = Boolean(inlinePayloadFromTree(tree)?.origin_id);
      withChildren = withChildren && !isLink;
      const trees = Array.from(document.querySelectorAll('.creative-tree'));
      const index = trees.indexOf(tree);
      const nextId = trees[index + 1] ? trees[index + 1].dataset.id : null;
      const parentId = tree.dataset.parentId;

      // Mark this creative as destroyed to prevent any future saves (including
      // Lexical onChange callbacks that may fire after deletion)
      destroyedCreativeIds.add(String(id));

      // CRITICAL: Remove any pending saves for this creative from the queue
      if (apiQueue) {
        apiQueue.removeByDedupeKey(`creative_${id}`);
      }

      creativesApi.destroy(id, withChildren).then((response) => {
        const parentTree = parentId ? document.getElementById(`creative-${parentId}`) : null;
        const childrenTree = document.getElementById("creative-children-" + id)
        const hasChildren = rowFlagHasChildren(treeRowElement(tree));
        // removesSubtree lets the workspace sidebar drop the server-confirmed nodes in place.
        document.dispatchEvent(new CustomEvent('creative-destroyed', { detail: destroyedEventDetail(response, id, { isLink, withChildren, hasChildren, childrenTree }) }));
        // "Delete only this" does not delete the children: DestroyService#reparent_children
        // promotes them to the deleted creative's parent. When there is a parent row we
        // refetch it below and the promoted children come back under it. When there is
        // not — a top-level creative — they are promoted to the root, and the only copy
        // of them in the DOM is inside the children container we are about to drop. That
        // would leave the tree looking empty, and hand restoreTreeEmptyState() an empty
        // container to put the "no creatives yet" card into, while the server still holds
        // the promoted rows. Refetch the root tree instead.
        //
        // Whether there are children to promote is the server's answer, carried on
        // the row's `has-children` flag — not "does the DOM hold a child row". A
        // collapsed node gets a children container that TreeBuilder marks
        // `loaded: false` and leaves empty until the user expands it, so asking the
        // container would say "no children" for every tree the user never opened.
        // The container is still consulted as well, because a child inserted
        // client-side is in the DOM before any flag round-trips.
        const promotesChildrenToRoot = removalPromotesChildren({ isLink, withChildren, parentTree, hasChildren, childrenTree });
        if (shouldRefreshRemovalParent(isLink, withChildren, childrenTree, parentTree)) {
          refreshChildren(parentTree).then(() => {
            if (parentTree) refreshRow(parentTree);
          });
        } else {
          document.getElementById("creative-children-" + id)?.remove();
        }
        // Clear dirty state so move() doesn't try to save the just-deleted creative
        isDirty = false;
        pendingSave = null;
        // move(1) is a no-op when the deleted row was the last one: it bails on the
        // missing target and leaves currentTree pointing at the row we are about to
        // detach, with the inline template still attached to it and still displayed.
        // The next Add click would then see display === 'block', read it as "close the
        // open editor" and flush a save/refresh for a creative that no longer exists —
        // so the restored CTA would need two clicks to create anything. Close the
        // editor outright, as the archive path already does.
        if (hasNextTree(tree)) {
          move(1);
        } else {
          closeEditor();
        }
        // removeTreeElement() restores the empty-state placeholder if this leaves the
        // tree with no rows (creative_tree_dom.js).
        removeTreeElement(tree);
        if (promotesChildrenToRoot) reloadCreativeTree();
      });
    }

    // The picker is a later edit request too, and the link goes to the row it
    // was opened on even if the editor has moved on by the time one is picked.
    function linkExistingCreative() {
      if (!currentTree || !form.dataset.creativeId) return;
      editTickets.take();
      const tree = currentTree, parentId = form.dataset.creativeId;

      const modal = document.getElementById('link-creative-modal')
      const controller = application.getControllerForElementAndIdentifier(modal, 'link-creative')
      if (controller) {
        controller.open(linkBtn?.getBoundingClientRect(), (item) => {
          creativesApi.linkExisting(parentId, item.id).then(() => {
            refreshChildren(tree).then(() => refreshRow(tree));
          });
        });
      }
    }

    function resetOriginTracking() {
      if (originIdInput) originIdInput.value = '';
      originalOriginId = '';
      if (linkBtn) linkBtn.style.display = '';
      if (unlinkBtn) unlinkBtn.style.display = 'none';
    }

    function startNew(parentId, container, insertBefore, beforeId = '', afterId = '', childId = '') {
      // The close save still owns the shared form and may need to recover it on
      // failure. Starting a new row here would replace that buffer and let the
      // stale completion mutate the newer session.
      if (closeSaveInProgress) return;
      editTickets.take();
      resetOriginTracking();
      const performStart = () => {
        typeEditor.load();
        let targetContainer = container || document.getElementById('creatives');
        if (targetContainer && targetContainer.matches && targetContainer.matches('creative-tree-row')) {
          targetContainer = targetContainer.parentNode;
        } else if (targetContainer && targetContainer.classList && targetContainer.classList.contains('creative-tree')) {
          const resolved = treeContainerElement(targetContainer);
          if (resolved) targetContainer = resolved;
        }

        let referenceNode = insertBefore;
        if (referenceNode && referenceNode.classList && referenceNode.classList.contains('creative-tree')) {
          const normalized = normalizeRowNode(referenceNode);
          if (normalized) referenceNode = normalized;
        }

        const level = computeNewRowLevel(parentId, referenceNode, afterId);

        const rowComponent = document.createElement('creative-tree-row');
        rowComponent.level = level;
        rowComponent.setAttribute('level', level);
        const iconSource = document.querySelector('creative-tree-row[data-edit-icon-html]') || document.getElementById('creatives');
        copyEditorIcons(rowComponent, iconSource);
        if (parentId) {
          rowComponent.parentId = parentId;
          rowComponent.setAttribute('parent-id', parentId);
          rowComponent.removeAttribute('is-root');
          rowComponent.isRoot = false;
        } else {
          rowComponent.parentId = null;
          rowComponent.setAttribute('is-root', '');
          rowComponent.isRoot = true;
        }
        rowComponent.canWrite = true;
        rowComponent.setAttribute('can-write', '');
        rowComponent.hasChildren = false;
        rowComponent.removeAttribute('has-children');
        rowComponent.expanded = true;
        rowComponent.setAttribute('expanded', '');
        rowComponent.dataset.descriptionHtml = '';
        rowComponent.dataset.progressHtml = '';

        if (referenceNode) {
          targetContainer.insertBefore(rowComponent, referenceNode);
        } else {
          targetContainer.appendChild(rowComponent);
        }
        // A row now occupies the tree — the "no sub-creatives" placeholder must go.
        hideTreeEmptyState();

        const finalizeSetup = () => {
          const newTree = rowComponent.querySelector('.creative-tree');
          if (!newTree || currentTree === newTree) return;
          newTree.dataset.parentId = parentId || '';
          newTree.dataset.level = String(level);
          newTree.draggable = false;
          hideRow(newTree);
          if (parentId) {
            const parentRow = document.querySelector(`creative-tree-row[creative-id="${parentId}"]`);
            if (parentRow) {
              parentRow.setAttribute('has-children', '');
              parentRow.hasChildren = true;
              parentRow.requestUpdate?.();
            }
          }
          currentTree = newTree;
          currentRowElement = rowComponent;
          syncInlineEditorPadding(level);
          attachTemplate(newTree);
          template.style.display = 'block';
          form.action = '/creatives';
          methodInput.value = '';
          form.dataset.creativeId = '';
          parentInput.value = parentId || '';
          beforeInput.value = beforeId || '';
          deferRowAnchor(newTree, afterId, afterInput);
          if (childInput) childInput.value = childId || '';
          resetOriginTracking();
          deactivateMarkdownMode();
          descriptionInput.value = '';
          lexicalEditor.reset(`new-${Date.now()}`);
          setProgressState(0);
          originalProgress = 0;
          if (unconvertBtn) unconvertBtn.style.display = 'none';
          pendingSave = false;
          isDirty = false;
          // The status span is shared across rows; clear the previous row's
          // "saved"/"failed" label so a blank new row doesn't inherit it.
          setSaveStatus('');
          lexicalEditor.focus();
          updateActionButtonStates();
          document.dispatchEvent(new CustomEvent('creative-editing:start', {
            detail: { creativeId: null }
          }));
        };

        if (rowComponent.updateComplete) rowComponent.updateComplete.then(finalizeSetup); else requestAnimationFrame(finalizeSetup);
      };

      if (currentTree) {
        // Same as handleEditButtonClick: don't strand the rejected draft by
        // moving the editor onto a brand-new row.
        return Promise.resolve(hideCurrent(false, { switching: true }))
          .then((result) => (result === SAVE_FAILED ? undefined : performStart()));
      }

      return performStart();
    }

    function scheduleSave() {
      editorRevision += 1;
      // Skip scheduling save for already-destroyed creatives
      const creativeId = form.dataset?.creativeId;
      if (creativeId && destroyedCreativeIds.has(String(creativeId))) return;

      pendingSave = true;
      // A prior "saved"/"failed" label would otherwise claim the freshly edited
      // buffer is persisted during the 5s debounce window, so reflect the pending
      // save the moment the buffer diverges from what was last stored. The request
      // hasn't started yet, so this is "pending" (waiting), not "saving". Gate on
      // pendingSave (just set true), not isDirty: structure-only changes (level
      // up/down, reorder) schedule a save without setting isDirty, and must not
      // keep showing the previous "saved" label.
      setSaveStatus('pending');
      saveQueue.schedule(function () { requestSave(); });
    }

    function onLexicalChange(payload) {
      if (markdownMode) return; // Ignore Lexical changes when the textarea is active
      const html = (payload && payload.html) || '';
      const markdown = (payload && payload.markdown) || '';
      descriptionInput.value = html;
      // The rich editor is now a Markdown-canonical surface: persist the Markdown
      // projection (text color/background as normalized <span> fragments) and
      // record that the rich surface authored it, so it reopens in Lexical.
      if (contentTypeInput) contentTypeInput.value = 'markdown';
      if (markdownSourceInput) markdownSourceInput.value = markdown;
      if (markdownEditorInput) markdownEditorInput.value = 'rich';
      // Mark as dirty if the HTML projection changed from original
      isDirty = (html !== originalContent);
      scheduleSave();
    }

    function onMarkdownTextareaInput() {
      const md = markdownTextarea.value;
      syncMarkdownToForm();
      isDirty = (md !== originalContent);
      scheduleSave();
      // Debounced live preview
      clearTimeout(markdownPreviewTimer);
      markdownPreviewTimer = setTimeout(() => {
        if (markdownPreview) markdownPreview.innerHTML = renderMarkdown(md);
      }, 300);

      // Like the toolbar picker, an opened inline picker is a later edit request.
      const triggerRange = markdownCreativeCommandRange(md, markdownTextarea.selectionStart);
      if (triggerRange && openCreativeLinkPicker(markdownTextarea, { triggerRange })) editTickets.take();
    }

    // Intercepts Shift+Enter via capture-phase keydown on Lexical's root element.
    // Returning true triggers preventDefault + stopImmediatePropagation.
    // Shift+Enter → addNew (save & add next)
    // Bare Enter → newline (handled by Lexical)
    function handleEditorEnterKey(event, editorInstance) {
      addNew();
      return true; // handled — suppress default behavior
    }

    function handleEditorKeyDown(event, editorInstance) {
      if (!editorInstance) return;
      if (event.key === 'Escape') {
        event.preventDefault();
        closeByUser();
        return;
      }
      if (event.key === 'Enter' && event.altKey) {
        event.preventDefault();
        addChild();
        return;
      }
      if ((event.ctrlKey || event.metaKey) && event.shiftKey && (event.key === '.' || event.key === '>')) {
        event.preventDefault();
        levelDown();
        return;
      }
      if ((event.ctrlKey || event.metaKey) && event.shiftKey && (event.key === ',' || event.key === '<')) {
        event.preventDefault();
        levelUp();
        return;
      }
      const normalizedKey = typeof event.key === 'string' ? event.key.toLowerCase() : '';
      const isArrowUp = event.key === 'ArrowUp';
      const isArrowDown = event.key === 'ArrowDown';
      const isCtrlP = normalizedKey === 'p' && (event.ctrlKey || event.metaKey);
      const isCtrlN = normalizedKey === 'n' && (event.ctrlKey || event.metaKey);

      if (!(isArrowUp || isArrowDown || isCtrlP || isCtrlN)) return;

      let atStart = false;
      let atEnd = false;
      editorInstance.getEditorState().read(() => {
        const selection = $getSelection();
        // atStart must reflect the start of the whole document, not just offset 0
        // of the current node — otherwise the start of a second paragraph (e.g.
        // right after pressing Enter) is mistaken for the top and ArrowUp jumps
        // to the row above instead of moving the cursor up. See isSelectionAtDocumentStart.
        atStart = isSelectionAtDocumentStart(selection);
        atEnd = isSelectionAtDocumentEnd(selection);
      });

      if ((isArrowUp || isCtrlP) && atStart) {
        event.preventDefault();
        // Don't call requestSave() here - move() handles async saving via queueSaveIfDirty
        move(-1);
        requestAnimationFrame(() => lexicalEditor.focus());
        return;
      }

      if ((isArrowDown || isCtrlN) && atEnd) {
        event.preventDefault();
        // Don't call requestSave() here - move() handles async saving via queueSaveIfDirty
        move(1);
        requestAnimationFrame(() => lexicalEditor.focus());
      }
    }

    if (progressInput) {
      progressInput.addEventListener('change', function () {
	editorRevision += 1;
        if (progressValue) {
          progressValue.textContent = formatProgressDisplay(readProgressValue());
        }
        completionCascadePending = false;
        const hasChildren = currentRowHasChildren();
        const shouldCascade = hasChildren && progressValueChanged();
        if (shouldCascade) {
          completionCascadePending = true;
          const alertMessage = progressInput.dataset.childrenAlertMessage;
          if (alertMessage) {
            alertDialog(alertMessage);
          }
        }
        updateProgressInputAvailability(readProgressValue());
        // Save immediately on checkbox change to prevent losing the last toggle
        // when the user navigates away before the debounce timer fires.
        pendingSave = true;
        saveQueue.cancelTimer();
        requestSave();
      });
    }

    closeBtn?.addEventListener('click', closeByUser);

    upBtn.addEventListener('click', function () {
      // Don't call requestSave() here - move() handles async saving via queueSaveIfDirty
      move(-1);
    });
    downBtn.addEventListener('click', function () {
      // Don't call requestSave() here - move() handles async saving via queueSaveIfDirty
      move(1);
    });

    if (addBtn) {
      addBtn.addEventListener('click', addNew);
    }

    if (levelDownBtn) {
      levelDownBtn.addEventListener('click', levelDown);
    }

    if (levelUpBtn) {
      levelUpBtn.addEventListener('click', levelUp);
    }

    if (archiveBtn) {
      archiveBtn.addEventListener('click', async function () {
        const creativeId = form.dataset.creativeId;
        if (!creativeId) return;
        const row = document.querySelector(`creative-tree-row[creative-id="${creativeId}"]`);
        const isArchived = row?.hasAttribute('archived');
        const confirmMsg = isArchived ? archiveBtn.dataset.restoreConfirm : archiveBtn.dataset.confirm;

        if (await confirmForCurrent(confirmMsg)) {
          const releaseTreeReload = holdCreativeTreeReload();
          // Flush the editor BEFORE the archive request goes out, not after it has
          // landed. The row is about to be removed (or the tree re-rendered), so a
          // failed flush has nowhere safe to leave the draft once the server-side
          // change is done — the previous ordering had to choose between stranding
          // the archived row on screen and discarding the user's unsaved edits.
          // Flushing first makes the failure recoverable: nothing has changed on the
          // server yet, so the whole action is simply abandoned.
          //
          // `switching: true` because the editor cannot just stay quietly open here:
          // the user asked for something that is now not happening, so they get the
          // alert. recoverFromFailedSave() keeps the draft in the editor on this row,
          // which is what that alert promises — and, because we abort, stays true.
          const flushed = await hideCurrent(undefined, { switching: true, waitForServer: true }).catch(err => {
            console.error('CreativeRowEditor: Failed to flush the editor before archiving', err);
            return SAVE_FAILED;
          });
          if (flushed === SAVE_FAILED) {
            releaseTreeReload();
            return;
          }

          // The flush above already closed the editor, so a failed request has to
          // say so: the row is still there unarchived, the editor is unexpectedly
          // gone, and nothing else reports it — creativesApi goes straight to
          // csrfFetch, bypassing the api queue whose failure listener would
          // otherwise alert. The draft is not at risk (the flush persisted it), so
          // this reports rather than recovers. Reopening the editor was considered
          // and rejected: the request is in flight for an unbounded time, and the
          // user may well have opened another row by the time it fails — stealing
          // the shared editor back would then discard a newer draft to undo a
          // cosmetic surprise.
          const reportFailure = function (err) {
            if (err) console.error('CreativeRowEditor: archive request failed', err);
            // Localized in the ERB and carried on the button, like data-confirm.
            // No literal fallback here, deliberately: an English string baked into
            // the module is exactly what this project's i18n rule forbids.
            const message = isArchived
              ? archiveBtn.dataset.restoreFailureMessage
              : archiveBtn.dataset.failureMessage;
            if (message) alertDialog(message);
          };

          const apiCall = isArchived ? creativesApi.unarchive(creativeId) : creativesApi.archive(creativeId);
          apiCall.then(res => {
            // csrfFetch resolves for any HTTP status, so a non-OK response is a
            // failure that arrives on the fulfilled path.
            if (!res || !res.ok) return reportFailure();
            // The pre-flush closed the editor before the request went out, but it
            // left the row on screen and clickable, and the request is in flight
            // for an unbounded time. So the user can reopen that row — or one of
            // its children — and start typing again before this lands. The editor
            // template is attached *inside* the row it is bound to, so dropping
            // this subtree would take that newer draft out of the document with
            // no flush and no feedback, which is the same silent loss the
            // pre-flush was introduced to stop.
            const editorIsInsideArchivedSubtree = function () {
              if (!currentTree) return false;
              const editedRow = treeRowElement(currentTree) || currentTree;
              if (row && (row === editedRow || row.contains(editedRow))) return true;
              const childrenContainer = document.getElementById(`creative-children-${creativeId}`);
              return !!childrenContainer?.contains(editedRow);
            };

            const applyToView = function () {
              if (!isArchived) {
                // Archiving: remove from view. Creative#archive! is an update_all,
                // so it fires no destroy broadcast — this is the only chance to
                // bring the empty-state placeholder back when the last row goes.
                if (editorIsInsideArchivedSubtree()) {
                  // Hand the timing to the tree controller instead of removing
                  // anything here: it holds the refetch until editing stops, so
                  // the draft stays in the editor and the archived row goes away
                  // once the user is done with it. If there is no controller to
                  // ask, the row is deliberately left in place anyway — a stale
                  // row that the next reload corrects is a far smaller failure
                  // than deleting what the user is typing.
                  reloadCreativeTree();
                  return;
                }
                const childrenContainer = document.getElementById(`creative-children-${creativeId}`);
                if (childrenContainer) childrenContainer.remove();
                removeTreeElement(row);
              } else {
                // Restoring: only the server knows where the row belongs in the
                // tree now, so refetch. Nothing is cleared here on the way: this
                // request has been in flight for an unbounded time and the user
                // may well have opened another row and started typing, and wiping
                // the container would take that row — and the editor attached
                // inside it — out of the document, discarding the newer draft.
                // reloadCreativeTree() hands the timing to the tree controller,
                // which defers the re-render until editing stops; load() then
                // replaces the container itself, so clearing it first was only
                // ever a blank flash.
                reloadCreativeTree();
              }
            };
            // The pending edit was already flushed and the editor closed above, so
            // the view can just follow the server.
            applyToView();
          }, reportFailure).finally(releaseTreeReload);
        }
      });
    }

    [[deleteBtn, false], [deleteWithChildrenBtn, true], [unlinkBtn, false]].forEach(([button, withChildren]) => button?.addEventListener('click', async function () {
      if (await confirmForCurrent(button.dataset.confirm, { danger: true })) deleteCurrent(withChildren);
    }));

    // Exposed for tests and for the document view (creative_tree_row_document_view.js)
    window.creativeRowEditor = {
      setUploadsPending: (pending) => {
        if (pending) {
          uploadCompletionPromise = new Promise((resolve) => {
            resolveUploadCompletion = resolve;
          });
        } else if (resolveUploadCompletion) {
          resolveUploadCompletion();
          uploadCompletionPromise = null;
          resolveUploadCompletion = null;
        }
        handleUploadStateChange(pending);
      },
      resolveUploadCompletion: () => {
        if (resolveUploadCompletion) {
          resolveUploadCompletion();
          uploadsPending = false;
          uploadCompletionPromise = null;
          resolveUploadCompletion = null;
          handleUploadStateChange(false);
        }
      },
      isUploadPending: () => uploadsPending,
      // Closes the editor once its draft is on the server; false when the save failed.
      flush: () => hideCurrent(undefined, { switching: true, waitForServer: true }).then((result) => result !== SAVE_FAILED)
    };

    if (linkBtn) {
      linkBtn.addEventListener('click', linkExistingCreative);
    }

    if (unconvertBtn) {
      unconvertBtn.addEventListener('click', async function () {
        const creativeId = form.dataset.creativeId;
        if (!creativeId) return;
        const confirmText = unconvertBtn.dataset.confirm;
        if (confirmText && !(await confirmForCurrent(confirmText))) return;
        const errorMessage = unconvertBtn.dataset.error || 'Failed to unconvert.';
        unconvertBtn.disabled = true;
        saveForm(currentTree, parentInput.value)
          .then(function (saveResponse) {
            if (saveResponse && saveResponse.ok === false) {
              return saveResponse
                .json()
                .catch(function () { return {}; })
                .then(function (data) {
                  alertDialog(data && data.error ? data.error : errorMessage);
                  const error = new Error('Save failed');
                  error._handled = true;
                  throw error;
                });
            }
            return creativesApi.unconvert(creativeId);
          })
          .then(function (response) {
            if (response.ok) {
              location.reload();
              return;
            }
            return response
              .json()
              .catch(function () { return {}; })
              .then(function (data) {
                alertDialog(data && data.error ? data.error : errorMessage);
              });
          })
          .catch(function (error) {
            if (error && error._handled) return;
            alertDialog(errorMessage);
          })
          .finally(function () {
            unconvertBtn.disabled = false;
          });
      });
    }

    // Metadata editor handlers
    function loadMetadataForCreative(creativeId) {
      if (!creativeId || !metadataPopup || !metadataEditor) return;
      creativesApi.get(creativeId)
        .then(function (data) {
          const metadataObj = data.data || {};
          const yamlStr = yaml.dump(metadataObj, { lineWidth: -1 });
          metadataEditor.value = yamlStr;
        })
        .catch(function (error) {
          console.error('Failed to load metadata:', error);
          alertDialog('Failed to load metadata');
        });
    }

    function isMetadataPopupVisible() {
      return metadataPopup && metadataPopup.style.display !== 'none';
    }

    if (metadataBtn && metadataPopup && metadataEditor) {
      metadataBtn.addEventListener('click', function () {
        const creativeId = form.dataset.creativeId;
        if (!creativeId) return;

        if (isMetadataPopupVisible()) {
          metadataPopup.style.display = 'none';
          return;
        }

        // A later edit request: a click waiting on a pending create must not
        // move the editor, and the popup saves to the row it was opened on.
        editTickets.take();
        metadataPopup.dataset.creativeId = creativeId;
        loadMetadataForCreative(creativeId);
        metadataPopup.style.display = 'block';
      });

      if (metadataCloseBtn) {
        metadataCloseBtn.addEventListener('click', function () {
          metadataPopup.style.display = 'none';
        });
      }

      if (metadataSaveBtn) {
        metadataSaveBtn.addEventListener('click', function () {
          const creativeId = metadataPopup.dataset.creativeId;
          if (!creativeId) return;

          try {
            // Parse YAML back to JSON
            const yamlStr = metadataEditor.value;
            const parsedData = yaml.load(yamlStr) || {};

            // Send PATCH request
            creativesApi.updateMetadata(creativeId, parsedData)
              .then(function (response) {
                if (response.ok) {
                  metadataPopup.style.display = 'none';
                } else {
                  return response.json().then(function (data) {
                    alertDialog('Failed to save metadata: ' + (data.error || 'Unknown error'));
                  });
                }
              })
              .catch(function (error) {
                console.error('Failed to save metadata:', error);
                alertDialog('Failed to save metadata');
              });
          } catch (error) {
            console.error('YAML parse error:', error);
            alertDialog('Invalid YAML format: ' + error.message);
          }
        });
      }
    }

    // Markdown toggle button
    if (toggleMarkdownBtn) {
      toggleMarkdownBtn.addEventListener('click', async function () {
        if (markdownMode) {
          // Switching from Markdown (advanced textarea) → Rich Text. The Markdown
          // stays canonical; we only flip the authoring surface to rich so it
          // reopens in Lexical, and render it to HTML for the editor view.
          const confirmMsg = toggleMarkdownBtn.dataset.confirmToRichtext;
          if (confirmMsg && !(await confirmForCurrent(confirmMsg))) return;
          const md = markdownTextarea?.value || '';
          const html = md ? renderMarkdown(md) : '';
          deactivateMarkdownMode();
          descriptionInput.value = html;
          if (md) {
            if (contentTypeInput) contentTypeInput.value = 'markdown';
            if (markdownSourceInput) markdownSourceInput.value = md;
            if (markdownEditorInput) markdownEditorInput.value = 'rich';
          }
          lexicalEditor.load(html, `creative-switch-${Date.now()}`);
          lexicalEditor.focus();
          isDirty = true;
          scheduleSave();
        } else {
          // Switching from Rich Text → Markdown (advanced textarea). Preserve the
          // content by seeding the textarea with the rich surface's current
          // Markdown projection instead of discarding it.
          const currentHtml = descriptionInput.value || '';
          if (!isHtmlEmpty(currentHtml)) {
            const confirmMsg = toggleMarkdownBtn.dataset.confirmToMarkdown;
            if (confirmMsg && !(await confirmForCurrent(confirmMsg))) return;
          }
          const existingMarkdown = markdownSourceInput ? markdownSourceInput.value : '';
          activateMarkdownMode(existingMarkdown);
          isDirty = true;
          scheduleSave();
        }
      });
    }

    // Markdown textarea input handler
    if (markdownTextarea) {
      markdownTextarea.addEventListener('input', onMarkdownTextareaInput);

      // Support keyboard shortcuts in markdown textarea
      markdownTextarea.addEventListener('keydown', function (event) {
        if (event.key === 'Escape') {
          event.preventDefault();
          closeByUser();
          return;
        }
        // Shift+Enter → add new sibling (same as Lexical)
        if (event.key === 'Enter' && event.shiftKey) {
          event.preventDefault();
          addNew();
        }
      });
    }
}
