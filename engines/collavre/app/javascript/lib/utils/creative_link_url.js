// Creative link URL helpers. Kept free of Lexical imports: link click
// navigation runs on every page, while the Lexical link node is loaded lazily.
const WORKSPACE_FRAME_ID = "creative-workspace-content"

function normalizedMountPath(mountPath) {
  const value = String(mountPath || "").trim()
  if (!value || value === "/") return ""

  return `/${value.replace(/^\/+|\/+$/g, "")}`
}

export function collavreMountPath() {
  return normalizedMountPath(
    document.getElementById(WORKSPACE_FRAME_ID)?.dataset.collavreMountPath
  )
}

export function creativeIdFromUrl(url, mountPath = collavreMountPath()) {
  const value = String(url || "")
  if (!value.startsWith("/") || value.startsWith("//")) return null

  const parsed = new URL(value, "http://collavre.local")
  const creativeBasePath = `${normalizedMountPath(mountPath)}/creatives`
  const showPath = parsed.pathname.startsWith(`${creativeBasePath}/`)
    ? parsed.pathname.slice(creativeBasePath.length)
    : ""
  const showMatch = showPath.match(/^\/(\d+)\/?$/)
  if (showMatch) return Number(showMatch[1])

  if (parsed.pathname.replace(/\/$/, "") !== creativeBasePath) return null

  const id = parsed.searchParams.get("id")
  return /^\d+$/.test(id || "") ? Number(id) : null
}
