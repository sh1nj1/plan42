import { lastTopicSaveClientIdParts } from './self_echo_ordering'

export const AMBIGUOUS_SAVE_CLAIM_TIMEOUT = 5_000

// Lifecycle of the claims a topics controller holds on its own last-topic
// saves. Each save takes a claim (LastTopicSave) and expects to see its echo
// come back on the TopicsChannel; until then the echo of our own save is not
// news and must not revert a newer pick. This class settles, retires, remaps
// and drops those claims. The state itself lives in LastTopicSelfEchoState and
// LastTopicSaveOrderState, reached through the controller's aliases.
//
// Bodies are moved verbatim from the controller (`this` -> `topics`), so the
// comments below still describe them in the controller's terms.
export default class SelfEchoClaims {
    constructor(topics) {
        this.topics = topics
    }

    // The echo names the save it came from, so this is identity, not a guess.
    // Matching on the topic id instead would let a sibling session that picked
    // the same topic settle one of our claims, leaving our own echo to arrive
    // later looking like news and revert whatever the user picked meanwhile.
    consume(clientId, lastTopicRevision) {
        if (!clientId) return false

        const topics = this.topics
        const index = topics.pendingSelfEchoes.indexOf(clientId)
        if (index === -1) return false

        // An echo proves the save committed even when it wins the race with its
        // HTTP response. Keep its ordering data only while an older GET can still
        // arrive; otherwise that GET could restore the pre-save preference after
        // the response has cleared _pendingPick.
        topics.saveAcknowledgementVersion += 1
        topics.pendingSelfEchoAcknowledgementVersions.set(
            clientId,
            topics.saveAcknowledgementVersion
        )
        const normalizedRevision = topics.normalizeLastTopicRevision(lastTopicRevision)
        if (normalizedRevision) {
            topics.pendingSelfEchoRemoteRevisions.set(clientId, normalizedRevision)
        }
        topics.acknowledgedPendingSelfEchoes.add(clientId)
        topics.pendingSelfEchoes.splice(index, 1)
        // Keep the closed-gap marker with the tombstone. A reopened GET can be
        // newer than this committed save even when its response races ahead of
        // the PATCH response; releasing this marker here would make that newer
        // sibling-session snapshot look stale and replay our old pick over it.
        topics.settledSelfEchoes.add(clientId)
        this.discardSettledNoLongerNeeded()
        return true
    }

    release(clientId) {
        const pendingSelfEchoes = this.topics.pendingSelfEchoes
        const index = pendingSelfEchoes.indexOf(clientId)
        if (index === -1) return false

        pendingSelfEchoes.splice(index, 1)
        this.discardMetadata(clientId)
        return true
    }

    // A retired ambiguous request can still have committed after its connection
    // failed. Its sequence is monotonic within a tab session, so one high-water
    // mark per session keeps all older late echoes non-actionable without retaining
    // one tombstone per failed save.
    retire(clientId) {
        const released = this.release(clientId)
        if (released) this.observeRetired(clientId)
        return released
    }

    observeRetired(clientId) {
        const parts = lastTopicSaveClientIdParts(clientId)
        if (!parts) return

        const highWaters = this.topics.retiredSelfEchoSequenceHighWaters
        const previous = highWaters.get(parts.sessionId) || 0
        if (parts.sequence > previous) {
            highWaters.set(parts.sessionId, parts.sequence)
        }
    }

    isRetired(clientId) {
        const parts = lastTopicSaveClientIdParts(clientId)
        if (!parts) return false

        return parts.sequence <= (this.topics.retiredSelfEchoSequenceHighWaters.get(parts.sessionId) || 0)
    }

    discardMetadata(clientId) {
        const topics = this.topics
        this.cancelAmbiguousRetirement(clientId)
        topics.pendingSelfEchoCreativeIds.delete(clientId)
        topics.pendingSelfEchoTopicIds.delete(clientId)
        topics.pendingSelfEchoPreviousTopicIds.delete(clientId)
        topics.pendingSelfEchoAcknowledgementVersions.delete(clientId)
        topics.pendingSelfEchoRemoteRevisions.delete(clientId)
        topics.possiblyMissedPendingSelfEchoes.delete(clientId)
        topics.possiblyMissedPendingSelfEchoesDuringDisconnect.delete(clientId)
        topics.acknowledgedPendingSelfEchoes.delete(clientId)
        topics.settledSelfEchoes.delete(clientId)
    }

