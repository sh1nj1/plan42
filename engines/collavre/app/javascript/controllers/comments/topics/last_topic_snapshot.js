// Reconcile the saved-topic preference carried by a topics response with
// what this tab already knows: picks made while the fetch was in flight, its
// own saves whose echoes have not arrived, and newer revisions already seen on
// the stream. Decides serverLastTopicId and whether an empty selection is an
// intentional All Messages choice. Moved verbatim from
// topics_controller#loadTopics (`this` -> `controller`).
export function reconcileLastTopicSnapshot(controller, {
    creativeId,
    effectiveCreativeId,
    selectionEpoch,
    acknowledgedSaveVersion,
    snapshotTopicId,
    snapshotAllMessages,
    snapshotTopicRevision,
}) {
    const staleLastTopicSnapshot = !controller.observeLastTopicRevision(
        effectiveCreativeId,
        snapshotTopicRevision
    )
    const deferLastTopicReconciliation = controller.hasUnacknowledgedRevisionedSaveFor(
        effectiveCreativeId,
        snapshotTopicRevision
    )
    if (deferLastTopicReconciliation) {
        controller.deferredLastTopicReconciliations.add(effectiveCreativeId)
    }
    // Claims are keyed by their effective creative stream. Keep claims
    // for a stream we have temporarily left: a save can still be in
    // flight while the popup visits another creative, and returning before
    // its echo arrives must still recognise that echo as our own.
    // A topic picked while this fetch was in flight is newer intent
    // than the answer coming back: last_topic_id still names the
    // topic the user left, because the save for the pick is
    // debounced and has not landed. Overwriting it here — and then
    // restoring from it below — throws the click away, snapping the
    // strip and the message list back to the previous topic.
    // _loadTopicsVersion does not cover this: it only discards a
    // response outrun by another loadTopics(), not by a selection.
    //
    // Only a pick about this creative, though. Switching creatives
    // leaves the previous creative's chips on screen until this
    // fetch lands, and a click on one of those is intent about the
    // creative being left. Its id would survive as the preference,
    // fail the lookup in restoreSelection(), drop the user on Main
    // and then persist Main as the new creative's saved topic.
    const skipLastTopicReconciliation = staleLastTopicSnapshot || deferLastTopicReconciliation
    const pickWon = !skipLastTopicReconciliation && controller.reloadTopicSelection.reconcile(
        creativeId, effectiveCreativeId, selectionEpoch, { topicId: snapshotTopicId, revision: snapshotTopicRevision }
    )
    let keepEmptySelection = false
    if (skipLastTopicReconciliation) {
        // The GET has a server ordering token, but this save has neither
        // its response revision nor its echo yet. Its predecessor topic is
        // not an ordering token (an ABA write can repeat it), so preserve
        // the current selection until the request settles and retry below.
        // A snapshot older than an already observed revision is likewise
        // display data only; it must not restore an older preference.
    } else if (pickWon) {
        keepEmptySelection = applyWinningPick(controller, effectiveCreativeId, snapshotTopicId)
    } else {
        keepEmptySelection = applySnapshotPreference(controller, {
            effectiveCreativeId, snapshotTopicId, snapshotAllMessages, acknowledgedSaveVersion, snapshotTopicRevision,
        })
    }
    if (!skipLastTopicReconciliation) {
        controller._explicitAllMessagesSelection = keepEmptySelection
    }
    return { skipLastTopicReconciliation, keepEmptySelection }
}

// Applies a pick made while the fetch was in flight; returns keepEmptySelection.
function applyWinningPick(controller, effectiveCreativeId, snapshotTopicId) {
    // An interim restore can run while this fetch has the strip
    // empty and replace serverLastTopicId with Main. The epoch
    // belongs to the actual pick, so restore that picked value
    // rather than treating the derived fallback as its value.
    controller.serverLastTopicId = controller._pickTopicId
    const keepEmptySelection = !controller._pickTopicId
    // The picked value has not necessarily reached the server yet.
    // Keep the snapshot as the first known remote baseline so a
    // claim created after this load records what its pending save
    // actually supersedes. Never replace a newer Action Cable or
    // acknowledged-save baseline with this older response.
    if (controller.lastKnownRemoteTopicIdFor(effectiveCreativeId) === undefined) {
        controller.setLastKnownRemoteTopicId(effectiveCreativeId, snapshotTopicId)
    }
    return keepEmptySelection
}

// Applies the response's preference, or the newest of our own saves the
// response predates; returns keepEmptySelection.
function applySnapshotPreference(controller, {
    effectiveCreativeId, snapshotTopicId, snapshotAllMessages, acknowledgedSaveVersion, snapshotTopicRevision,
}) {
    const pendingTopicId = controller.latestPendingSelfEchoTopicIdFor(
        effectiveCreativeId,
        snapshotTopicId,
        acknowledgedSaveVersion,
        snapshotTopicRevision
    )
    if (pendingTopicId === undefined) {
        controller.serverLastTopicId = snapshotTopicId
        // An empty id is also written when a selected topic is
        // deleted or moved. Only the explicit server flag can
        // distinguish that tombstone from All Messages.
        const keepEmptySelection = controller.isPersistedAllMessagesSelection(
            snapshotTopicId,
            snapshotAllMessages
        )
        // A retained claim proves this response was an older view of
        // the preference. Do not let that stale snapshot roll back
        // the baseline used by the next save's closed-reopen check.
        controller.setLastKnownRemoteTopicId(effectiveCreativeId, snapshotTopicId)
        return keepEmptySelection
    }
    controller.serverLastTopicId = pendingTopicId
    return !pendingTopicId
}
