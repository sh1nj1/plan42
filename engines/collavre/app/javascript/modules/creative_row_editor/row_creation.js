import creativesApi from '../../lib/api/creatives';
import { revealCreativeRow } from '../queued_creative_row';
import { copyEditorIcons } from '../creative_inline_dataset';
import { trackCreate, postNewCreative, deferRowAnchor, takeDeferredAnchor, takeRetryDeletedIds } from '../background_creative_create';
import { bindPersistedTree } from '../persisted_creative_tree';
import { restoreRowDraggable } from '../../components/creative_tree_row_document_view';
import { isFailedSaveResult } from '../creative_save_queue';
import { creativeSaveSnapshotIsEmpty } from '../creative_save_state';
import { alertDialog } from '../../lib/utils/dialog';
import { creativeIdFrom, treeContainerElement, nodeAfterTreeBlock, normalizeRowNode } from '../creative_tree_dom';
import { hideTreeEmptyState } from '../creative_tree_empty_state';
import { setSaveStatus } from './editing_presence';
import { deactivateMarkdownMode } from './markdown_mode';
import { setProgressState } from './progress_input';
import { attachTemplate, hideRow, showRow, refreshRow } from './tree_refresh';
import { SAVE_FAILED } from './close_flow';
import { syncInlineEditorPadding } from './row_navigation';
import { computeNewRowLevel } from './structure_ops';

// Creating rows: the new-row editor (startNew), Enter / Alt+Enter from the
// open row (addNew / addChild), and the background create that lets the next
// row open before the previous one's POST returns.

export function adoptCreatedTree(session, tree, data, { parentId, fallbackRow = null }) {
  bindPersistedTree(tree, data, parentId, fallbackRow);
  takeRetryDeletedIds(tree).forEach(session.deleteAttachment);
  const parentTree = parentId ? document.getElementById(`creative-${parentId}`) : null;
  if (parentTree) refreshRow(parentTree);
}

export function applyDeferredAnchor(session, tree) {
  return takeDeferredAnchor(tree)?.then((anchor) => {
    if (!anchor || session.form.dataset.creativeId) return;
    session.afterInput.value = anchor.afterId;
    session.beforeInput.value = anchor.beforeId;
  });
}

// Enter on a new creative: paint its row from the buffer, release the
// editor, and POST in the background so the next row opens at once.
// Returns the anchor promise the next row is positioned after, or null when
// the blocking path must handle it (empty, uploading, typed, or mid-save).
function createInBackground(session, tree, parentId) {
  const { form, saveQueue } = session;
  if (session.uploadsPending || saveQueue.saving || session.typeEditor.value !== undefined) return null;
  const snapshot = session.captureBufferSnapshot();
  if (creativeSaveSnapshotIsEmpty(snapshot)) return null;
  const body = new FormData(form);
  if (!snapshot.persistProgress) body.delete('creative[progress]');
  const request = { action: form.action, body, snapshot, deletedIds: session.lexicalEditor.getDeletedAttachments?.() || [] };
  revealCreativeRow(tree, snapshot);
  tree.dataset.saveState = 'pending';
  session.isDirty = false;
  session.pendingSave = false;
  saveQueue.cancelTimer();
  session.currentTree = null;
  session.currentRowElement = null;
  session.template.style.display = 'none';
  document.dispatchEvent(new CustomEvent('creative-editing:stop', { detail: { creativeId: null } }));
  return trackCreate(tree, postNewCreative(tree, request, { afterId: session.afterInput.value, beforeId: session.beforeInput.value }, {
    save: creativesApi.save,
    // The open row's level-down may depend on the id this row just got.
    created: (data) => { adoptCreatedTree(session, tree, data, { parentId }); restoreRowDraggable(tree); refreshRow(tree); request.deletedIds.forEach(session.deleteAttachment); if (session.currentTree) session.updateActionButtonStates(); },
    failed: () => form.dataset.saveFailedMessage && alertDialog(form.dataset.saveFailedMessage),
  }));
}

// Saves the row Enter / Alt+Enter was pressed on. Resolves to { prev, wasNew }
// or false when the editor has to stay on it.
async function leaveRowForAdd(session) {
  const prev = session.currentTree;
  if (!(await session.typeEditor.beforeMove(() => session.hideCurrent(false, { switching: true })))) return false;
  const wasNew = !session.form.dataset.creativeId;
  const prevParent = session.parentInput.value;

  // Queue save if dirty (non-blocking unless uploading)
  // CRITICAL: Pass 'prev' tree explicitly
  if (!wasNew && isFailedSaveResult(await session.persistQueuedSave(prev))) return false;
  return { prev, wasNew, prevParent };
}

function startNewSibling(session, prev, anchor) {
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
  session.startNew({ parentId, container, insertBefore, beforeId, afterId });
}

export async function addNew(session) {
  if (!session.currentTree) return;

  // Prevent multiple simultaneous calls to addNew (e.g., from Lexical onChange + keyboard event)
  if (session.addNewInProgress) return;
  session.addNewInProgress = true;
  setTimeout(() => { session.addNewInProgress = false; }, 300);
  // Claimed before the awaits below so a click still waiting on a pending
  // create yields to this Enter instead of rebinding the form under it.
  session.editTickets.take();

  const left = await leaveRowForAdd(session);
  if (!left) return;
  const { prev, wasNew, prevParent } = left;

  // Editing is NOT announced as stopped here. Both branches below end in
  // startNew(), which flushes the previous row through hideCurrent() and
  // announces the stop itself once that flush succeeds. Doing it here as
  // well released the row while the flush was still in flight — the same
  // window that let a deferred tree reload delete the open editor — and,
  // for a row that had never been persisted, said nothing at all because
  // there was no id to report. addChild() has always relied on hideCurrent()
  // for this.

  if (wasNew) {
    // A new creative with content saves in the background; anything else
    // (empty, uploading, ...) still saves or cleans up before moving on.
    const anchor = createInBackground(session, prev, prevParent);
    (anchor ? Promise.resolve(true) : session.beforeNewOrMove()).then((moved) => moved && startNewSibling(session, prev, anchor)).finally(() => {
      session.addNewInProgress = false;
    });
  } else {
    // For existing creatives, show the row if it exists and proceed
    if (prev.querySelector('.creative-row')) {
      showRow(prev);
    }
    startNewSibling(session, prev);
    session.addNewInProgress = false;
  }
}

