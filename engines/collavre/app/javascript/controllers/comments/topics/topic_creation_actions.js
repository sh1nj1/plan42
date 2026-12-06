import { fetchNextTopicName, createTopicWithComments } from '../../../lib/api/topics'
import { alertDialog, confirmDialog } from '../../../lib/utils/dialog'

// Creating topics (typed name, dropped comments, dropped agent) and assigning
// or releasing a topic's primary agent.

function csrfToken() {
    return document.querySelector('meta[name="csrf-token"]').content
}

function postTopic(controller, body) {
    return fetch(`/creatives/${controller.creativeId}/topics`, {
        method: 'POST',
        headers: {
            'Content-Type': 'application/json',
            'X-CSRF-Token': csrfToken()
        },
        body: JSON.stringify(body)
    })
}

export async function selectCreatedTopic(controller, id) {
    controller._topicScrollInterrupted = false
    controller.applySelection(id, { pending: true })
    controller.reloadTopicSelection.remember(id)
    // Flush before loading topics so the response can include the new preference.
    await controller.flushSaveLastTopic(id)
    await controller.loadTopics()
}

export async function createTopic(controller, name) {
    if (!controller.creativeId || controller.creating) return

    controller.creating = true // Prevent blur from resetting immediately

    try {
        const response = await postTopic(controller, { topic: { name } })

        if (response.ok) {
            const topic = await response.json()
            await selectCreatedTopic(controller, topic.id)
            // Dispatch change event manually since we skipped the click handler
            controller.dispatch("change", { detail: { topicId: topic.id, mainTopicId: controller.mainTopicId } })
        } else {
            alertDialog(controller._i18n("create_error"))
        }
    } catch (e) {
        console.error("Error creating topic", e)
    } finally {
        controller.creating = false
    }
}

export async function createTopicAndMoveComments(controller, commentIds, topicName = null) {
    if (!controller.creativeId) return

    const name = topicName || await fetchNextTopicName(controller.creativeId)
    if (!name) return

    const result = await createTopicWithComments(controller.creativeId, name, commentIds)
    if (result.ok) {
        await selectCreatedTopic(controller, result.topic.id)
        controller.dispatch("change", { detail: { topicId: result.topic.id, mainTopicId: controller.mainTopicId } })

        // Clear selection in list controller
        const listController = controller.application.getControllerForElementAndIdentifier(
            controller.element, 'comments--list'
        )
        if (listController) listController.clearSelection()
    } else {
        alertDialog(result.error)
    }
}

// Dropping an agent that has no feedback access here is refused (it would
// mute the topic), and that is a user mistake with a fix — sharing the
// creative. A console line would leave the drop looking like it silently did
// nothing.
async function alertCreateTopicWithAgentFailure(controller, response) {
    const data = await response.json().catch(() => ({}))
    const message = data.errors?.[0] || data.error
    console.error('Failed to create topic with agent', message)
    alertDialog(message || controller._i18n('create_error'))
}

export async function createTopicWithAgent(controller, agent) {
    if (!controller.creativeId) return

    const topicName = `Talk to ${agent.name}`

    try {
        const response = await postTopic(controller, { topic: { name: topicName }, agent_id: agent.id })

        if (response.ok) {
            const topic = await response.json()
            await selectCreatedTopic(controller, topic.id)
            controller.dispatch("change", { detail: { topicId: topic.id, mainTopicId: controller.mainTopicId } })
        } else {
            await alertCreateTopicWithAgentFailure(controller, response)
        }
    } catch (e) {
        console.error('Error creating topic with agent', e)
        alertDialog(controller._i18n('create_error'))
    }
}

// Clicking the avatar of an assigned agent releases the assignment. The avatar
// sits inside the topic tag, so the click must not also fall through to
// selecting that topic.
export async function clearTopicPrimaryAgent(controller, event) {
    event.preventDefault()
    event.stopPropagation()

    const topicId = event.currentTarget.dataset.id
    if (!topicId) return

    const topic = (controller.topics || []).find(t => String(t.id) === String(topicId))
    const agentName = topic?.primary_agent?.name || ''

    const confirmed = await confirmDialog(
        controller._i18n('clear_agent_confirm').replace('%{name}', agentName)
    )
    if (!confirmed) return

    await controller.setTopicPrimaryAgent(topicId, null)
}

// Pass agent === null to release the topic's assignment.
export async function setTopicPrimaryAgent(controller, topicId, agent) {
    if (!controller.creativeId) return

    try {
        const response = await fetch(`/creatives/${controller.creativeId}/topics/${topicId}/set_primary_agent`, {
            method: 'PATCH',
            headers: {
                'Content-Type': 'application/json',
                'X-CSRF-Token': csrfToken()
            },
            body: JSON.stringify({ agent_id: agent ? agent.id : null })
        })

        const data = await response.json().catch(() => ({}))

        if (!response.ok) {
            alertDialog(data.error || controller._i18n("set_agent_error"))
            return
        }

        // Render the avatar from the response rather than waiting for the
        // WebSocket broadcast. A dropped broadcast (e.g. the topics channel
        // subscription was refused) would otherwise leave the avatar
        // invisible until the next page load. The broadcast still runs and
        // propagates the change to other connected users; re-applying it
        // here is a no-op merge.
        if (data.topic) controller.updateTopicInList(data.topic)
    } catch (e) {
        console.error('Error setting primary agent', e)
        alertDialog(controller._i18n("set_agent_error"))
    }
}
