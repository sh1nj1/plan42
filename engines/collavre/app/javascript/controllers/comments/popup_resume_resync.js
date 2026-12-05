// Returning to the window fires `focus` and `visibilitychange` back to back.
// Each used to reload the comments list, so the server rendered it twice and
// the first response was discarded. resumeResync coalesces resume signals
// arriving within RESUME_RESYNC_DEDUPE_MS into one reload.
//
// Only in-flight or successful reloads suppress later signals. A reload that
// resolves `false` (it rendered an error, e.g. a transient 5xx while still
// online, so no `online` event follows) reopens the window so the next resume
// signal retries. `force` (used for `online`) always reloads. Signals are
// ignored while the popup is closed.
export const RESUME_RESYNC_DEDUPE_MS = 1000

const states = new WeakMap()

export function resumeResync(popup, { force = false } = {}) {
  if (popup.element.style.display !== 'flex') return

  const state = states.get(popup) || { lastAt: undefined, token: 0 }
  states.set(popup, state)
  const now = Date.now()
  if (!force && state.lastAt !== undefined && now - state.lastAt < RESUME_RESYNC_DEDUPE_MS) return

  state.lastAt = now
  const token = ++state.token
  Promise.resolve(popup.listController?.loadInitialComments()).then((ok) => {
    if (ok === false && state.token === token) state.lastAt = undefined
  })
}
