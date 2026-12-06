import creativesApi from '../../lib/api/creatives';
import { alertDialog } from '../../lib/utils/dialog';
import { treeRowElement } from '../creative_row_editor_helpers';
import { removeTreeElement } from '../creative_tree_dom';
import { SAVE_FAILED } from './close_flow';
import { holdCreativeTreeReload, reloadCreativeTree } from './tree_refresh';

// The toolbar's Archive / Restore button.

// The pre-flush closed the editor before the request went out, but it
// left the row on screen and clickable, and the request is in flight
// for an unbounded time. So the user can reopen that row — or one of
// its children — and start typing again before this lands. The editor
// template is attached *inside* the row it is bound to, so dropping
// this subtree would take that newer draft out of the document with
// no flush and no feedback, which is the same silent loss the
// pre-flush was introduced to stop.
function editorIsInsideArchivedSubtree(session, row, creativeId) {
  if (!session.currentTree) return false;
  const editedRow = treeRowElement(session.currentTree) || session.currentTree;
  if (row && (row === editedRow || row.contains(editedRow))) return true;
  const childrenContainer = document.getElementById(`creative-children-${creativeId}`);
  return !!childrenContainer?.contains(editedRow);
}

// The pending edit was already flushed and the editor closed, so the view
// can just follow the server.
function applyArchiveToView(session, { row, creativeId, isArchived }) {
  if (!isArchived) {
    // Archiving: remove from view. Creative#archive! is an update_all,
    // so it fires no destroy broadcast — this is the only chance to
    // bring the empty-state placeholder back when the last row goes.
    if (editorIsInsideArchivedSubtree(session, row, creativeId)) {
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
}

// The flush already closed the editor, so a failed request has to
// say so: the row is still there unarchived, the editor is unexpectedly
// gone, and nothing else reports it — creativesApi goes straight to
// csrfFetch, bypassing the api queue whose failure listener would
// otherwise alert. The draft is not at risk (the flush persisted it), so
// this reports rather than recovers. Reopening the editor was considered
// and rejected: the request is in flight for an unbounded time, and the
// user may well have opened another row by the time it fails — stealing
// the shared editor back would then discard a newer draft to undo a
// cosmetic surprise.
function reportArchiveFailure(archiveBtn, isArchived, err) {
  if (err) console.error('CreativeRowEditor: archive request failed', err);
  // Localized in the ERB and carried on the button, like data-confirm.
  // No literal fallback here, deliberately: an English string baked into
  // the module is exactly what this project's i18n rule forbids.
  const message = isArchived
    ? archiveBtn.dataset.restoreFailureMessage
    : archiveBtn.dataset.failureMessage;
  if (message) alertDialog(message);
}

function sendArchiveRequest(session, archive, releaseTreeReload) {
  const { creativeId, isArchived } = archive;
  const reportFailure = (err) => reportArchiveFailure(session.archiveBtn, isArchived, err);
  const apiCall = isArchived ? creativesApi.unarchive(creativeId) : creativesApi.archive(creativeId);
  apiCall.then(res => {
    // csrfFetch resolves for any HTTP status, so a non-OK response is a
    // failure that arrives on the fulfilled path.
    if (!res || !res.ok) return reportFailure();
    applyArchiveToView(session, archive);
  }, reportFailure).finally(releaseTreeReload);
}

async function handleArchiveClick(session) {
  const { archiveBtn } = session;
  const creativeId = session.form.dataset.creativeId;
  if (!creativeId) return;
  const row = document.querySelector(`creative-tree-row[creative-id="${creativeId}"]`);
  const isArchived = row?.hasAttribute('archived');
  const confirmMsg = isArchived ? archiveBtn.dataset.restoreConfirm : archiveBtn.dataset.confirm;

  if (!(await session.confirmForCurrent(confirmMsg))) return;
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
  const flushed = await session.hideCurrent(undefined, { switching: true, waitForServer: true }).catch(err => {
    console.error('CreativeRowEditor: Failed to flush the editor before archiving', err);
    return SAVE_FAILED;
  });
  if (flushed === SAVE_FAILED) {
    releaseTreeReload();
    return;
  }
  sendArchiveRequest(session, { row, creativeId, isArchived }, releaseTreeReload);
}

export function bindArchiveButton(session) {
  if (session.archiveBtn) {
    session.archiveBtn.addEventListener('click', () => handleArchiveClick(session));
  }
}
