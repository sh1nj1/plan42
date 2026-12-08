import { dropDeferredAnchor } from '../background_creative_create';
import { treeRowElement, readRowLevel } from '../creative_row_editor_helpers';
import {
  siblingOrderingForRow, treeContainerElement, nodeAfterTreeBlock, normalizeRowNode,
  ensureChildrenContainer, expandChildrenContainer, moveTreeBlock, findPreviousTree,
  getTreeLevel, setTreeLevel,
} from '../creative_tree_dom';
import { updateParentChildrenState } from './tree_refresh';
import { syncInlineEditorPadding } from './row_navigation';
import { focusDescription } from './slide_lock';

// Re-parenting the open row (level down / level up) and the level a new row
// is rendered at.

function persistStructureChange(session, newParentId, { beforeId = '', afterId = '' } = {}) {
  dropDeferredAnchor(session.currentTree);
  session.parentInput.value = newParentId || '';
  session.beforeInput.value = beforeId || '';
  session.afterInput.value = afterId || '';
  if (session.childInput) session.childInput.value = '';
  session.pendingSave = true;
  session.scheduleSave();
}

export function computeNewRowLevel(parentId, referenceNode, afterId) {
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

// Mirrors a re-parent onto the row component; '' makes it a root row.
function setRowParent(row, parentId) {
  if (!row) return;
  if (parentId) {
    row.setAttribute('parent-id', parentId);
    row.parentId = parentId;
    row.removeAttribute('is-root');
    row.isRoot = false;
  } else {
    row.removeAttribute('parent-id');
    row.parentId = null;
    row.setAttribute('is-root', '');
    row.isRoot = true;
  }
  row.requestUpdate?.();
}

function finishStructureMove(session, newLevel, newParentId) {
  setTreeLevel(session.currentTree, newLevel);
  syncInlineEditorPadding(session, newLevel);
  const row = treeRowElement(session.currentTree);
  const ordering = siblingOrderingForRow(row);
  persistStructureChange(session, newParentId, ordering);
  focusDescription(session);
  session.updateActionButtonStates();
}

function nestUnderPrevious(session, previousTree, previousId, targetContainer) {
  const { currentTree } = session;
  expandChildrenContainer(targetContainer);
  const oldParentId = currentTree.dataset?.parentId || '';
  moveTreeBlock(currentTree, targetContainer);
  currentTree.dataset.parentId = previousId;
  setRowParent(session.currentRowElement, previousId);
  updateParentChildrenState(previousId);
  if (oldParentId) updateParentChildrenState(oldParentId);
  finishStructureMove(session, getTreeLevel(previousTree) + 1, previousId);
}

export function levelDown(session) {
  if (!session.currentTree) return;
  const previousTree = findPreviousTree(session.currentTree);
  if (!previousTree) return;
  const previousId = previousTree.dataset?.id;
  // A row above still being created: level down once it has its id, unless
  // another edit request (open, close, add, ...) came in meanwhile or the
  // open row was moved (level up, move up/down) from right below it.
  if (!previousId) return session.editTickets.afterCreate(previousTree, () => findPreviousTree(session.currentTree) === previousTree && levelDown(session));
  if (previousId === session.currentTree.dataset?.id || session.currentTree.dataset?.parentId === previousId) return;
  const targetContainer = ensureChildrenContainer(previousTree);
  if (!targetContainer) return;
  nestUnderPrevious(session, previousTree, previousId, targetContainer);
}

function moveOutOfParent(session, parentTree, targetContainer) {
  const { currentTree } = session;
  const insertionPoint = nodeAfterTreeBlock(parentTree);
  moveTreeBlock(currentTree, targetContainer, insertionPoint || null);
  const grandParentId = parentTree.dataset?.parentId || '';
  if (grandParentId) {
    currentTree.dataset.parentId = grandParentId;
  } else {
    delete currentTree.dataset.parentId;
  }
  setRowParent(session.currentRowElement, grandParentId);
  return grandParentId;
}

export function levelUp(session) {
  if (!session.currentTree) return;
  const parentId = session.currentTree.dataset?.parentId;
  if (!parentId) return;
  const parentTree = document.getElementById(`creative-${parentId}`);
  if (!parentTree) return;
  const targetContainer = treeContainerElement(parentTree);
  if (!targetContainer) return;
  const grandParentId = moveOutOfParent(session, parentTree, targetContainer);
  updateParentChildrenState(parentId);
  updateParentChildrenState(grandParentId);
  if (targetContainer.classList?.contains('creative-children')) {
    expandChildrenContainer(targetContainer);
  }
  const grandParentTree = grandParentId ? document.getElementById(`creative-${grandParentId}`) : null;
  const newLevel = grandParentTree ? getTreeLevel(grandParentTree) + 1 : 1;
  finishStructureMove(session, newLevel, grandParentId);
}
