import { updateRemovalButtons } from '../creative_removal';
import { listAllTreeNodes, findPreviousTree, treeContainerElement } from '../creative_tree_dom';

// Enables and disables the inline toolbar's buttons for the row the editor is
// on. Split per button group; the order of the DOM writes is unchanged.

function updateMoveButtons(session, hasCurrent) {
  const { upBtn, downBtn } = session;
  const trees = hasCurrent ? listAllTreeNodes() : [];
  const index = hasCurrent ? trees.indexOf(session.currentTree) : -1;

  if (upBtn) upBtn.disabled = !(hasCurrent && index > 0);
  if (downBtn) downBtn.disabled = !(hasCurrent && index >= 0 && index < trees.length - 1);
}

function canLevelDown(currentTree) {
  if (!currentTree) return false;
  const previousTree = findPreviousTree(currentTree);
  const previousId = previousTree?.dataset?.id;
  return Boolean(previousTree && previousId && previousId !== currentTree.dataset?.parentId);
}

function canLevelUp(currentTree) {
  if (!currentTree) return false;
  const parentId = currentTree.dataset?.parentId;
  const parentTree = parentId ? document.getElementById(`creative-${parentId}`) : null;
  const targetContainer = parentTree ? treeContainerElement(parentTree) : null;
  return Boolean(parentId && parentTree && targetContainer);
}

function updateLevelButtons(session) {
  if (session.levelDownBtn) session.levelDownBtn.disabled = !canLevelDown(session.currentTree);
  if (session.levelUpBtn) session.levelUpBtn.disabled = !canLevelUp(session.currentTree);
}

function updateArchiveButton(session, hasCreativeId) {
  const { archiveBtn } = session;
  if (!archiveBtn) return;
  archiveBtn.disabled = !hasCreativeId;
  // Toggle label between Archive / Restore based on creative state
  const targetRow = hasCreativeId ? document.querySelector(`creative-tree-row[creative-id="${session.form.dataset.creativeId}"]`) : null;
  const isArchived = targetRow?.hasAttribute('archived');
  archiveBtn.textContent = isArchived ? (archiveBtn.dataset.restoreLabel || 'Restore') : (archiveBtn.dataset.archiveLabel || 'Archive');
}

function updateRemovalActionButtons(session, hasCreativeId) {
  const { deletePopupToggle, deleteBtn, deleteWithChildrenBtn } = session;
  if (deletePopupToggle) deletePopupToggle.disabled = !hasCreativeId;
  updateArchiveButton(session, hasCreativeId);
  updateRemovalButtons(deleteBtn, deleteWithChildrenBtn, Boolean(session.originalOriginId));
  if (deleteBtn) deleteBtn.disabled = !hasCreativeId;
  if (deleteWithChildrenBtn) deleteWithChildrenBtn.disabled = !hasCreativeId;
}

function updateLinkButtons(session, hasCreativeId) {
  const { linkBtn, unlinkBtn, unconvertBtn } = session;
  if (linkBtn) linkBtn.disabled = !hasCreativeId || linkBtn.style.display === 'none';
  if (unlinkBtn) unlinkBtn.disabled = !hasCreativeId || unlinkBtn.style.display === 'none';
  if (unconvertBtn) {
    const unconvertVisible = unconvertBtn.style.display !== 'none';
    const hasParent = Boolean(session.parentInput.value);
    unconvertBtn.disabled = !(hasCreativeId && hasParent && unconvertVisible);
  }
}

export function updateActionButtonStates(session) {
  const hasCurrent = Boolean(session.currentTree);
  const hasCreativeId = Boolean(session.form.dataset?.creativeId);

  updateMoveButtons(session, hasCurrent);
  updateLevelButtons(session);
  updateRemovalActionButtons(session, hasCreativeId);
  updateLinkButtons(session, hasCreativeId);

  if (session.addBtn) session.addBtn.disabled = !hasCurrent;
  if (session.closeBtn) session.closeBtn.disabled = session.uploadsPending || !hasCurrent;
}
