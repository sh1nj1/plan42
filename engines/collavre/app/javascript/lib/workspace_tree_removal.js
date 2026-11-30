// Deleting a creative from the workspace without losing the reader's place in
// the sidebar tree. A refetch re-renders every node of that tree, which throws
// the reader back when they are working down a long list, so a delete that took
// the creatives' whole subtrees with it drops their nodes where they are. A
// delete that promoted children to the parent (or one this tab only heard
// about over the sync channel) still needs the server's answer for where those
// children went, and is left to the caller's refetch.

export function branchSpacer() {
  const spacer = document.createElement('span')
  spacer.className = 'creative-workspace-tree-branch-spacer'
  spacer.setAttribute('aria-hidden', 'true')
  return spacer
}

// Returns true when the event was handled in place and no refetch is needed.
export function removeDestroyedSubtrees(controller, event) {
  if (event?.type !== 'creative-destroyed' || event.detail?.removesSubtree !== true) return false

  ;(event.detail.creativeIds || []).forEach((id) => removeNode(controller, String(id)))
  return true
}

function removeNode(controller, creativeId) {
  forgetExpandedSubtree(controller, controller.findNode(controller.nodesData || [], creativeId))
  controller.nodesData = withoutNode(controller.nodesData || [], creativeId)
  ;[...controller.treeTarget.querySelectorAll('.creative-workspace-tree-item[data-creative-id]')]
    .filter((item) => item.dataset.creativeId === creativeId)
    .forEach((item) => removeItem(controller, item))
}

function removeItem(controller, item) {
  const list = item.parentElement
  item.remove()
  if (!list?.isConnected || list.querySelector(':scope > .creative-workspace-tree-item')) return

  const parentItem = list.closest('.creative-workspace-tree-item')
  list.remove()
  if (parentItem) {
    controller.collapseEmptyBranch(parentItem, parentItem.dataset.creativeId)
  } else {
    controller.showStatus(controller.emptyTextValue)
  }
}

function forgetExpandedSubtree(controller, node) {
  if (!node) return

  const id = String(node.id)
  controller.expandedCreativeIds.delete(id)
  controller.committedExpandedCreativeIds.delete(id)
  controller.pendingDropDestinationIds.delete(id)
  ;(Array.isArray(node.children) ? node.children : []).forEach((child) => forgetExpandedSubtree(controller, child))
}

function withoutNode(nodes, creativeId) {
  return nodes
    .filter((node) => String(node.id) !== creativeId)
    .map((node) => (Array.isArray(node.children)
      ? { ...node, children: withoutNode(node.children, creativeId) }
      : node))
}

// The overflow menu's delete submits into the center frame (see
// CreativesHelper#delete_current_creative_form_data) and takes the creative's
// whole subtree with it. Announce it like every other delete path does.
export function announceFrameDelete(event) {
  const creativeId = event.target?.dataset?.destroyedCreativeId
  if (!creativeId || event.detail?.success !== true) return

  document.dispatchEvent(new CustomEvent('creative-destroyed', {
    detail: { creativeIds: [creativeId], removesSubtree: true },
  }))
}

document.addEventListener('turbo:submit-end', announceFrameDelete)
