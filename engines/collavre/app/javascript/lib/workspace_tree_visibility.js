import { CHEVRON_COLLAPSED } from '../utils/chevron_icons'

export function collapseRenderedBranches(tree, creativeId) {
  const selector = '.creative-workspace-tree-item[data-expanded="true"]'
  tree.querySelectorAll(selector).forEach((item) => {
    if (item.dataset.creativeId !== creativeId) return
    item.querySelector(':scope > .creative-workspace-tree-list')?.remove()
    item.dataset.expanded = 'false'
    const toggle = item.querySelector(':scope > .creative-workspace-tree-row > .creative-workspace-tree-branch-toggle')
    toggle.setAttribute('aria-expanded', 'false')
    toggle.innerHTML = CHEVRON_COLLAPSED
  })
}

export function deepestVisiblePathId(nodes, path, expandedCreativeIds) {
  const visibleIds = new Set()
  const collect = (items) => items.forEach((item) => {
    visibleIds.add(String(item.id))
    if (!expandedCreativeIds.has(String(item.id))) return
    collect(Array.isArray(item.children) ? item.children : [])
  })
  collect(nodes)

  return [...path].reverse().find((id) => visibleIds.has(String(id)))
}
