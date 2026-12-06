import { createDragDropRegistry } from '../../../lib/dnd/registry'
import { getDragKind, readDragData, writeDragData } from '../../../lib/dnd/envelope'
import { previewDrop, horizontalHit } from '../../../lib/dnd/preview'

// Drag & drop on the topic strip: comments and agents dropped onto a chip (or
// onto the creation container, which makes a new topic), and chips dragged
// among themselves to reorder the strip.

const DROP_ZONE_SELECTOR = '.topic-drop-target:not([data-dnd-read-only="true"]), [data-comments--topics-target="creationContainer"]'

export async function handleTopicDrop(controller, kind, { el, ids, payload }) {
    const agent = { ...payload, id: ids[0] }
    if (el === controller.creationContainerTarget) {
        if (kind === 'comments') await controller.createTopicAndMoveComments(ids)
        else await controller.createTopicWithAgent(agent)
    } else {
        const targetTopicId = el.dataset.id || controller.mainTopicId
        if (kind === 'agent') {
            if (targetTopicId) await controller.setTopicPrimaryAgent(targetTopicId, agent)
        } else controller.dispatch('move-to-topic', { detail: { commentIds: ids, targetTopicId } })
    }
}

export function registerTopicDragDrop(controller) {
    const dnd = createDragDropRegistry({ root: controller.element, getKind: getDragKind, readData: readDragData })
    dnd.registerDragSource({ selector: '.topic-tag[draggable="true"]',
        onDragStart: args => handleTopicDragStart(controller, args),
        onDragEnd: ({ el }) => { controller.draggingTopicId = null; el.classList.remove('topic-dragging') } })
    for (const kind of ['comments', 'agent']) {
        dnd.registerDropZone({ selector: DROP_ZONE_SELECTOR, accepts: [kind], dropEffect: kind === 'agent' ? 'copy' : 'move',
            preview: previewDrop,
            onDrop: args => handleTopicDrop(controller, kind, args) })
    }
    dnd.registerDropZone({ selector: '.topic-tag[data-topic-reorderable="true"]', accepts: ['topic'],
        hitTest: ({ el, event }) => controller.draggingTopicId && el.dataset.id !== controller.draggingTopicId
            ? horizontalHit({ el, event }) : null,
        preview: previewDrop, onDrop: args => controller.handleTopicReorderDrop(args) })
    return dnd
}

export function handleTopicDragStart(controller, { event, el: topicEl }) {
    const topicId = topicEl.dataset.id
    if (!topicId) return false

    const sourceCreativeId = controller._renderedCreativeId
    const canReorder = topicEl.dataset.topicReorderable === 'true' && sourceCreativeId === controller.creativeId
    controller.draggingTopicId = canReorder ? topicId : null
    const topicName = topicEl.querySelector('.topic-drag-label')?.textContent
    writeDragData(event.dataTransfer, { kind: 'topic', ids: [topicId], payload: { sourceCreativeId, topicName } })
    event.dataTransfer.effectAllowed = canReorder ? 'copyMove' : 'copy'

    requestAnimationFrame(() => {
        if (controller.draggingTopicId === topicId) topicEl.classList.add('topic-dragging')
    })
}

// Returns a reordered copy of topics, or null when either id is not listed.
export function reorderTopics(topics, draggedTopicId, targetTopicId, insertBefore) {
    const reordered = [...topics]
    const draggedIndex = reordered.findIndex(t => String(t.id) === String(draggedTopicId))
    const targetIndex = reordered.findIndex(t => String(t.id) === String(targetTopicId))

    if (draggedIndex === -1 || targetIndex === -1) return null

    // Remove dragged topic
    const [draggedTopic] = reordered.splice(draggedIndex, 1)

    // Calculate new position
    let newIndex = targetIndex
    if (draggedIndex < targetIndex) {
        newIndex = insertBefore ? targetIndex - 1 : targetIndex
    } else {
        newIndex = insertBefore ? targetIndex : targetIndex + 1
    }

    // Insert at new position
    reordered.splice(newIndex, 0, draggedTopic)
    return reordered
}

export async function handleTopicReorderDrop(controller, { el, ids, hit }) {
    const draggedTopicId = ids[0]
    const targetTopicId = el.dataset.id
    if (!draggedTopicId || !targetTopicId || String(draggedTopicId) === targetTopicId) return

    const topics = reorderTopics(controller.topics, draggedTopicId, targetTopicId, hit === 'left')
    if (!topics) return

    // Update local state and UI immediately
    controller.topics = topics
    controller.renderTopics(topics, controller.canManageTopics, controller.canCreateTopic, controller.canSetPrimaryAgent)
    controller.restoreSelection()

    // Send to server
    await controller.saveTopicOrder(topics.map(t => t.id))
}
