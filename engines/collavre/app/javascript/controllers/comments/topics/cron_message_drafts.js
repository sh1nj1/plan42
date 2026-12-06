// Cron badges render inside topic chips, and renderTopics() replaces the whole
// strip on every topic broadcast. Carry an unsaved message edit — and the
// disabled state of a save or delete still in flight — across that swap.

export function captureCronMessageDrafts(listEl) {
    const drafts = new Map()
    listEl.querySelectorAll('[data-cron-key]').forEach(task => {
        const input = task.querySelector('[data-cron-badge-target="messageInput"]')
        const saveOperationId = task.dataset.cronSaveOperation
        const deleteOperationId = task.dataset.cronDeleteOperation
        const dirty = input && input.value !== input.dataset.cronSavedMessage
        if (!input || (!dirty && !saveOperationId && !deleteOperationId)) return

        drafts.set(task.dataset.cronKey, {
            message: input.value,
            dirty,
            saveOperationId,
            deleteOperationId,
        })
    })
    return drafts
}

export function restoreCronMessageDrafts(listEl, drafts) {
    listEl.querySelectorAll('[data-cron-key]').forEach(task => {
        if (!drafts.has(task.dataset.cronKey)) return

        const input = task.querySelector('[data-cron-badge-target="messageInput"]')
        if (!input) return

        const draft = drafts.get(task.dataset.cronKey)
        if (draft.dirty || draft.saveOperationId) input.value = draft.message
        if (draft.saveOperationId) {
            task.dataset.cronSaveOperation = draft.saveOperationId
            input.disabled = true
            task.querySelector('[data-action~="click->cron-badge#saveMessage"]').disabled = true
        }
        if (draft.deleteOperationId) {
            task.dataset.cronDeleteOperation = draft.deleteOperationId
            task.querySelector('[data-action~="click->cron-badge#destroy"]').disabled = true
        }
    })
}
