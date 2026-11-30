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
  forgetExpansion(controller, creativeId)
  controller.nodesData = withoutNodes(controller.nodesData || [], new Set([creativeId]))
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

// The event lists every destroyed descendant, so only those ids are forgotten: a
// link shell's displayed children belong to its origin and stay expanded elsewhere.
function forgetExpansion(controller, id) {
  controller.expandedCreativeIds.delete(id)
  controller.committedExpandedCreativeIds.delete(id)
  controller.pendingDropDestinationIds.delete(id)
}

// A load or hover expansion that was in flight when a delete was handled in
// place answers with the pre-delete tree; never let it bring those nodes back.
export function withoutDestroyed(controller, creatives) {
  const nodes = Array.isArray(creatives) ? creatives : []
  return controller.destroyedCreativeIds?.size ? withoutNodes(nodes, controller.destroyedCreativeIds) : nodes
}

function withoutNodes(nodes, creativeIds) {
  return nodes
    .filter((node) => !creativeIds.has(String(node.id)))
    .map((node) => (Array.isArray(node.children)
      ? { ...node, children: withoutNodes(node.children, creativeIds) }
      : node))
}

// The overflow menu's delete submits into the center frame (see
// CreativesHelper#delete_current_creative_form_data). Only a delete the server
// confirmed renders the marker (CreativeDestroyable#destroy), listing every
// creative it removed, links to a deleted origin included. A delete too large to
// list in the session flash asks for a refetch instead.
export function announceFrameDelete(event) {
  const marker = event.target?.querySelector?.('template[data-destroyed-creative-ids]')
  if (!marker) return

  marker.remove()
  if (marker.dataset.destroyedCreativeIds === 'refresh') {
    document.dispatchEvent(new CustomEvent('workspace-tree:invalidate'))
    return
  }
  const creativeIds = marker.dataset.destroyedCreativeIds.split(',').filter(Boolean)
  if (creativeIds.length === 0) return

  document.dispatchEvent(new CustomEvent('creative-destroyed', {
    detail: { creativeIds, removesSubtree: true },
  }))
}

document.addEventListener('turbo:frame-load', announceFrameDelete)
