import { reloadDeletedReservedTopic } from './reserved_topic_deletion'
import { scheduleUnreadCountRefresh } from './unread_counts'
import { mergeListedTopic } from '../../../lib/topic_markers'

// Changes to the cached topic lists that arrive from outside a full reload:
// channel broadcasts (deleted / updated / reordered / archived), new-message
// badges, and the archived-section badge bookkeeping. Each re-renders through
// the controller so the strip stays the single source of what is on screen.

// Move a topic between the live and archived caches without waiting for the
// reload. Every caller follows with loadTopics(), which clears this.topics
// synchronously and refills both lists when its fetch lands — so this only
// has to be right for the window in between, which is exactly the window
// isArchivedTopic is consulted in.
export function applyArchiveTransition(controller, action, topic) {
    const id = topic && topic.id
    if (!id) return

    const key = String(id)
    const known = [ ...(controller.topics || []), ...(controller.archivedTopics || []) ]
        .find(t => String(t.id) === key)
    const entry = { ...(known || {}), ...topic }

    controller.topics = (controller.topics || []).filter(t => String(t.id) !== key)
    controller.archivedTopics = (controller.archivedTopics || []).filter(t => String(t.id) !== key)

    if (action === "archived") {
        controller.archivedTopics = [ ...controller.archivedTopics, entry ]
    } else {
        controller.topics = [ ...controller.topics, entry ]
        // Nothing archived is left to clear the badge from, so drop it here
        // rather than leaving the toggle lit until the reload lands.
        pruneArchivedBadges(controller)
    }
}

// The toggle badge is derived from set size, so an id that is no longer
// archived — unarchived, deleted, or left behind by a creative switch —
// would keep it lit with no chip to click and clear it.
export function pruneArchivedBadges(controller) {
    const archivedWithNewMessages = controller.archivedWithNewMessages
    if (archivedWithNewMessages.size === 0) return
    const archivedIds = new Set((controller.archivedTopics || []).map(t => String(t.id)))
    archivedWithNewMessages.forEach(id => {
        if (!archivedIds.has(id)) archivedWithNewMessages.delete(id)
    })
}

// Topics in the server's order, followed by any cached topic the server did
// not mention (shouldn't happen, but safety).
export function orderTopicsByIds(topics, topicIds) {
    const reorderedTopics = []
    topicIds.forEach(id => {
        const topic = topics.find(t => String(t.id) === String(id))
        if (topic) reorderedTopics.push(topic)
    })

    topics.forEach(topic => {
        if (!reorderedTopics.find(t => String(t.id) === String(topic.id))) {
            reorderedTopics.push(topic)
        }
    })
    return reorderedTopics
}

function rerender(controller) {
    controller.renderTopics(controller.topics, controller.canManageTopics, controller.canCreateTopic, controller.canSetPrimaryAgent)
    controller.restoreSelection()
}

export function reorderTopicsFromServer(controller, topicIds) {
    if (!topicIds || !Array.isArray(topicIds)) return

    controller.topics = orderTopicsByIds(controller.topics, topicIds)
    rerender(controller)
}

// Archived chips show the loop marker too, so their broadcasts apply as well.
export function updateTopicInList(controller, updatedTopic) {
    if (!mergeListedTopic([controller.topics || [], controller.archivedTopics || []], updatedTopic)) return

    rerender(controller)
    // A loop marker (⚡) or name change also shows in an open topic list.
    controller.refreshOpenTopicListPopup()
}

function fallbackFromRemovedSelection(controller, topicId) {
    controller.fallbackFromRemovedTopic(topicId)
    controller.dispatch("change", { detail: { topicId: "", mainTopicId: controller.mainTopicId } })
}