    // A rejected fetch has an ambiguous server outcome, so retain its claim long
    // enough for a delayed self-echo. It cannot remain forever, though: a request
    // that never reached Rails has no echo or revision to resolve it, and would
    // otherwise defer every later revisioned snapshot on this stream.
    scheduleAmbiguousRetirement(clientId) {
        const topics = this.topics
        if (!topics.pendingSelfEchoes.includes(clientId)) return

        this.cancelAmbiguousRetirement(clientId)
        const timeout = setTimeout(() => {
            topics.ambiguousPendingSelfEchoRetirements.delete(clientId)
            const creativeId = topics.pendingSelfEchoCreativeIds.get(clientId)
            if (creativeId === undefined ||
                topics.acknowledgedPendingSelfEchoes.has(clientId) ||
                topics.pendingSelfEchoRemoteRevisions.has(clientId)) return

            topics.retirePendingSelfEcho(clientId)
            topics.retryDeferredLastTopicReconciliation(creativeId)
        }, AMBIGUOUS_SAVE_CLAIM_TIMEOUT)
        topics.ambiguousPendingSelfEchoRetirements.set(clientId, timeout)
    }

    cancelAmbiguousRetirement(clientId) {
        const retirements = this.topics.ambiguousPendingSelfEchoRetirements
        const timeout = retirements.get(clientId)
        if (timeout !== undefined) clearTimeout(timeout)
        retirements.delete(clientId)
    }

    // An early echo can be the only proof that an in-flight GET predates a
    // committed save. Once every GET that started before it has finished, the
    // tombstone has no ordering work left and must not accumulate in a long-lived
    // popup controller. Compare the save version captured by each active load,
    // not its unrelated request sequence number.
    discardSettledNoLongerNeeded() {
        const topics = this.topics
        for (const clientId of [...topics.settledSelfEchoes]) {
            const acknowledgementVersion = topics.pendingSelfEchoAcknowledgementVersions.get(clientId)
            const hasOlderLoad = [...topics.activeLoadAcknowledgementVersions.values()].some(
                loadAcknowledgementVersion => loadAcknowledgementVersion < acknowledgementVersion
            )
            if (!hasOlderLoad) this.discardMetadata(clientId)
        }
    }

    // A broadcast sent after Action Cable disconnects is not replayed after the
    // connection returns. Keep unresolved saves until their HTTP outcome tells us
    // whether one could have been sent in that gap; acknowledged saves can be
    // retired immediately because their broadcast has already been sent.
    handleSubscriptionDisconnected() {
        const topics = this.topics
        const deferredCreativeIds = new Set()
        for (const clientId of [...topics.pendingSelfEchoes]) {
            const creativeId = topics.pendingSelfEchoCreativeIds.get(clientId)
            if (creativeId === undefined) continue

            if (!topics.acknowledgedPendingSelfEchoes.has(clientId)) {
                topics.possiblyMissedPendingSelfEchoesDuringDisconnect.add(clientId)
                continue
            }

            topics.setLastKnownRemoteTopicId(creativeId, topics.pendingSelfEchoTopicIds.get(clientId))
            topics.retirePendingSelfEcho(clientId)
            deferredCreativeIds.add(creativeId)
        }
        for (const creativeId of deferredCreativeIds) {
            topics.retryDeferredLastTopicReconciliation(creativeId)
        }
    }

    // These claims were already in flight when the popup unsubscribed. If their
    // response arrives while the popup remains closed, the broadcast necessarily
    // went into that gap. A replacement subscription can receive an echo when it
    // reopens before the response arrives, though.
    markPossiblyMissed() {
        const topics = this.topics
        for (const clientId of topics.pendingSelfEchoes) {
            if (!topics.acknowledgedPendingSelfEchoes.has(clientId)) {
                topics.possiblyMissedPendingSelfEchoes.add(clientId)
            }
        }
    }

    // A successful response means the broadcast was already sent. Once this
    // popup unsubscribes, that echo cannot be replayed to settle its claim, so
    // retaining the acknowledgement metadata would leak it indefinitely.
    releaseAcknowledged() {
        const topics = this.topics
        for (const clientId of [...topics.pendingSelfEchoes]) {
            if (topics.acknowledgedPendingSelfEchoes.has(clientId)) {
                this.release(clientId)
            }
        }
    }

