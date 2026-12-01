// Restores the workspace's scroll position on history navigation.
//
// In the creative workspace the page itself does not scroll: `body` is
// `overflow: hidden` and `.creative-workspace-shell > main` is the scroll
// container. Turbo only saves and restores the window's scroll position, and a
// restore visit swaps in a cached body whose `main` starts at scrollTop 0, so
// Back always landed at the top of the list. This keeps `main.scrollTop` per
// Turbo restoration identifier and re-applies it after restore visits render.
//
// Positions are recorded as the user scrolls, like Turbo does for the window.
// A frame that advances history pushes the new entry before it swaps content,
// so any scroll the swap causes is already attributed to the new entry.

export const WORKSPACE_SCROLL_SELECTOR = '.creative-workspace-shell > main'

export function workspaceScrollContainer(doc = document) {
  return doc.querySelector(WORKSPACE_SCROLL_SELECTOR)
}

export function createWorkspaceScrollRestoration({ doc = document, restorationId, requestFrame }) {
  const positions = new Map()
  let pendingRestore = null

  const save = () => {
    const main = workspaceScrollContainer(doc)
    const id = restorationId()
    if (main && id) positions.set(id, main.scrollTop)
  }

  const apply = () => {
    const main = workspaceScrollContainer(doc)
    if (main && pendingRestore !== null) main.scrollTop = pendingRestore
  }

  const handlers = {
    // Scroll events do not bubble, so this listens in the capture phase.
    scroll: (event) => {
      if (event.target === workspaceScrollContainer(doc)) save()
    },
    'turbo:before-visit': save,
    'turbo:visit': (event) => {
      const id = restorationId()
      pendingRestore = event.detail?.action === 'restore' && positions.has(id) ? positions.get(id) : null
    },
    'turbo:render': apply,
    'turbo:load': () => {
      if (pendingRestore === null) return
      apply()
      // The tree can grow after load; try again once layout has settled.
      const position = pendingRestore
      pendingRestore = null
      requestFrame(() => {
        const main = workspaceScrollContainer(doc)
        if (main && main.scrollTop !== position) main.scrollTop = position
      })
    }
  }

  return {
    positions,
    start() {
      Object.entries(handlers).forEach(([type, handler]) => {
        doc.addEventListener(type, handler, type === 'scroll' ? { capture: true, passive: true } : undefined)
      })
    },
    stop() {
      Object.entries(handlers).forEach(([type, handler]) => {
        doc.removeEventListener(type, handler, type === 'scroll' ? { capture: true } : undefined)
      })
    }
  }
}

export function startWorkspaceScrollRestoration(win = window) {
  const restoration = createWorkspaceScrollRestoration({
    doc: win.document,
    restorationId: () => win.Turbo?.session?.restorationIdentifier,
    requestFrame: (callback) => win.requestAnimationFrame(callback)
  })
  restoration.start()
  return restoration
}

// Started on import, like the other side-effect modules in collavre.js.
export const workspaceScrollRestoration = startWorkspaceScrollRestoration()