function startNewChild(session, prev) {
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
  session.startNew({ parentId, container, insertBefore, beforeId });
}

export async function addChild(session) {
  if (!session.currentTree) return;
  session.editTickets.take();
  const left = await leaveRowForAdd(session);
  if (!left) return;
  const { prev, wasNew } = left;

  if (wasNew) {
    // For new creatives, still need to save or cleanup
    session.beforeNewOrMove().then((moved) => moved && startNewChild(session, prev));
  } else {
    // For existing creatives, show the row if it exists and proceed
    if (prev.querySelector('.creative-row')) {
      showRow(prev);
    }
    startNewChild(session, prev);
  }
}

function resolveTargetContainer(container) {
  let targetContainer = container || document.getElementById('creatives');
  if (targetContainer && targetContainer.matches && targetContainer.matches('creative-tree-row')) {
    targetContainer = targetContainer.parentNode;
  } else if (targetContainer && targetContainer.classList && targetContainer.classList.contains('creative-tree')) {
    const resolved = treeContainerElement(targetContainer);
    if (resolved) targetContainer = resolved;
  }
  return targetContainer;
}

function resolveReferenceNode(insertBefore) {
  let referenceNode = insertBefore;
  if (referenceNode && referenceNode.classList && referenceNode.classList.contains('creative-tree')) {
    const normalized = normalizeRowNode(referenceNode);
    if (normalized) referenceNode = normalized;
  }
  return referenceNode;
}

function buildNewRowComponent(parentId, level) {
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
  return rowComponent;
}

function prepareNewTree(newTree, { parentId, level }) {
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
}

function resetFormForNewRow(session, newTree, spec) {
  const { form } = session;
  form.action = '/creatives';
  session.methodInput.value = '';
  form.dataset.creativeId = '';
  session.parentInput.value = spec.parentId || '';
  session.beforeInput.value = spec.beforeId || '';
  deferRowAnchor(newTree, spec.afterId, session.afterInput);
  if (session.childInput) session.childInput.value = spec.childId || '';
  session.resetOriginTracking();
  deactivateMarkdownMode(session);
  session.descriptionInput.value = '';
  session.lexicalEditor.reset(`new-${Date.now()}`);
  setProgressState(session, 0);
  session.originalProgress = 0;
  if (session.unconvertBtn) session.unconvertBtn.style.display = 'none';
  session.pendingSave = false;
  session.isDirty = false;
}

function finalizeNewRow(session, rowComponent, spec) {
  const newTree = rowComponent.querySelector('.creative-tree');
  if (!newTree || session.currentTree === newTree) return;
  prepareNewTree(newTree, spec);
  session.currentTree = newTree;
  session.currentRowElement = rowComponent;
  syncInlineEditorPadding(session, spec.level);
  attachTemplate(session.template, newTree);
  session.template.style.display = 'block';
  resetFormForNewRow(session, newTree, spec);
  // The status span is shared across rows; clear the previous row's
  // "saved"/"failed" label so a blank new row doesn't inherit it.
  setSaveStatus('');
  session.lexicalEditor.focus();
  session.updateActionButtonStates();
  document.dispatchEvent(new CustomEvent('creative-editing:start', {
    detail: { creativeId: null }
  }));
}

function performStartNew(session, spec) {
  session.typeEditor.load();
  const targetContainer = resolveTargetContainer(spec.container);
  const referenceNode = resolveReferenceNode(spec.insertBefore);
  const level = computeNewRowLevel(spec.parentId, referenceNode, spec.afterId);
  const rowComponent = buildNewRowComponent(spec.parentId, level);

  if (referenceNode) {
    targetContainer.insertBefore(rowComponent, referenceNode);
  } else {
    targetContainer.appendChild(rowComponent);
  }
  // A row now occupies the tree — the "no sub-creatives" placeholder must go.
  hideTreeEmptyState();

  const finalizeSetup = () => finalizeNewRow(session, rowComponent, { ...spec, level });
  if (rowComponent.updateComplete) rowComponent.updateComplete.then(finalizeSetup); else requestAnimationFrame(finalizeSetup);
}

// `spec`: { parentId, container, insertBefore, beforeId, afterId, childId }.
export function startNew(session, spec) {
  // The close save still owns the shared form and may need to recover it on
  // failure. Starting a new row here would replace that buffer and let the
  // stale completion mutate the newer session.
  if (session.closeSaveInProgress) return;
  session.editTickets.take();
  session.resetOriginTracking();
  const performStart = () => performStartNew(session, spec);

  if (session.currentTree) {
    // Same as handleEditButtonClick: don't strand the rejected draft by
    // moving the editor onto a brand-new row.
    return Promise.resolve(session.hideCurrent(false, { switching: true }))
      .then((result) => (result === SAVE_FAILED ? undefined : performStart()));
  }

  return performStart();
}
