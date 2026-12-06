import { LAST_TOPIC_SAVE_WINDOW_NAME_PREFIX } from './save_order_state'

const CLIENT_ID_PATTERN = /^([A-Za-z0-9-]+)\.([1-9]\d*)\.[A-Za-z0-9-]+$/

export function lastTopicSaveClientIdParts(clientId) {
    const match = String(clientId || "").match(CLIENT_ID_PATTERN)
    if (!match) return null

    return { sessionId: match[1], sequence: Number(match[2]) }
}

// A Turbo replacement clears controller-local claims while an earlier PATCH
// can still commit. The save-session prefix belongs to this top-level tab,
// so its orphaned echo remains ours and must not be applied as a sibling
// update over the replacement controller's newer pick.
export function isLastTopicSaveFromThisTab(clientId) {
    const match = String(clientId || "").match(CLIENT_ID_PATTERN)
    const currentName = window.name || ""
    if (!currentName.startsWith(LAST_TOPIC_SAVE_WINDOW_NAME_PREFIX)) return false

    const sessionId = currentName.slice(LAST_TOPIC_SAVE_WINDOW_NAME_PREFIX.length)
    return Boolean(match) && /^[A-Za-z0-9-]+$/.test(sessionId) && match[1] === sessionId
}

// Read-only questions a topics load asks of the outstanding self-echo claims:
// which preference the claims say is newer than a snapshot, and whether a
// snapshot can be reconciled at all yet. Moved verbatim from the controller
// (`this` -> `topics`).
export default class SelfEchoOrdering {
    constructor(topics) {
        this.topics = topics
    }

    latestTopicIdFor(creativeId, snapshotTopicId, acknowledgedSaveVersion, snapshotTopicRevision) {
        const topics = this.topics
        const streamCreativeId = String(creativeId)
        let topicId = snapshotTopicId
        let found = false
        const orderingClaimIds = [ ...topics.pendingSelfEchoes, ...topics.settledSelfEchoes ]
        const remainingClaimIds = new Set(orderingClaimIds)

        // Saves are serialized, so each claim records the topic written by the
        // previous claim. A stale response can predate more than one completed
        // save; follow that chain instead of restoring only its first successor.
        // A claim acknowledged before this load began describes an older snapshot
        // and cannot advance it.
        for (;;) {
            const clientId = orderingClaimIds.find(id => {
                if (!remainingClaimIds.has(id)) return false
                const acknowledgedAfterLoadStarted =
                    topics.acknowledgedPendingSelfEchoes.has(id) &&
                    topics.pendingSelfEchoAcknowledgementVersions.get(id) > acknowledgedSaveVersion
                const revisionComparison = topics.saveOrderState.compareRevisions(
                    topics.pendingSelfEchoRemoteRevisions.get(id),
                    snapshotTopicRevision
                )
                return topics.pendingSelfEchoCreativeIds.get(id) === streamCreativeId &&
                    (!topics.acknowledgedPendingSelfEchoes.has(id) || acknowledgedAfterLoadStarted) &&
                    (revisionComparison === null
                        ? topics.pendingSelfEchoPreviousTopicIds.get(id) === topicId
                        : revisionComparison > 0)
            })
            if (!clientId) return found ? topicId : undefined

            found = true
            remainingClaimIds.delete(clientId)
            topicId = topics.pendingSelfEchoTopicIds.get(clientId)
        }
    }

    // A pick made before this replacement load normally outranks its answer: the
    // answer may simply predate the save. A claim that was in flight across a
    // close is the exception. When the snapshot has advanced from that save's
    // known baseline, the closed stream missed a newer cross-session write, so
    // replaying the local pick would immediately write the old topic back.
    pendingPickWasSupersededWhileClosed(creativeId, snapshotTopicId, snapshotTopicRevision) {
        const topics = this.topics
        if (!topics._pendingPick) return false

        const streamCreativeId = String(creativeId)
        return [ ...topics.pendingSelfEchoes, ...topics.settledSelfEchoes ].some(clientId => {
            if (!topics.possiblyMissedPendingSelfEchoes.has(clientId) ||
                topics.pendingSelfEchoCreativeIds.get(clientId) !== streamCreativeId ||
                topics.pendingSelfEchoTopicIds.get(clientId) !== topics._pendingPick.topicId) return false

            const revisionComparison = topics.saveOrderState.compareRevisions(
                snapshotTopicRevision,
                topics.pendingSelfEchoRemoteRevisions.get(clientId)
            )
            return revisionComparison === null
                ? topics.pendingSelfEchoPreviousTopicIds.get(clientId) !== snapshotTopicId
                : revisionComparison > 0
        })
    }

    // A revisioned snapshot can only be compared safely once every local save
    // involved in that comparison has supplied its revision. Until then an ABA
    // snapshot can look like the predecessor of an in-flight save by topic id.
    hasUnacknowledgedRevisionedSaveFor(creativeId, snapshotTopicRevision) {
        if (!snapshotTopicRevision) return false

        const topics = this.topics
        const streamCreativeId = String(creativeId)
        return topics.pendingSelfEchoes.some(clientId =>
            topics.pendingSelfEchoCreativeIds.get(clientId) === streamCreativeId &&
            !topics.acknowledgedPendingSelfEchoes.has(clientId) &&
            !topics.pendingSelfEchoRemoteRevisions.has(clientId)
        )
    }
}
