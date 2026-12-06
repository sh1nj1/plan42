import { jest } from '@jest/globals'
import LastTopicSelfEchoState from '../self_echo_state'
import LastTopicSaveOrderState from '../save_order_state'

// A stand-in for the topics controller exposing the same state aliases the
// claim and broadcast modules read, backed by the real state objects.
export function fakeTopics(overrides = {}) {
    const selfEchoState = new LastTopicSelfEchoState()
    const saveOrderState = new LastTopicSaveOrderState()
    const topics = {
        selfEchoState,
        saveOrderState,
        effectiveCreativeId: '42',
        creativeId: '42',
        serverLastTopicId: '',
        _explicitAllMessagesSelection: false,
        _pendingPick: null,
        _pickTopicId: undefined,
        hasDeepLinkSelection: false,
        reloadTopicSelection: {
            clear: jest.fn(),
            hasPendingPickFor: jest.fn(() => false),
            reconcile: jest.fn(() => false),
        },
        retryDeferredLastTopicReconciliation: jest.fn(),
        cancelPendingSaveLastTopic: jest.fn(),
        selectTopic: jest.fn(),
        get pendingSelfEchoes() { return selfEchoState.pendingIds },
        get pendingSelfEchoCreativeIds() { return selfEchoState.creativeIds },
        get pendingSelfEchoTopicIds() { return selfEchoState.topicIds },
        get pendingSelfEchoPreviousTopicIds() { return selfEchoState.previousTopicIds },
        get pendingSelfEchoAcknowledgementVersions() { return selfEchoState.acknowledgementVersions },
        get pendingSelfEchoRemoteRevisions() { return selfEchoState.remoteRevisions },
        get acknowledgedPendingSelfEchoes() { return selfEchoState.acknowledgedIds },
        get settledSelfEchoes() { return selfEchoState.settledIds },
        get possiblyMissedPendingSelfEchoes() { return selfEchoState.possiblyMissedIds },
        get possiblyMissedPendingSelfEchoesDuringDisconnect() { return selfEchoState.possiblyMissedDuringDisconnectIds },
        get ambiguousPendingSelfEchoRetirements() { return selfEchoState.ambiguousRetirementTimers },
        get retiredSelfEchoSequenceHighWaters() { return selfEchoState.retiredSequenceHighWaters },
        get lastKnownRemoteTopicIds() { return saveOrderState.lastKnownRemoteTopicIds },
        get highestLastTopicRevisions() { return saveOrderState.highestRevisions },
        get activeLoadAcknowledgementVersions() { return saveOrderState.activeLoadAcknowledgementVersions },
        get subscriptionGenerations() { return saveOrderState.subscriptionGenerations },
        get deferredLastTopicReconciliations() { return saveOrderState.deferredReconciliations },
        get saveAcknowledgementVersion() { return saveOrderState.acknowledgementVersion },
        set saveAcknowledgementVersion(value) { saveOrderState.acknowledgementVersion = value },
        normalizeLastTopicRevision: value => saveOrderState.normalizeRevision(value),
        observeLastTopicRevision: (creativeId, revision) => saveOrderState.observeRevision(creativeId, revision),
        lastKnownRemoteTopicIdFor: creativeId => saveOrderState.lastKnownTopicIdFor(creativeId),
        setLastKnownRemoteTopicId: (creativeId, value) => saveOrderState.setLastKnownTopicId(creativeId, value),
        isPersistedAllMessagesSelection: (topicId, allMessages) => !topicId && allMessages === true,
        ...overrides,
    }
    return topics
}

export function claim(topics, clientId, { creativeId = '42', topicId = '', previousTopicId = '', possiblyMissed = false } = {}) {
    topics.selfEchoState.claim(clientId, { creativeId, topicId, previousTopicId, possiblyMissed })
}
