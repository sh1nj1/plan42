import apiQueue from '../../lib/api/queue_manager';
import creativesApi from '../../lib/api/creatives';
import { destroyedEventDetail, promotesChildrenToRoot as removalPromotesChildren, shouldRefreshRemovalParent } from '../creative_removal';
import { inlinePayloadFromTree } from '../creative_inline_payload';
import { alertDialog } from '../../lib/utils/dialog';
import { treeRowElement } from '../creative_row_editor_helpers';
import { removeTreeElement } from '../creative_tree_dom';
import { rowFlagHasChildren } from './progress_input';
import { refreshRow, refreshChildren, hasNextTree, reloadCreativeTree } from './tree_refresh';

// Toolbar actions that take the open creative out of the tree or rewire it:
// delete, unlink, link an existing creative, and unconvert.

// Import Stimulus application from the global window (set by host app)
const application = window.Stimulus;

function applyDestroyedCreative(session, removal, response) {
  const { id, tree, parentId, isLink, withChildren } = removal;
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
  session.isDirty = false;
  session.pendingSave = null;
  // move(1) is a no-op when the deleted row was the last one: it bails on the
  // missing target and leaves currentTree pointing at the row we are about to
  // detach, with the inline template still attached to it and still displayed.
  // The next Add click would then see display === 'block', read it as "close the
  // open editor" and flush a save/refresh for a creative that no longer exists —
  // so the restored CTA would need two clicks to create anything. Close the
  // editor outright, as the archive path already does.
  if (hasNextTree(tree)) {
    session.move(1);
  } else {
    session.closeEditor();
  }
  // removeTreeElement() restores the empty-state placeholder if this leaves the
  // tree with no rows (creative_tree_dom.js).
  removeTreeElement(tree);
  if (promotesChildrenToRoot) reloadCreativeTree();
}

export function deleteCurrent(session, withChildren) {
  if (!session.currentTree || !session.form.dataset.creativeId) return;
  const id = session.form.dataset.creativeId;
  const tree = session.currentTree;
  // A link displays its origin's children, but removing it only deletes the shell.
  const isLink = Boolean(inlinePayloadFromTree(tree)?.origin_id);
  withChildren = withChildren && !isLink;
  const parentId = tree.dataset.parentId;

  // Mark this creative as destroyed to prevent any future saves (including
  // Lexical onChange callbacks that may fire after deletion)
  session.destroyedCreativeIds.add(String(id));

  // CRITICAL: Remove any pending saves for this creative from the queue
  if (apiQueue) {
    apiQueue.removeByDedupeKey(`creative_${id}`);
  }

  const removal = { id, tree, parentId, isLink, withChildren };
  creativesApi.destroy(id, withChildren).then((response) => applyDestroyedCreative(session, removal, response));
}

// The picker is a later edit request too, and the link goes to the row it
// was opened on even if the editor has moved on by the time one is picked.
function linkExistingCreative(session) {
  if (!session.currentTree || !session.form.dataset.creativeId) return;
  session.editTickets.take();
  const tree = session.currentTree, parentId = session.form.dataset.creativeId;

  const modal = document.getElementById('link-creative-modal')
  const controller = application.getControllerForElementAndIdentifier(modal, 'link-creative')
  if (controller) {
    controller.open(session.linkBtn?.getBoundingClientRect(), (item) => {
      creativesApi.linkExisting(parentId, item.id).then(() => {
        refreshChildren(tree).then(() => refreshRow(tree));
      });
    });
  }
}

function alertResponseError(response, errorMessage) {
  return response
    .json()
    .catch(function () { return {}; })
    .then(function (data) {
      alertDialog(data && data.error ? data.error : errorMessage);
    });
}

async function unconvertCurrent(session) {
  const { unconvertBtn } = session;
  const creativeId = session.form.dataset.creativeId;
  if (!creativeId) return;
  const confirmText = unconvertBtn.dataset.confirm;
  if (confirmText && !(await session.confirmForCurrent(confirmText))) return;
  const errorMessage = unconvertBtn.dataset.error || 'Failed to unconvert.';
  unconvertBtn.disabled = true;
  session.saveForm(session.currentTree, session.parentInput.value)
    .then(function (saveResponse) {
      if (saveResponse && saveResponse.ok === false) {
        return alertResponseError(saveResponse, errorMessage).then(function () {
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
      return alertResponseError(response, errorMessage);
    })
    .catch(function (error) {
      if (error && error._handled) return;
      alertDialog(errorMessage);
    })
    .finally(function () {
      unconvertBtn.disabled = false;
    });
}

export function bindRemovalActions(session) {
  const { deleteBtn, deleteWithChildrenBtn, unlinkBtn } = session;
  [[deleteBtn, false], [deleteWithChildrenBtn, true], [unlinkBtn, false]].forEach(([button, withChildren]) => button?.addEventListener('click', async function () {
    if (await session.confirmForCurrent(button.dataset.confirm, { danger: true })) deleteCurrent(session, withChildren);
  }));
}

export function bindLinkActions(session) {
  if (session.linkBtn) {
    session.linkBtn.addEventListener('click', () => linkExistingCreative(session));
  }

  if (session.unconvertBtn) {
    session.unconvertBtn.addEventListener('click', () => unconvertCurrent(session));
  }
}
