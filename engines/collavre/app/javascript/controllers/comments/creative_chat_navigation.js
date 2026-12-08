import { markChatActiveRow } from './popup_creative_progress'

// Keep workspace synchronization separate from explicit chat-open intent.
export function handleCreativeChatClick(popup, detail) {
  const { button, creativeId, highlightId, topicId, workspaceSync } = detail
  if (!button) return
  const openRequested = detail.openRequested === true
  const targetId = creativeId || button.dataset.creativeId
  if (workspaceSync && !popup.isDocked() && !openRequested) {
    closePreviousFloatingChat(popup, targetId)
    return
  }
  if (!creativeId && button.dataset.workspaceNavigationState === 'true' && popup.isDocked()) {
    popup.resetDockedToEmpty()
    return
  }
  const shouldExpand = !workspaceSync || openRequested
  if (popup.element.style.display === 'flex' && popup.element.dataset.creativeId === targetId) {
    updateCurrentChat(popup, { button, creativeId, targetId, highlightId, topicId, shouldExpand, openRequested })
    return
  }
  if (shouldExpand) popup.expandDocked({ scrollToBottom: !highlightId })
  openCreativeChat(popup, button, { creativeId, highlightId, topicId })
}

function closePreviousFloatingChat(popup, targetId) {
  if (popup.element.style.display === 'flex' && popup.element.dataset.creativeId !== String(targetId || '')) {
    popup.close()
  }
}

function updateCurrentChat(popup, { button, creativeId, targetId, highlightId, topicId, shouldExpand, openRequested }) {
  if (topicId) popup.topicsController?.selectTopic(topicId, { userInitiated: true })
  if (popup.isDocked()) {
    if (shouldExpand) popup.expandDocked({ scrollToBottom: !highlightId })
    if (highlightId) popup.reloadDockedHighlight(targetId, highlightId)
    markChatActiveRow(popup, targetId)
    return
  }
  if (openRequested) {
    if (highlightId) popup.open(button, { creativeId, highlightId })
    return
  }
  popup.close()
}

function openCreativeChat(popup, button, { creativeId, highlightId, topicId }) {
  const options = { creativeId }
  if (highlightId) options.highlightId = highlightId
  if (topicId) options.topicId = topicId
  popup.open(button, options)
}

// A fresh open drops the previous session's deep link. An opener that names
// the topic (the PDD kickoff) outranks the saved one the same way a link does.
export function resetOpeningTopic(topics, topicId) {
  if (topicId) topics?.setOverrideTopicId(topicId)
  else topics?.clearOverrideTopicId()
}
