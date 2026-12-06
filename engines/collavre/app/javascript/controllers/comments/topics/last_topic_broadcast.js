// A last_topic_changed broadcast: another session (or this one) moved the
// user's saved topic preference for the creative. Our own save's echo settles
// its claim and is otherwise ignored; anything else that is not older than
// what we have seen becomes the new preference, and is followed unless a deep
// link currently owns the view. Moved verbatim from
// topics_controller#handleTopicMessage (`this` -> `controller`).

export function followBroadcastTopic(controller, id, orphanedSelfEcho) {
    controller.reloadTopicSelection.clear(controller.creativeId)
    controller.selectTopic(id, orphanedSelfEcho ? { pick: false, persist: false } : undefined)
}

export function applyLastTopicPreference(controller, { newTopicId, allMessages, orphanedSelfEcho }) {
    controller.setLastKnownRemoteTopicId(controller.effectiveCreativeId, newTopicId)
    // A deep-link restore may have queued a write even when this broadcast
    // repeats the preference already in serverLastTopicId. The sibling
    // session still established that preference, so the queued one-shot link
    // must not write itself back over it.
    if (controller.hasDeepLinkSelection) controller.cancelPendingSaveLastTopic()
    const explicitSelectionChanged = allMessages !== controller._explicitAllMessagesSelection
    controller._explicitAllMessagesSelection = allMessages
    if (newTopicId !== controller.serverLastTopicId || explicitSelectionChanged) {
        controller.serverLastTopicId = newTopicId
        // Another session moved the preference; nobody clicked in this
        // popup. A deep link outranks the preference in the getter, so
        // following the broadcast would light a chip the getter does not
        // name — and selectTopic() writes through the setter, which
        // releases that link on the way. It is a one-shot pointer with
        // nowhere to be recovered from: ?topic_id= is dropped from the
        // URL, so not even a reload gets the linked conversation back.
        // Record the preference, leave the view where the link put it.
        //
        // Every selection queues a save, restores included, so landing
        // on the link 500ms ago left one holding the linked topic. It
        // describes a selection this popup has just conceded is not the
        // preference; letting it land would write the link back over
        // what the other session set. Following the broadcast re-arms
        // the debounce with the broadcast's own value, so only the path
        // that does not follow has anything to cancel.
        if (!controller.hasDeepLinkSelection) {
            // The save belonged to the controller Turbo replaced, not to a
            // new pick in this one. Reflect its committed preference without
            // creating another pending pick or writing it back to the server.
            followBroadcastTopic(controller, newTopicId, orphanedSelfEcho)
        }
    }
}

export function handleLastTopicChanged(controller, data) {
    // Broadcast is already scoped to the current user via user-specific channel
    const newTopicId = data.last_topic_id ? String(data.last_topic_id) : ""
    const allMessages = data.last_topic_all_messages === true
    const lastTopicRevision = controller.normalizeLastTopicRevision(data.last_topic_revision)
    // A retired ambiguous save remains non-actionable, but it can still have
    // committed after the request failed. Its revision must advance this
    // stream's high-water mark so an older in-flight GET cannot restore the
    // preference from before that save.
    if (!controller.pendingSelfEchoes.includes(data.client_id) && controller.isRetiredSelfEcho(data.client_id)) {
        controller.observeLastTopicRevision(controller.effectiveCreativeId, lastTopicRevision)
        return
    }
    // A linked shell can receive an echo before its load resolves the origin.
    // The claim already knows that effective stream, while effectiveCreativeId
    // still names the shell; advance the baseline on the claimed stream.
    const claimedEffectiveCreativeId = controller.pendingSelfEchoCreativeIds.get(data.client_id) || controller.effectiveCreativeId
    const isCurrentRevision = controller.observeLastTopicRevision(
        claimedEffectiveCreativeId,
        lastTopicRevision
    )
    const consumedSelfEcho = controller.consumeSelfEcho(data.client_id, lastTopicRevision)
    const orphanedSelfEcho = !consumedSelfEcho && controller.isLastTopicSaveFromThisTab(data.client_id)
    const hasNewerPendingPick = controller.reloadTopicSelection.hasPendingPickFor(claimedEffectiveCreativeId)
    if (consumedSelfEcho || (orphanedSelfEcho && hasNewerPendingPick)) {
        if (isCurrentRevision) {
            controller.setLastKnownRemoteTopicId(claimedEffectiveCreativeId, newTopicId)
        }
        controller.retryDeferredLastTopicReconciliation(claimedEffectiveCreativeId)
        return
    }
    if (!isCurrentRevision) return
    applyLastTopicPreference(controller, { newTopicId, allMessages, orphanedSelfEcho })
}