export function removeTopic(controller, topicId) {
    if (!topicId || reloadDeletedReservedTopic(controller, topicId)) return

    // loadTopics clears its cache before awaiting the response. If a
    // deletion arrives in that window, the local filter has nothing to
    // retain and the old response must not rebuild the deleted chip. A
    // replacement load both invalidates that response and refills the strip.
    const topicLoadInFlight = controller.activeLoadAcknowledgementVersions.has(controller._loadTopicsVersion)
    const topics = controller.topics || []
    const archivedTopics = controller.archivedTopics || []
    const removedCurrentSelection = String(controller.currentTopicId) === String(topicId)
    if (topicLoadInFlight) {
        if (removedCurrentSelection) fallbackFromRemovedSelection(controller, topicId)
        // The cache is intentionally incomplete while loadTopics awaits.
        // Restoring against it can replace a distinct preference hidden
        // behind the removed deep link with Main. Let the replacement
        // response provide the authoritative list before restoring.
        controller.loadTopics()
        return
    }
    const nextTopics = topics.filter((topic) => String(topic.id) !== String(topicId))
    // An archived topic is deletable and now selectable, so the "deleted"
    // broadcast has to reach this cache too — nothing else does. It is the
    // only removal path that runs without a loadTopics(), so a topic dropped
    // from here would keep an openable chip and, through pruneArchivedBadges
    // never running, a lit toggle for a conversation that no longer exists.
    const nextArchivedTopics = archivedTopics.filter((topic) => String(topic.id) !== String(topicId))
    if (nextTopics.length === topics.length && nextArchivedTopics.length === archivedTopics.length &&
        !removedCurrentSelection) return

    controller.topics = nextTopics
    controller.archivedTopics = nextArchivedTopics
    pruneArchivedBadges(controller)
    if (removedCurrentSelection) fallbackFromRemovedSelection(controller, topicId)

    rerender(controller)
}

export function handleNewMessage(controller, event) {
    const topicId = event.detail.topicId
    if (!topicId) return

    // Don't show badge if we are currently in this topic (shouldn't happen due to list_controller logic, but safety check)
    if (String(controller.currentTopicId) === String(topicId)) return

    const isArchived = controller.isArchivedTopic(topicId)
    if (isArchived) controller.archivedWithNewMessages.add(String(topicId))

    const topicEl = controller.listTarget.querySelector(`.topic-tag[data-id="${topicId}"]`)
    if (topicEl) topicEl.classList.add('has-new-messages')

    scheduleUnreadCountRefresh(controller)

    // A collapsed archived section has no chip to badge, so the toggle carries
    // the notice — otherwise a message in an archived topic is invisible.
    if (isArchived) {
        controller.listTarget.querySelector('.topic-archived-toggle')?.classList.add('has-new-messages')
    }
}

export function clearNewMessageBadge(controller, topicId) {
    const topicEl = controller.listTarget.querySelector(`.topic-tag[data-id="${topicId}"]`)
    if (topicEl) {
        topicEl.classList.remove('has-new-messages')
        topicEl.querySelector('.topic-unread-badge')?.remove()
    }

    const topic = [...(controller.topics || []), ...(controller.archivedTopics || [])]
        .find(candidate => String(candidate.id) === String(topicId))
    if (topic) topic.unread_count = 0

    // The toggle aggregates every archived topic, so it only clears once none
    // of them is left unread.
    const archivedWithNewMessages = controller.archivedWithNewMessages
    if (archivedWithNewMessages.delete(String(topicId)) && archivedWithNewMessages.size === 0) {
        controller.listTarget.querySelector('.topic-archived-toggle')?.classList.remove('has-new-messages')
    }
}

export function toggleArchivedTopics(controller, event) {
    event.stopPropagation()
    controller.showingArchived = !controller.showingArchived
    // Collapsing while the open topic lives in this section is a deliberate
    // choice to hide it, so record it. Every re-render runs restoreSelection
    // → selectTopic → revealArchivedTopic, which would otherwise reopen the
    // section on any unrelated rename, reorder, or topic broadcast.
    controller.archivedCollapsedTopicId = !controller.showingArchived && controller.isArchivedTopic(controller.currentTopicId)
		? String(controller.currentTopicId)
		: null
    // No restoreSelection() here: toggling cannot invalidate the selection, and
    // renderTopics already re-applies the active class. Re-selecting would
    // re-expand the section the user just collapsed (selectTopic reveals an
    // archived selection) and pointlessly reload the message list.
    controller.renderTopics(controller.topics, controller.canManageTopics, controller.canCreateTopic, controller.canSetPrimaryAgent)
}
