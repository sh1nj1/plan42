import { reloadDeletedReservedTopic } from './reserved_topic_deletion'
import { alertDialog, confirmDialog } from '../../../lib/utils/dialog'

// Server round-trips that change an existing topic: reorder, rename, delete,
// archive and restore. Each reconciles the strip afterwards through the
// controller (loadTopics / renderTopics / restoreSelection), so a failure
// always falls back to the server's view.

// Read at request time, and deliberately without optional chaining: a missing
// token throws inside the caller's try block, as it always has.
function csrfToken() {
    return document.querySelector('meta[name="csrf-token"]').content
}

export async function saveTopicOrder(controller, topicIds) {
    if (!controller.creativeId) return

    try {
        const response = await fetch(`/creatives/${controller.creativeId}/topics/reorder`, {
            method: 'POST',
            headers: {
                'Content-Type': 'application/json',
                'X-CSRF-Token': csrfToken()
            },
            body: JSON.stringify({ topic_ids: topicIds })
        })

        if (!response.ok) {
            console.error('Failed to save topic order')
            // Reload to restore server state
            controller.loadTopics()
        }
    } catch (e) {
        console.error('Error saving topic order', e)
        controller.loadTopics()
    }
}

function handleTopicDeleted(controller, topicId, { deletingSelectedTopic, scrollInterruptionVersion }) {
    // The server can broadcast "deleted" before this response. In
    // that case removeTopic() has already cleared currentTopicId,
    // but this local removal should still reveal All Messages.
    // A newer wheel/touch gesture always wins, though.
    if (deletingSelectedTopic
        && controller._topicScrollInterruptionVersion === scrollInterruptionVersion) controller._topicScrollInterrupted = false
    if (reloadDeletedReservedTopic(controller, topicId)) return
    if (String(controller.currentTopicId) === String(topicId)) {
        // Release deep links before loadTopics restores selection.
        controller.fallbackFromRemovedTopic(topicId)
        controller.dispatch("change", { detail: { topicId: "", mainTopicId: controller.mainTopicId } })
    }
    controller.loadTopics()
}

export async function deleteTopic(controller, event) {
    event.stopPropagation()
    // Capture the topic id BEFORE awaiting the dialog: once the click
    // dispatch completes, event.currentTarget is reset to null, so reading
    // it after `await` throws. confirmDialog made this handler async, which
    // exposed the latent stale-currentTarget hazard (the old sync confirm()
    // never yielded the event loop).
    const topicId = event.currentTarget.dataset.id
    const confirmText = controller.listTarget.dataset.confirmDeleteText || "This will delete all messages in this topic. Are you sure?"
    if (!(await confirmDialog(confirmText, { danger: true }))) return

    if (!topicId) return

    const deletingSelectedTopic = String(controller.currentTopicId) === String(topicId)
    const scrollInterruptionVersion = controller._topicScrollInterruptionVersion

    try {
        const response = await fetch(`/creatives/${controller.creativeId}/topics/${topicId}`, {
            method: 'DELETE',
            headers: {
                'X-CSRF-Token': csrfToken()
            }
        })

        if (response.ok) {
            handleTopicDeleted(controller, topicId, { deletingSelectedTopic, scrollInterruptionVersion })
        } else {
            alertDialog(controller._i18n("delete_error"))
        }
    } catch (e) {
        console.error("Error deleting topic", e)
    }
}

function patchTopic(controller, topicId, action) {
    return fetch(`/creatives/${controller.creativeId}/topics/${topicId}/${action}`, {
        method: 'PATCH',
        headers: {
            'X-CSRF-Token': csrfToken()
        }
    })
}

function handleTopicArchived(controller, topicId) {
    if (String(controller.currentTopicId) === String(topicId)) {
        controller._topicScrollInterrupted = false
        // Either reload (the local one or the archive broadcast's) can beat
        // the debounced fallback save and report the old topic as selected.
        controller.archivedAwayTopicId = String(topicId)
        controller.reloadTopicSelection.clear(controller.creativeId, String(topicId))
        controller.currentTopicId = ""
        controller.dispatch("change", { detail: { topicId: "", mainTopicId: controller.mainTopicId } })
    }
    // The actor has the same stale-membership window as everyone
    // receiving the broadcast, so close it on this side too.
    controller.applyArchiveTransition("archived", { id: topicId })
    controller.loadTopics()
}

export async function archiveTopic(controller, event) {
    event.stopPropagation()
    const topicId = event.currentTarget.dataset.id
    if (!topicId) return

    try {
        const response = await patchTopic(controller, topicId, 'archive')

        if (response.ok) {
            handleTopicArchived(controller, topicId)
        } else {
            alertDialog(controller._i18n("archive_error"))
        }
    } catch (e) {
        console.error("Error archiving topic", e)
    }
}

export async function unarchiveTopic(controller, event) {
    event.stopPropagation()
    const topicId = event.currentTarget.dataset.id
    if (!topicId) return

    try {
        const response = await patchTopic(controller, topicId, 'unarchive')

        if (response.ok) {
            controller.applyArchiveTransition("unarchived", { id: topicId })
            controller.loadTopics()
        } else {
            alertDialog(controller._i18n("restore_error"))
        }
    } catch (e) {
        console.error("Error restoring topic", e)
    }
}

export async function updateTopic(controller, topicId, name) {
    if (!controller.creativeId) return

    try {
        const response = await fetch(`/creatives/${controller.creativeId}/topics/${topicId}`, {
            method: 'PATCH',
            headers: {
                'Content-Type': 'application/json',
                'X-CSRF-Token': csrfToken()
            },
            body: JSON.stringify({ topic: { name } })
        })

        if (response.ok) {
            const updatedTopic = await response.json()
            const index = controller.topics.findIndex(t => String(t.id) === String(topicId))
            if (index !== -1) {
                controller.topics[index] = { ...controller.topics[index], ...updatedTopic }
            }
            controller.renderTopics(controller.topics, controller.canManageTopics, controller.canCreateTopic, controller.canSetPrimaryAgent)
            controller.restoreSelection()
        } else {
            alertDialog(controller._i18n("update_error"))
            controller.loadTopics() // Reload to restore state
        }
    } catch (e) {
        console.error("Error updating topic", e)
        controller.loadTopics()
    }
}
