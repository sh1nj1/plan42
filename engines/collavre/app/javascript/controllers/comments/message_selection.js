const MULTI_CLICK_DELAY_MS = 500
const pendingClicks = new WeakMap()

export function toggleSelectionFromMessage(event, target) {
  const content = target.closest('.comment-content')
  if (!content || event.defaultPrevented) return
  if (target.closest('a, button, input, label, select, textarea, summary, img, audio, video, [contenteditable], [role="button"], [role="link"]')) return

  const checkbox = content.closest('.comment-item')?.querySelector('.comment-select-checkbox')
  if (!checkbox) return

  clearTimeout(pendingClicks.get(checkbox))
  pendingClicks.delete(checkbox)
  if (event.detail > 1 || hasSelectedText()) return

  if (event.detail === 0) {
    checkbox.click()
    return
  }

  // Let the browser recognize a double-click before making the message draggable.
  const wasChecked = checkbox.checked
  pendingClicks.set(checkbox, setTimeout(() => {
    pendingClicks.delete(checkbox)
    if (checkbox.isConnected && checkbox.checked === wasChecked && !hasSelectedText()) checkbox.click()
  }, MULTI_CLICK_DELAY_MS))
}

function hasSelectedText() {
  const selection = window.getSelection()
  return selection && !selection.isCollapsed
}
