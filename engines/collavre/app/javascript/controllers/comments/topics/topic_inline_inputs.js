import { addTopicButtonHtml, newTopicInputHtml, topicEditInputHtml } from './topic_chip_html'
import { refreshRenderedUnreadCounts } from './unread_counts'

// The two inline text inputs on the strip: the "+" creation input in the
// creation container, and the rename input that replaces an active chip.

export function renderAddButton(controller) {
    controller.creationContainerTarget.innerHTML = addTopicButtonHtml()
}

// Write permission is sufficient for topic creation.
export function renderCreationContainer(controller, canCreateTopic) {
    if (!controller.hasCreationContainerTarget) return
    const container = controller.creationContainerTarget

    container.hidden = !canCreateTopic
    if (!canCreateTopic) {
        container.replaceChildren()
        return
    }

    // renderTopics re-runs on every topic broadcast; don't wipe a name being typed.
    // `creating` marks an already-submitted name, whose input must give way to the button.
    // A draft only survives re-renders of the creative it was typed for: chat-nav
    // switches creatives without blurring, and posting it there is the wrong creative.
    const draftIsCurrent = String(controller._draftCreativeId) === String(controller.creativeId)
    if (!controller.creating && draftIsCurrent && container.querySelector('.topic-input')) return

    renderAddButton(controller)
}

export function openTopicInputFromShortcut(controller, event) {
    if (event.defaultPrevented || event.isComposing || controller.creating || !controller.hasCreationContainerTarget) return
    if (String(controller._renderedCreativeId) !== String(controller.creativeId)) return

    const container = controller.creationContainerTarget
    if (container.hidden || !container.checkVisibility({ visibilityProperty: true })) return

    const input = container.querySelector('.topic-input')
    if (!input) return controller.showInput(event)

    event.preventDefault()
    input.focus()
}

export function showInput(controller, event) {
    event.preventDefault()
    if (!controller.hasCreationContainerTarget) return
    const container = controller.creationContainerTarget

    controller._draftCreativeId = controller.creativeId
    const placeholder = controller.listTarget.dataset.newTopicPlaceholder || "New Topic"
    container.innerHTML = newTopicInputHtml(placeholder)

    const input = container.querySelector('input')
    requestAnimationFrame(() => input.focus())
}

export function resetInput(controller) {
    // Small delay to allow enter key to process first if that was the cause
    setTimeout(() => {
        if (controller.hasCreationContainerTarget && !controller.creating) {
            renderAddButton(controller)
        }
    }, 200)
}

export function handleInputKey(controller, event) {
    if (event.key === 'Enter') {
        event.preventDefault()
        const name = event.target.value.trim()
        if (name) {
            controller.createTopic(name)
        } else {
            controller.resetInput()
        }
    } else if (event.key === 'Escape') {
        controller.resetInput()
    }
}

export function showEditInput(controller, topicEl, topicId) {
    const topic = controller.topics.find(t => String(t.id) === String(topicId))
    if (!topic) return

    // Store original HTML for restore
    topicEl.dataset.originalHtml = topicEl.innerHTML

    // Replace content with input
    topicEl.innerHTML = topicEditInputHtml(topic.name, topicId)

    const input = topicEl.querySelector('input')
    requestAnimationFrame(() => {
        input.focus()
        input.select()
    })
}

export function handleEditKey(controller, event) {
    if (event.key === 'Enter') {
        event.preventDefault()
        const name = event.target.value.trim()
        const topicId = event.target.dataset.topicId
        if (name) {
            controller.updateTopic(topicId, name)
        } else {
            controller.cancelEdit(event)
        }
    } else if (event.key === 'Escape') {
        event.preventDefault()
        controller.cancelEdit(event)
    }
}

export function cancelEdit(controller, event) {
    // Prevent blur from firing multiple times
    if (controller.editCancelling) return
    controller.editCancelling = true

    const topicEl = event.target.closest('.topic-tag')
    if (topicEl && topicEl.dataset.originalHtml) {
        topicEl.innerHTML = topicEl.dataset.originalHtml
        delete topicEl.dataset.originalHtml
        refreshRenderedUnreadCounts(controller.listTarget, controller.topics, controller.archivedTopics)
    }

    setTimeout(() => { controller.editCancelling = false }, 100)
}
