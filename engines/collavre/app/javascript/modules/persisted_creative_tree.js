import { treeRowElement } from './creative_row_editor_helpers'
import { forgetFailedChain } from './background_creative_create'

// Points a just-created tree, and its row component, at its new server id.
export function bindPersistedTree(tree, data, parentId, fallbackRow) {
  if (!tree) return
  tree.id = `creative-${data.id}`
  tree.dataset.id = data.id
  tree.dataset.parentId = parentId || ''
  const rowEl = treeRowElement(tree) || fallbackRow
  if (rowEl) {
    bindRowComponent(rowEl, data.id, tree.dataset.level, parentId)
    applyCreatedRowControls(rowEl, data.progress_html)
  }
  forgetFailedChain(tree)
}

// A row drawn on the client has no chat button: that lives in the server's
// progress markup. The create response carries it, so the button shows as
// soon as the row has an id rather than after a later refetch, which an
// in-flight save can skip. A creative just created has nothing on the row
// worth keeping, so the server markup replaces it whole.
function applyCreatedRowControls(rowEl, html) {
  if (typeof html !== 'string' || !html) return
  rowEl.progressHtml = html
  rowEl.dataset.progressHtml = html
}

function bindRowComponent(rowEl, id, levelValue, parentId) {
  rowEl.setAttribute('creative-id', id)
  rowEl.creativeId = id
  const creativeLink = `/creatives/${id}`
  rowEl.setAttribute('link-url', creativeLink)
  rowEl.linkUrl = creativeLink
  if (levelValue) {
    rowEl.setAttribute('level', levelValue)
    rowEl.level = Number(levelValue)
  }
  if (parentId) {
    rowEl.setAttribute('parent-id', parentId)
    rowEl.parentId = parentId
    rowEl.removeAttribute('is-root')
    rowEl.isRoot = false
  } else {
    rowEl.removeAttribute('parent-id')
    rowEl.parentId = null
    rowEl.setAttribute('is-root', '')
    rowEl.isRoot = true
  }
  rowEl.canWrite = true
  rowEl.setAttribute('can-write', '')
  rowEl.requestUpdate?.()
}
