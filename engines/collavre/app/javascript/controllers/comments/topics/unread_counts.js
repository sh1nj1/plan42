// Per-topic unread counts. A new message only marks its chip right away; the
// numbers come from a debounced re-fetch of the topic list, which is merged
// into the cached topics (and into a load still in flight, via the overlay)
// without re-rendering the strip.

export const UNREAD_COUNT_REFRESH_DELAY = 250

export function applyUnreadCounts(topics = [], counts = null) {
    if (!counts) return topics

    return topics.map(topic => counts.has(String(topic.id))
        ? { ...topic, unread_count: counts.get(String(topic.id)) }
        : topic)
}

export function unreadCountsFrom(data) {
    const activeTopics = Array.isArray(data) ? data : data.topics
    return new Map(
        [...(activeTopics || []), ...(data.archived_topics || [])]
            .map(topic => [String(topic.id), Number(topic.unread_count) || 0])
    )
}

export function refreshRenderedUnreadCounts(listEl, topics, archivedTopics) {
    const topicsById = new Map(
        [...(topics || []), ...(archivedTopics || [])]
            .map(topic => [String(topic.id), topic])
    )

    listEl.querySelectorAll('.topic-tag[data-id]').forEach(topicEl => {
        const topic = topicsById.get(String(topicEl.dataset.id))
        if (!topic || topicEl.querySelector('.topic-edit-input')) return

        const count = Number(topic.unread_count) || 0
        const badge = topicEl.querySelector('.topic-unread-badge')
        if (count <= 0) {
            badge?.remove()
            return
        }
        if (badge) {
            badge.textContent = String(count)
            return
        }

        const newBadge = document.createElement('span')
        newBadge.className = 'topic-unread-badge'
        newBadge.textContent = String(count)
        topicEl.insertBefore(newBadge, topicEl.querySelector('button'))
    })
}

// One refresh at a time; a request arriving while one is in flight queues a
// single follow-up instead of piling up fetches.
export function scheduleUnreadCountRefresh(controller) {
    if (controller._unreadCountRefreshInFlight) {
        controller._unreadCountRefreshQueued = true
        return
    }
    if (controller._unreadCountRefreshTimer) return

    controller._unreadCountRefreshTimer = setTimeout(() => {
        controller._unreadCountRefreshTimer = null
        controller._unreadCountRefreshInFlight = true
        controller.refreshUnreadCounts()
            .catch(error => console.error("Failed to refresh topic unread counts", error))
            .finally(() => {
                controller._unreadCountRefreshInFlight = false
                if (!controller._unreadCountRefreshQueued) return

                controller._unreadCountRefreshQueued = false
                scheduleUnreadCountRefresh(controller)
            })
    }, UNREAD_COUNT_REFRESH_DELAY)
}

export function cancelUnreadCountRefresh(controller) {
    clearTimeout(controller._unreadCountRefreshTimer)
    controller._unreadCountRefreshTimer = null
    controller._unreadCountRefreshQueued = false
}

export async function refreshUnreadCounts(controller) {
    if (!controller.creativeId) return

    const creativeId = String(controller.creativeId)
    const loadVersion = controller._loadTopicsVersion
    const response = await fetch(`/creatives/${creativeId}/topics`)
    if (!response.ok) return

    const data = await response.json()
    if (String(controller.creativeId) !== creativeId || controller._loadTopicsVersion !== loadVersion) return

    const counts = unreadCountsFrom(data)
    controller._unreadCountsOverlay = { loadVersion, counts }
    controller.topics = applyUnreadCounts(controller.topics, counts)
    controller.archivedTopics = applyUnreadCounts(controller.archivedTopics, counts)
    if (controller.currentTopicId) controller.clearNewMessageBadge(controller.currentTopicId)
    refreshRenderedUnreadCounts(controller.listTarget, controller.topics, controller.archivedTopics)
    controller.refreshOpenTopicListPopup()
}
