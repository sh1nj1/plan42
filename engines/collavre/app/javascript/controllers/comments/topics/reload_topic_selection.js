// Keep a pending pick in this tab until the debounced preference save settles.
export default class ReloadTopicSelection {
    constructor(controller) {
        this.controller = controller
        this.initialPick = this.read()
    }

    get storageKey() {
        const userId = document.body.dataset.currentUserId
        return userId && `collavre:pending-topic-pick:${userId}`
    }

    read() {
        try {
            return JSON.parse(this.storageKey && sessionStorage.getItem(this.storageKey) || 'null')
        } catch {
            return null
        }
    }

    remember(id) {
        const key = this.storageKey
        const creativeId = String(this.controller.creativeId)
        if (!key || creativeId !== String(this.controller._renderedCreativeId)) return

        this.initialPick = undefined
        try {
            sessionStorage.setItem(key, JSON.stringify({ creativeId, topicId: id ? String(id) : "" }))
        } catch {
            // The server preference still saves when session storage is unavailable.
        }
    }

    hasPendingPickFor(effectiveCreativeId) {
        const controller = this.controller
        // A replacement controller can receive its tab's echo before loading topics.
        const pick = controller._pendingPick || this.initialPick
        return Boolean(pick) &&
            String(controller.effectiveCreativeIdFor(pick.creativeId)) === String(effectiveCreativeId)
    }

    reconcile(creativeId, effectiveCreativeId, selectionEpoch, { topicId, revision }) {
        const controller = this.controller
        this.restore(creativeId, selectionEpoch)
        return !controller.pendingPickWasSupersededWhileClosed(effectiveCreativeId, topicId, revision) &&
            controller.pickOutranks(selectionEpoch, creativeId, controller.topics, controller.archivedTopics)
    }

    restore(creativeId, selectionEpoch) {
        const pick = this.initialPick
        if (!pick || pick.creativeId !== String(creativeId)) return

        this.initialPick = undefined
        const validTopic = pick.topicId === "" || [...this.controller.topics, ...this.controller.archivedTopics]
            .some(topic => String(topic.id) === pick.topicId)
        if (!validTopic || this.controller.hasDeepLinkSelection || this.controller.selectionEpoch !== selectionEpoch || this.controller._pendingPick) {
            this.clear(pick.creativeId, pick.topicId)
            return
        }

        this.controller.selectionState.recordPick(creativeId, pick.topicId, { pending: true })
    }

    clear(creativeId, topicId) {
        const matches = pick => pick?.creativeId === String(creativeId) &&
            (topicId === undefined || pick.topicId === topicId)
        if (matches(this.initialPick)) this.initialPick = undefined
        if (!matches(this.read())) return

        try {
            sessionStorage.removeItem(this.storageKey)
        } catch {
            // Storage may become unavailable while the save is in flight.
        }
    }
}
