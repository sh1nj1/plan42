import apiQueue from '../../lib/api/queue_manager';
import { revealCreativeRow } from '../queued_creative_row';
import { takeRetryDeletedIds } from '../background_creative_create';
import { restoreRowDraggable } from '../../components/creative_tree_row_document_view';
import { isFailedSaveResult } from '../creative_save_queue';
import { alertDialog } from '../../lib/utils/dialog';
import { treeRowElement } from '../creative_row_editor_helpers';
import { removeTreeElement } from '../creative_tree_dom';
import { announceEditingStop, stopEditingPing, setSaveStatus } from './editing_presence';
import { waitForUploads } from './upload_state';
import { attachTemplate, hideRow, showRow, refreshRow, refreshChildren } from './tree_refresh';

// Closing the editor: flushing the open row's edits, then either releasing the
// row or — when the flush failed — putting the editor back on it with the draft.

// Resolved by hideCurrent() when the flush-on-close save failed and the
// editor was left open on the outgoing row with the user's draft.
export const SAVE_FAILED = 'save-failed';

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
function releaseEditingPresence(session, editCreativeId) {
  stopEditingPing(session);
  announceEditingStop(editCreativeId ? parseInt(editCreativeId, 10) : null);
}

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
function recoverFromFailedSave(session, close) {
  const { tree } = close;
  session.currentTree = tree;
  session.currentRowElement = treeRowElement(tree) || session.currentRowElement;
  tree.draggable = false;
  attachTemplate(session.template, tree);
  session.template.style.display = 'block';
  // The rendered row stays hidden underneath, as it is while editing —
  // the editor is visible on top of it, so nothing is blank. The
  // empty-state card likewise stays hidden: the row still exists.
  hideRow(tree);
  session.isDirty = true;
  session.pendingSave = true;
  setSaveStatus('error');
  session.updateActionButtonStates();
  // Nothing to do about presence here: releaseEditingPresence() is only
  // called on the success path, so the ping never stopped and the row was
  // never announced as free. That also covers a never-persisted draft,
  // which has no id to re-announce with.

  if (close.switching) {
    // The caller was about to open another row; it aborts on this result,
    // so the editor keeps the draft. Without an alert that click would
    // look like it did nothing, so say why out loud. The localized string
    // is carried on the form's data-* attribute (set in the ERB) because
    // plain JS can't call the i18n `t()` helper.
    const message = session.form.dataset.saveFailedMessage;
    if (message) alertDialog(message);
  }
  return SAVE_FAILED;
}

// An emptied new row is discarded: no create will drain the uploads removed
// from it, whether by an earlier failed create or since. removeTreeElement()
// restores the placeholder when this leaves the tree empty — see
// creative_tree_dom.js.
function discardEmptiedDraft(session, tree) {
  [...takeRetryDeletedIds(tree), ...(session.lexicalEditor.getDeletedAttachments?.() || [])].forEach(session.deleteAttachment);
  removeTreeElement(tree);
}

function revealClosedRow(session, close) {
  const { tree, parentId } = close;
  if (close.wasNew && !session.form.dataset.creativeId) {
    discardEmptiedDraft(session, tree);
  } else if (!tree.querySelector('.creative-row')) {
    const parentTree = parentId ? document.getElementById(`creative-${parentId}`) : null;
    if (parentTree) {
      refreshChildren(parentTree);
    }
  } else {
    showRow(tree);
    refreshRow(tree);
  }
}

function flushOnClose(session, close) {
  const { tree, parentId, editCreativeId, waitForServer } = close;
  const { typeEditor, saveQueue } = session;
  if (!typeEditor.needsFlush(session.pendingSave, !!saveQueue.inFlight)) return apiQueue.waitFor(waitForServer ? `creative_${editCreativeId}` : null);
  // The buffer is what is being saved, so show it now instead of waiting on the server.
  revealCreativeRow(tree, session.captureBufferSnapshot());
  const flushBuffer = () => typeEditor.flush(() => waitForServer ? session.saveForm(tree, parentId) : session.requestSave(tree, parentId));
  // An in-flight save swallows the next request without sending it, so let it
  // settle first and then save the edits made since.
  return saveQueue.inFlight?.then(result => isFailedSaveResult(result) || !typeEditor.needsFlush(session.isDirty || session.pendingSave, false) ? result : flushBuffer()) ?? flushBuffer();
}

function finalizeHide(session, close) {
  session.template.style.display = 'none';
  const p = flushOnClose(session, close);
  return p.then((result) => {
    if (isFailedSaveResult(result)) return recoverFromFailedSave(session, close);
    releaseEditingPresence(session, close.editCreativeId);
    revealClosedRow(session, close);
  }, () => {
    // Rethrowing here would only strand an unhandled rejection: the
    // callers that must react to a failed save read the resolved value
    // instead, and the rest are fire-and-forget.
    return recoverFromFailedSave(session, close);
  });
}

// `switching` marks the calls that immediately open another row: the caller
// reassigns currentTree and moves the shared template as soon as the
// returned promise settles. It is deliberately a separate option rather
// than another meaning for the `event === false` argument, which only
// suppresses preventDefault(). Those callers MUST abort when hideCurrent
// resolves with SAVE_FAILED — the editor is still bound to the outgoing row
// holding the unsaved draft, and switching anyway would overwrite it.
export function hideCurrent(session, event, { switching = false, waitForServer = false } = {}) {
  if (event?.preventDefault) {
    event.preventDefault();
  }
  if (!session.currentTree) return Promise.resolve();
  const tree = session.currentTree;
  const close = {
    tree,
    parentId: session.parentInput.value,
    wasNew: !session.form.dataset.creativeId,
    editCreativeId: session.form.dataset.creativeId,
    switching,
    waitForServer,
  };
  session.closeSaveInProgress = true;

  session.currentTree = null;
  session.currentRowElement = null;
  restoreRowDraggable(tree);
  session.updateActionButtonStates();

  const closePromise = session.uploadsPending ? waitForUploads(session).then(() => finalizeHide(session, close)) : finalizeHide(session, close);
  return Promise.resolve(closePromise).finally(() => { session.closeSaveInProgress = false; });
}

// Tears the session down for a row that is already gone from the DOM, so
// hideCurrent() is not usable: its flush would try to save — and then
// re-show and refresh — a detached row. The archive handler has always
// called this, but it was never defined anywhere in the module, so
// archiving threw a ReferenceError inside its .then() and silently left the
// editor bound to the removed row.
export function closeEditor(session) {
  session.isDirty = false;
  session.pendingSave = null;
  stopEditingPing(session);
  const editCreativeId = session.form.dataset.creativeId;
  if (editCreativeId) {
    announceEditingStop(parseInt(editCreativeId, 10));
  }
  session.currentTree = null;
  session.currentRowElement = null;
  session.template.style.display = 'none';
  session.updateActionButtonStates();
}

// Flushes a never-saved row before the editor leaves it. A failed create
// resolves false with the draft kept open on the row (see hideCurrent), so
// the caller stays put instead of removing the only copy and moving on.
export function beforeNewOrMove(session) {
  return hideCurrent(session, false, { switching: true }).then((result) => result !== SAVE_FAILED);
}
