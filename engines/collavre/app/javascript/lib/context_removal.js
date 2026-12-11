import { alertDialog, confirmDialog } from './utils/dialog'

// Removes a context from the creative shown in the chat context bar, from the
// chip's remove button or the context list popup's. +controller+ is the
// comments--contexts controller; +system+ marks a system context, which has
// its own endpoint below.
export function removeContext(controller, rawContextId, system) {
    const contextId = parseInt(rawContextId)
    if (!contextId) return Promise.resolve()
    if (system) return removeSystemContext(controller, contextId)

    return controller._enqueueContextMutation(() => {
        const ownIds = controller._ownContextIds()
        if (!ownIds.includes(contextId)) return null
        return ownIds.filter(id => id !== contextId)
    })
}

// Removes a system context (e.g. the PDD template) from the creative shown in
// the chat context bar. System contexts are not part of `update_contexts`
// (admin only): a writer removes one through its own endpoint, after
// confirming.
async function removeSystemContext(controller, contextId) {
    const creativeId = controller.creativeId
    const { dataset } = controller.listTarget
    if (!creativeId || !await confirmDialog(dataset.removeSystemContextConfirm, { danger: true })) return

    const removed = await deleteSystemContext(creativeId, contextId)
    if (String(controller.creativeId) !== String(creativeId)) return
    if (!removed) {
        alertDialog(controller.element.dataset.contextUpdateErrorText)
        return
    }
    controller.dispatch('changed', { detail: { creativeId } })
    await controller.loadContexts()
}

async function deleteSystemContext(creativeId, contextId) {
    try {
        const response = await fetch(`/creatives/${creativeId}/system_contexts/${contextId}`, {
            method: 'DELETE',
            headers: { 'Accept': 'application/json', 'X-CSRF-Token': document.querySelector('meta[name="csrf-token"]')?.content || '' }
        })
        return response.ok
    } catch (e) {
        console.error('Error removing system context', e)
        return false
    }
}
