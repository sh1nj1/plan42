import { holdRenderForCreates, warnBeforeUnload, purgeOnUnload } from '../background_creative_create';
import { isFailedSaveResult } from '../creative_save_queue';
import { creativeSaveSnapshotIsEmpty } from '../creative_save_state';
import { createDelegatedClickHandler } from '../creative_row_editor_delegated_clicks';
import { confirmDialog, alertDialog } from '../../lib/utils/dialog';
import { serverErrorMessage } from '../../lib/api/api_error';
import { setSaveStatus, stopEditingPing, startEditingPresence } from './editing_presence';
import { handleDocumentEnter } from './editor_keys';

// Document- and window-level listeners. All of them go through the session's
// listener registry so a workspace frame swap releases them with the session.

export function initializeEventListeners(session, startNew) {
  const { listeners, template } = session;
  listeners.add(document, 'creative-edit-click', function (event) {
    const tree = event.detail?.treeElement || event.detail?.button?.closest('.creative-tree');
    if (!tree) return;
    event.preventDefault();
    session.handleEditButtonClick(tree);
  });

  listeners.add(document, 'keydown', handleDocumentEnter);

  listeners.add(document.body, 'click', createDelegatedClickHandler({
    template,
    startNew,
    hideCurrent: () => session.closeByUser(),
    handleEditButtonClick: session.handleEditButtonClick,
  }));
}

// Listen for failed requests to prevent silent data loss
function handleQueueRequestFailed(session, event) {
  const { form } = session;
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
    session.isDirty = true;
    session.pendingSave = true;
    setSaveStatus('error');
    session.updateActionButtonStates();
  }
}

export function bindQueueListeners(session) {
  // Listen for attachment deletions from queue manager
  session.listeners.add(window, 'api-queue-attachments-deleted', (event) => {
    const attachmentIds = event.detail?.attachmentIds;
    if (attachmentIds && attachmentIds.length > 0) {
      attachmentIds.forEach(session.deleteAttachment);
    }
  });

  session.listeners.add(window, 'api-queue-request-failed', (event) => handleQueueRequestFailed(session, event));
}

// Discarding the open new row's draft also deletes the uploads removed from
// it since it opened: nothing on the server refers to them. A saved row's
// removed uploads stay, as its saved content still does.
function purgeOpenDraft(session, target, remove = session.deleteAttachment) {
  return !session.form.dataset.creativeId && target.contains(session.currentTree) && session.lexicalEditor.getDeletedAttachments?.().forEach((id) => remove(id));
}

// A render flushes the open row's edits; when that fails and the user keeps
// them, the row holds later renders too, as long as they stay unsaved. A
// chosen type alone is worth saving, as saveForm() would.
function openRowGuard(session) {
  const isUnsaved = () => session.isDirty || session.pendingSave;
  const flushOpenRow = (target, tree = session.currentTree) => isUnsaved() && target.contains(tree) && !creativeSaveSnapshotIsEmpty({ ...session.captureBufferSnapshot(), creativeType: session.typeEditor.value }) ? session.saveForm(tree, session.parentInput.value).then(isFailedSaveResult, () => true).then((failed) => ((session.keptUnsavedTree = failed ? tree : null), failed)) : null;
  return {
    flush: flushOpenRow,
    keptUnsaved: (target) => !!session.keptUnsavedTree && session.keptUnsavedTree === session.currentTree && isUnsaved() && target.contains(session.currentTree),
    keep: () => !session.editingPingInterval && session.currentTree && startEditingPresence(session, session.form.dataset.creativeId),
    release: (target) => purgeOpenDraft(session, target),
  };
}

export function bindDraftGuards(session) {
  const { listeners, deleteAttachment } = session;
  // Clean up editing ping on Turbo navigation to prevent interval leak
  listeners.add(document, 'turbo:before-cache', () => stopEditingPing(session));
  const openRow = openRowGuard(session);
  const holdRender = (event) => holdRenderForCreates(event, () => confirmDialog(session.form.dataset.discardFailedDraftMessage, { danger: true }).then((agreed) => (agreed && purgeOpenDraft(session, event.target), agreed)), openRow, deleteAttachment);
  listeners.add(document, 'turbo:before-frame-render', holdRender);
  listeners.add(document, 'turbo:before-render', holdRender);
  listeners.add(window, 'beforeunload', (event) => warnBeforeUnload(event, openRow));
  // The page is gone before these deletes finish, so they must outlive it.
  const deleteOnUnload = (id) => deleteAttachment(id, { keepalive: true });
  listeners.add(window, 'pagehide', (event) => purgeOnUnload(event, () => purgeOpenDraft(session, document, deleteOnUnload), deleteOnUnload));
}
