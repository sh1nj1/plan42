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
