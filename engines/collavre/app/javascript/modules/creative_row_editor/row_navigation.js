import { nextEditorTree } from '../creative_inline_dataset';
import { isFailedSaveResult } from '../creative_save_queue';
import { treeRowElement, readRowLevel, editorPaddingForLevel } from '../creative_row_editor_helpers';
import { announceEditingStop, startEditingPresence, stopEditingPing } from './editing_presence';
import { attachTemplate, hideRow, showRow } from './tree_refresh';
import { SAVE_FAILED } from './close_flow';

// Moving the shared editor between existing rows: opening a row from its edit
// button and stepping to the row above or below.

export function syncInlineEditorPadding(session, source) {
  const { template } = session;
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

// Puts the editor on `tree`, hiding the row it covers.
function openEditorOn(session, tree) {
  session.currentTree = tree;
  session.currentRowElement = treeRowElement(tree);
  syncInlineEditorPadding(session, session.currentRowElement);
  hideRow(tree);
}

export async function handleEditButtonClick(session, tree) {
  if (!tree) return;
  // Do not let a second session take over the shared form while an earlier
  // close still owns it. The initiating switch continues below after its
  // own hideCurrent() resolves; only later, competing clicks are ignored.
  if (session.closeSaveInProgress) return;
  const wait = session.editTickets.waitToEdit(tree);
  if (wait && await wait) return;

  if (session.currentTree === tree) {
    await session.hideCurrent();
    return;
  }
  if (session.currentTree) {
    // A failed save keeps the editor on the outgoing row with the draft the
    // server rejected; loadCreative() below would replace the shared form
    // buffer and destroy it, so the switch is abandoned instead.
    if (await session.hideCurrent(false, { switching: true }) === SAVE_FAILED) return;
  }
  openEditorOn(session, tree);
  tree.draggable = false;
  attachTemplate(session.template, tree);
  session.template.style.display = 'block';
  session.loadCreative(tree);
  session.updateActionButtonStates();

  // Notify sync controller that editing started + periodic ping
  startEditingPresence(session, tree.dataset.id || session.currentRowElement?.getAttribute('creative-id'));
}

function focusAfterMove(session, delta) {
  const { lexicalEditor } = session;
  if (delta < 0 && lexicalEditor.focusAtStart) {
    lexicalEditor.focusAtStart();
  } else {
    lexicalEditor.focus();
  }
}

// Notify editing stopped on previous creative
function releasePreviousRow(session, prev, wasNew) {
  stopEditingPing(session);
  const prevCreativeId = prev.dataset?.id || session.form.dataset?.creativeId;
  if (prevCreativeId) {
    announceEditingStop(parseInt(prevCreativeId, 10));
  }

  // A new row was already flushed and shown (or discarded) above.
  if (!wasNew && prev.querySelector('.creative-row')) {
    showRow(prev);
  }
}

// Saves the outgoing row; false when the move has to stay put.
async function leaveRowForMove(session, prev) {
  if (!(await session.typeEditor.beforeMove(() => session.hideCurrent(false, { switching: true })))) return false;
  const wasNew = !session.form.dataset.creativeId;

  // Queue save if dirty (non-blocking unless uploading)
  // CRITICAL: Pass 'prev' tree explicitly because currentTree will be updated immediately after
  if (wasNew ? !(await session.beforeNewOrMove()) : isFailedSaveResult(await session.persistQueuedSave(prev))) return false;
  return { wasNew };
}

export async function move(session, delta) {
  if (!session.currentTree) return;
  const target = nextEditorTree(session.currentTree, delta);
  // A row still being created has no id to load the editor from yet.
  if (await session.editTickets.waitToEdit(target)) return;

  const prev = session.currentTree;
  const left = await leaveRowForMove(session, prev);
  if (!left) return;

  // Update UI immediately
  openEditorOn(session, target);
  attachTemplate(session.template, target);
  session.template.style.display = 'block';

  releasePreviousRow(session, prev, left.wasNew);
  session.loadCreative(target);
  focusAfterMove(session, delta);
  // Notify editing started on new creative + start ping
  startEditingPresence(session, target.dataset?.id || session.currentRowElement?.getAttribute('creative-id'));
  session.updateActionButtonStates();
}
