import creativesApi from '../../lib/api/creatives';
import { renderCreativeTree, dispatchCreativeTreeUpdated } from '../../creatives/tree_renderer';
import { rowRefreshGuard } from '../queued_creative_row';
import { updateRowFromData } from '../creative_inline_payload';
import { treeRowElement } from '../creative_row_editor_helpers';
import { childrenContainerForTree, expandChildrenContainer } from '../creative_tree_dom';

// The tree around the editor: hiding the row the editor covers, re-reading
// rows and children from the server, and asking the tree controller to reload.

export function hideRow(tree) {
  const row = tree.querySelector('.creative-row');
  if (row) row.style.display = 'none';
}

export function showRow(tree) {
  const row = tree.querySelector('.creative-row');
  if (row) row.style.display = '';
}

export function attachTemplate(template, tree) {
  if (!tree) return;
  const childrenContainer = tree.querySelector('.creative-children');
  if (childrenContainer && childrenContainer.parentNode === tree) {
    tree.insertBefore(template, childrenContainer);
  } else {
    tree.appendChild(template);
  }
}

export function refreshRow(tree) {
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

export function refreshChildren(tree) {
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

export function updateParentChildrenState(parentId) {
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

// Mirrors move(1)'s own lookup, so "would move(1) actually move?" is answered
// by the same question move() asks rather than by a list captured earlier.
export function hasNextTree(tree) {
  const trees = Array.from(document.querySelectorAll('.creative-tree'));
  const index = trees.indexOf(tree);
  return index !== -1 && !!trees[index + 1];
}

// Root-level equivalent of refreshChildren(parentTree): the server is the only
// place that knows what the root tree looks like now, so ask the tree controller
// to refetch it. Returns false when the controller is not reachable, leaving the
// caller's DOM as-is.
//
// Looks `window.Stimulus` up on each call rather than using a module-level
// `application`, which is captured at import time and so is undefined whenever
// this module is loaded before the host app starts Stimulus. The archive handler
// resolves its controller the same way.
//
// requestReload(), not load(): a reload replaces the whole container, so it
// detaches whichever row the editor is currently sitting on together with the
// unsaved draft in it. The controller knows whether a row is being edited and
// holds the refetch until it is not.
export function creativeTreeController() {
  const container = document.getElementById('creatives');
  if (!container) return null;
  return window.Stimulus?.getControllerForElementAndIdentifier?.(container, 'creatives--tree') || null;
}

export function reloadCreativeTree() {
  const controller = creativeTreeController();
  if (typeof controller?.requestReload !== 'function') return false;
  controller.requestReload();
  return true;
}

// A successful close releases any pending tree reload, but archive still has
// to land before that reload is safe: otherwise it can render the pre-archive
// server state and replace the row reference the response handler later removes.
export function holdCreativeTreeReload() {
  const controller = creativeTreeController();
  if (typeof controller?.beginReloadHold !== 'function' ||
      typeof controller?.endReloadHold !== 'function') return function () {};
  controller.beginReloadHold();
  return function () { controller.endReloadHold(); };
}
