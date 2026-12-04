// Restores the workspace's scroll position on history navigation.
//
// In the creative workspace the page itself does not scroll: `body` is
// `overflow: hidden` and `.creative-workspace-shell > main` is the scroll
// container. Turbo only saves and restores the window's scroll position, and a
// restore visit swaps in a cached body whose `main` starts at scrollTop 0, so
// Back always landed at the top of the list. This keeps `main.scrollTop` per
// Turbo restoration identifier and re-applies it after restore visits render.
// On narrow screens the same layout scrolls the window instead, so the window
// position is kept alongside it; whichever one does not scroll stays at 0.
//
// Positions are recorded as the user scrolls, like Turbo does for the window.
// A frame that advances history pushes the new entry before it swaps content,
// so any scroll the swap causes is already attributed to the new entry.
//
// The restored page is not necessarily ready when Turbo renders it: without a
// cached snapshot the tree fetches its rows asynchronously, and the workspace
// may reload its content frame to match the URL. Until those land, the target
// is clamped to the loading content. So after a restore render the target
// stays armed and is re-applied when the DOM changes or a late programmatic
// scroll moves either scroller. It is released when the user takes over
// (wheel, touch, pointer, key), another visit starts, or it times out.

export const WORKSPACE_SCROLL_SELECTOR = '.creative-workspace-shell > main'
export const RESTORE_TIMEOUT_MS = 5000
const USER_SCROLL_EVENTS = ['wheel', 'touchstart', 'pointerdown', 'keydown']

export function workspaceScrollContainer(doc = document) {
  return doc.querySelector(WORKSPACE_SCROLL_SELECTOR)
}

// Both scrollers of the workspace page: `main` on desktop, the window (the
// document's scrolling element) on narrow screens.
function readPosition(doc, main) {
  return { main: main.scrollTop, window: doc.scrollingElement.scrollTop }
}

function applyPosition(doc, position) {
  const main = workspaceScrollContainer(doc)
  if (!main) return
  const scroller = doc.scrollingElement
  if (main.scrollTop !== position.main) main.scrollTop = position.main
  if (scroller.scrollTop !== position.window) scroller.scrollTop = position.window
}

// Keeps the page at `position` as its DOM changes, until released.
// User input and the timeout also release it.
function holdScrollPosition({ doc, position, setTimer, clearTimer, timeoutMs, onRelease }) {
  const apply = () => applyPosition(doc, position)
  const observer = new doc.defaultView.MutationObserver(apply)
  const release = () => {
    observer.disconnect()
    clearTimer(timer)
    USER_SCROLL_EVENTS.forEach((type) => doc.removeEventListener(type, release, true))
    onRelease()
  }
  const timer = setTimer(release, timeoutMs)
  observer.observe(doc.documentElement, { childList: true, subtree: true })
  USER_SCROLL_EVENTS.forEach((type) => doc.addEventListener(type, release, { capture: true, passive: true }))
  apply()
  return { apply, release }
}

function toggleListeners(doc, handlers, method) {
  Object.entries(handlers).forEach(([type, handler]) => {
    doc[method](type, handler, type === 'scroll' ? { capture: true, passive: true } : undefined)
  })
}

export function createWorkspaceScrollRestoration({
  doc = document,
  restorationId,
  setTimer = (callback, delay) => setTimeout(callback, delay),
  clearTimer = (timer) => clearTimeout(timer),
  timeoutMs = RESTORE_TIMEOUT_MS
}) {
  const positions = new Map()
  // Target picked by the restore visit, applied once its page renders.
  let pendingRestore = null
  // Hold on the target while the restored page finishes loading.
  let active = null

  const save = () => {
    // While a restore is held, the clamped scroll of loading content is not the
    // user's position; keep the saved target instead.
    if (active) return
    const main = workspaceScrollContainer(doc)
    const id = restorationId()
    if (main && id) positions.set(id, readPosition(doc, main))
  }

  const finish = () => active?.release()

  const handlers = {
    // Scroll events do not bubble, so this listens in the capture phase.
    scroll: (event) => {
      if (event.target !== doc && event.target !== workspaceScrollContainer(doc)) return

      // A tree reload can write scrollTop after its DOM mutations are done.
      // Keep the history target authoritative until the hold is released.
      if (active) active.apply()
      else save()
    },
    'turbo:before-visit': save,
    'turbo:visit': (event) => {
      finish()
      const id = restorationId()
      pendingRestore = event.detail?.action === 'restore' && positions.has(id) ? positions.get(id) : null
    },
    'turbo:render': () => {
      if (pendingRestore === null) return
      const position = pendingRestore
      pendingRestore = null
      active = holdScrollPosition({ doc, position, setTimer, clearTimer, timeoutMs, onRelease: () => { active = null } })
    },
    'turbo:load': () => active?.apply()
  }

  return {
    positions,
    isRestoring: () => active !== null,
    start: () => toggleListeners(doc, handlers, 'addEventListener'),
    stop() {
      finish()
      toggleListeners(doc, handlers, 'removeEventListener')
    }
  }
}

export function startWorkspaceScrollRestoration(win = window) {
  const restoration = createWorkspaceScrollRestoration({
    doc: win.document,
    restorationId: () => win.Turbo?.session?.restorationIdentifier
  })
  restoration.start()
  return restoration
}

// Started on import, like the other side-effect modules in collavre.js.
export const workspaceScrollRestoration = startWorkspaceScrollRestoration()
