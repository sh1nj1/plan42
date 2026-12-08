import { collavreMountPath, creativeIdFromUrl } from "./creative_link_url"
import { WORKSPACE_FRAME_ID } from "./filter_navigation"

function clickedAnchor(event) {
  const target = event.target
  return target instanceof Element ? target.closest("a[href]") : null
}

function isCreativeCommentPath(path, mountPath) {
  const parsed = new URL(path, window.location.origin)
  const creativeBasePath = `${mountPath}/creatives`
  if (!parsed.pathname.startsWith(`${creativeBasePath}/`)) return false

  return /^\/\d+\/comments\/\d+\/?$/.test(parsed.pathname.slice(creativeBasePath.length))
}

export function isPlainLinkClick(event) {
  return !event.defaultPrevented && event.button === 0 &&
    !event.metaKey && !event.ctrlKey && !event.shiftKey && !event.altKey
}

export function shouldUseDefaultNavigation(event, anchor) {
  if (!isPlainLinkClick(event)) return true
  if (anchor.hasAttribute("download")) return true
  if (anchor.target && anchor.target !== "_self") return true
  if (anchor.closest('[data-turbo="false"]')) return true
  if (anchor.closest("[contenteditable], [data-lexical-editor-root]")) return true

  const turboFrame = anchor.dataset.turboFrame
  return Boolean(turboFrame && turboFrame !== WORKSPACE_FRAME_ID)
}

function workspaceCreativePath(href) {
  try {
    const url = new URL(href, window.location.href)
    if (url.origin !== window.location.origin || isDefaultFragmentNavigation(url)) return null

    return `${url.pathname}${url.search}${url.hash}`
  } catch (_error) {
    return null
  }
}

function isDefaultFragmentNavigation(url) {
  if (!url.href.includes("#") || /^#comment_\d+$/.test(url.hash)) return false

  return url.href.split("#")[0] === window.location.href.split("#")[0]
}

export function handleCreativeLinkClick(event) {
  const anchor = clickedAnchor(event)
  if (!anchor || shouldUseDefaultNavigation(event, anchor)) return false

  const href = anchor.getAttribute("href")
  const path = workspaceCreativePath(href)
  const mountPath = collavreMountPath()
  if (!path || (!creativeIdFromUrl(path, mountPath) && !isCreativeCommentPath(path, mountPath))) return false

  if (!visitWorkspaceCreative(href, { action: anchor.dataset.turboAction })) return false

  event.preventDefault()
  return true
}

export function visitWorkspaceCreative(href, { action = "advance", doc = document, win = window } = {}) {
  if (!doc.getElementById(WORKSPACE_FRAME_ID) || !win.Turbo?.visit) return false

  win.Turbo.visit(href, { action: action || "advance", frame: WORKSPACE_FRAME_ID })
  return true
}

document.addEventListener("click", handleCreativeLinkClick)
