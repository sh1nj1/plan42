import { deepestVisiblePathId } from './workspace_tree_visibility'

export function renderWorkspaceTree(controller, nodes, { syncChat = true, reconcile = false } = {}) {
  controller.nodesData = nodes
  const list = controller.treeTarget.firstElementChild
  if (nodes.length === 0) {
    controller.showStatus(controller.emptyTextValue)
  } else if (reconcile && list?.matches('.creative-workspace-tree-list')) {
    reconcileList(controller, list, nodes)
  } else {
    controller.activeId = deepestVisiblePathId(nodes, controller.currentPathValue, controller.expandedCreativeIds)
    controller.treeTarget.replaceChildren(controller.buildList(nodes))
  }
  controller.syncFromWorkspaceFrame(undefined, { syncChat })
}

function reconcileList(controller, list, nodes, position = { parentId: null, level: 1 }) {
  const existing = new Map(Array.from(list.children, item => [item.dataset.creativeId, item]))
  const nextItems = nodes.map(node => {
    const id = String(node.id)
    const previous = existing.get(id)
    existing.delete(id)
    const item = reconcileItem(controller, previous, node, position)
    if (previous && item !== previous) previous.remove()
    return item
  })
  existing.forEach(item => item.remove())
  let next = list.firstElementChild
  nextItems.forEach(item => {
    if (item !== next) list.insertBefore(item, next)
    next = item.nextElementSibling
  })
}

function reconcileItem(controller, item, node, { parentId, level }) {
  const old = controller.renderedNodes.get(item)
  // Compare server values to preserve client state such as translated labels.
  const fields = ['parent_id', 'label', 'snippet', 'url', 'can_comment', 'has_children']
  const children = node.children || []
  const expanded = controller.expandedCreativeIds.has(String(node.id)) && (node.has_children || children.length > 0)
  const rowChanged = !old || fields.some(field => old[field] !== node[field])
  if (rowChanged || item.dataset.expanded !== String(Boolean(expanded))) {
    const replacement = controller.buildNode(node, parentId, level)
    controller.renderedNodes.set(replacement, node)
    return replacement
  }
  if (expanded) reconcileList(controller, item.lastElementChild, children, { parentId: node.id, level: level + 1 })
  return item
}