    // A new requested creative initially has no client-side effective stream
    // entry. Its subscription may still resolve server-side to the stream of a
    // pending save, so do not release that claim until this GET supplies the
    // effective id. Once it does, an acknowledged claim on another stream can
    // no longer receive an echo on this subscription and must not be retained.
    releaseAcknowledgedOutside(effectiveCreativeId) {
        const topics = this.topics
        const streamCreativeId = String(effectiveCreativeId)
        for (const clientId of [...topics.pendingSelfEchoes]) {
            if (topics.pendingSelfEchoCreativeIds.get(clientId) !== streamCreativeId &&
                topics.acknowledgedPendingSelfEchoes.has(clientId)) {
                this.release(clientId)
            }
        }
    }

    // A successful response proves the request committed. A close before the
    // response means the matching broadcast was missed and can be retired; an
    // open popup keeps its id long enough to consume an echo still in flight,
    // without allowing it to override a later reopen snapshot.
    acknowledge(clientId) {
        const topics = this.topics
        if (topics.pendingSelfEchoes.includes(clientId)) {
            topics.possiblyMissedPendingSelfEchoes.delete(clientId)
            topics.acknowledgedPendingSelfEchoes.add(clientId)
        }
    }

    dropAll() {
        const topics = this.topics
        const streamCreativeIds = new Set([
            ...topics.pendingSelfEchoCreativeIds.values(),
            ...topics.subscriptionGenerations.keys(),
        ])
        topics.pendingSelfEchoes.length = 0
        topics.pendingSelfEchoCreativeIds.clear()
        topics.pendingSelfEchoTopicIds.clear()
        topics.pendingSelfEchoPreviousTopicIds.clear()
        topics.pendingSelfEchoAcknowledgementVersions.clear()
        topics.pendingSelfEchoRemoteRevisions.clear()
        topics.possiblyMissedPendingSelfEchoes.clear()
        topics.possiblyMissedPendingSelfEchoesDuringDisconnect.clear()
        topics.acknowledgedPendingSelfEchoes.clear()
        topics.settledSelfEchoes.clear()
        topics.retiredSelfEchoSequenceHighWaters.clear()
        // Emptying the array cannot reach a claim that has not been taken yet.
        // A save waiting its turn on the chain takes one when it runs, and by
        // then every stream has gone; its stream generation tells it so.
        for (const creativeId of streamCreativeIds) {
            topics.saveOrderState.bumpSubscriptionGeneration(creativeId)
        }
    }

    // A refused subscription is not retried, so nothing outstanding or queued
    // on that stream can ever settle.
    dropForCreative(creativeId) {
        const topics = this.topics
        const streamCreativeId = String(creativeId)
        const clientIds = new Set([
            ...topics.pendingSelfEchoes,
            ...topics.settledSelfEchoes,
        ].filter(clientId => topics.pendingSelfEchoCreativeIds.get(clientId) === streamCreativeId))

        topics.selfEchoState.pendingIds = topics.pendingSelfEchoes.filter(clientId => !clientIds.has(clientId))
        for (const clientId of clientIds) this.discardMetadata(clientId)
        topics.saveOrderState.bumpSubscriptionGeneration(streamCreativeId)
    }

    // A save can begin before a linked shell's topics response reveals that it
    // shares its origin's preference stream. Re-key that claim before pruning
    // so its identified echo remains recognisable on the resolved stream.
    remapForCreative(requestedCreativeId, effectiveCreativeId) {
        const topics = this.topics
        const requestedId = String(requestedCreativeId)
        const resolvedId = String(effectiveCreativeId)
        if (requestedId === resolvedId) return
        const requestedBaseline = topics.lastKnownRemoteTopicIds.get(requestedId)
        if (requestedBaseline !== undefined) {
            if (!topics.lastKnownRemoteTopicIds.has(resolvedId)) {
                topics.lastKnownRemoteTopicIds.set(resolvedId, requestedBaseline)
            }
            topics.lastKnownRemoteTopicIds.delete(requestedId)
        }
        const requestedRevision = topics.highestLastTopicRevisions.get(requestedId)
        if (requestedRevision) {
            topics.observeLastTopicRevision(resolvedId, requestedRevision)
            topics.highestLastTopicRevisions.delete(requestedId)
        }

        for (const clientId of [ ...topics.pendingSelfEchoes, ...topics.settledSelfEchoes ]) {
            if (topics.pendingSelfEchoCreativeIds.get(clientId) === requestedId) {
                topics.pendingSelfEchoCreativeIds.set(clientId, resolvedId)
            }
        }
    }
}
