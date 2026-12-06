// Keep deferred URL opens and their cleanup together across controller disconnects.
export function scheduleOpenFromUrl(controller) {
  controller.openFromUrlFrame = requestAnimationFrame(() => {
    controller.openFromUrlFrame = null
    if (controller.element.isConnected) controller.openFromUrl()
  })
}

export function clearPendingOpenFromUrl(controller) {
  if (controller.openFromUrlFrame != null) {
    cancelAnimationFrame(controller.openFromUrlFrame)
    controller.openFromUrlFrame = null
  }
  if (controller.openFromUrlObserver) {
    controller.openFromUrlObserver.disconnect()
    controller.openFromUrlObserver = null
  }
  if (controller.openFromUrlTimeout) {
    window.clearTimeout(controller.openFromUrlTimeout)
    controller.openFromUrlTimeout = null
  }
}

export function openFromUrl(popup) {
  if (popup.mobileHistory.restore()) return
  const params = new URLSearchParams(window.location.search)
  const openComments = params.get('open_comments') === 'true' || /^\d+$/.test(params.get('topic_id'))
  const commentId = popup.commentIdFromUrl()

  let creativeId = params.get('id')
  if (!creativeId) {
    const pathCreativeMatch = window.location.pathname.match(/\/creatives\/(\d+)/)
    if (pathCreativeMatch) {
      creativeId = pathCreativeMatch[1]
    }
  }

  // A comment or topic deep link can open the chat without an explicit flag.
  if ((!commentId && !openComments) || !creativeId) return
  const selector = `[name="show-comments-btn"][data-creative-id="${creativeId}"]`
  const tryOpenWithButton = () => {
    const button = document.querySelector(selector)
    if (!button) return false
    popup.clearPendingOpenFromUrl()
    popup.open(button, { highlightId: commentId || undefined })
    return true
  }

  if (tryOpenWithButton()) return

  if (popup.openFromUrlObserver) popup.openFromUrlObserver.disconnect()
  popup.openFromUrlObserver = new MutationObserver(() => {
    if (tryOpenWithButton()) {
      popup.clearPendingOpenFromUrl()
    }
  })
  popup.openFromUrlObserver.observe(document.body, { childList: true, subtree: true })

  if (popup.openFromUrlTimeout) window.clearTimeout(popup.openFromUrlTimeout)
  popup.openFromUrlTimeout = window.setTimeout(() => {
    popup.clearPendingOpenFromUrl()
  }, 5000)
}
