/** @jest-environment jsdom */
import { jest } from '@jest/globals'
import SelfEchoClaims, { AMBIGUOUS_SAVE_CLAIM_TIMEOUT } from '../self_echo_claims'
import { fakeTopics, claim } from './topics_fixture'

function setup(overrides) {
    const topics = fakeTopics(overrides)
    const claims = new SelfEchoClaims(topics)
    topics.retirePendingSelfEcho = jest.fn(clientId => claims.retire(clientId))
    return { topics, claims }
}

afterEach(() => jest.useRealTimers())

describe('consume', () => {
    test('rejects blank or unknown ids', () => {
        const { claims } = setup()
        expect(claims.consume(null)).toBe(false)
        expect(claims.consume('s.1.x')).toBe(false)
    })

    test('settles the claim, recording its acknowledgement order and revision', () => {
        const { topics, claims } = setup()
        claim(topics, 's.1.a')
        topics.activeLoadAcknowledgementVersions.set(1, 0)

        expect(claims.consume('s.1.a', [1, 2])).toBe(true)
        expect(topics.pendingSelfEchoes).toEqual([])
        expect(topics.saveAcknowledgementVersion).toBe(1)
        expect(topics.pendingSelfEchoAcknowledgementVersions.get('s.1.a')).toBe(1)
        expect(topics.pendingSelfEchoRemoteRevisions.get('s.1.a')).toEqual([1, 2])
        expect(topics.acknowledgedPendingSelfEchoes.has('s.1.a')).toBe(true)
        // An older load is still in flight, so the tombstone stays.
        expect(topics.settledSelfEchoes.has('s.1.a')).toBe(true)
    })

    test('drops the tombstone at once when no older load is in flight', () => {
        const { topics, claims } = setup()
        claim(topics, 's.1.a')
        expect(claims.consume('s.1.a', null)).toBe(true)
        expect(topics.pendingSelfEchoRemoteRevisions.has('s.1.a')).toBe(false)
        expect(topics.settledSelfEchoes.size).toBe(0)
        expect(topics.pendingSelfEchoCreativeIds.size).toBe(0)
    })
})

describe('release / retire', () => {
    test('release removes a pending claim and all its metadata', () => {
        const { topics, claims } = setup()
        claim(topics, 's.1.a', { possiblyMissed: true })
        expect(claims.release('s.1.a')).toBe(true)
        expect(topics.pendingSelfEchoes).toEqual([])
        expect(topics.possiblyMissedPendingSelfEchoes.size).toBe(0)
        expect(claims.release('s.1.a')).toBe(false)
    })

    test('retire records the per-session high-water mark', () => {
        const { topics, claims } = setup()
        claim(topics, 's.3.a')
        claim(topics, 's.2.b')
        claim(topics, 'bad-id')
        expect(claims.retire('s.3.a')).toBe(true)
        expect(claims.retire('s.2.b')).toBe(true)
        expect(claims.retire('bad-id')).toBe(true)
        expect(claims.retire('s.9.z')).toBe(false)
        expect(topics.retiredSelfEchoSequenceHighWaters.get('s')).toBe(3)

        expect(claims.isRetired('s.3.q')).toBe(true)
        expect(claims.isRetired('s.4.q')).toBe(false)
        expect(claims.isRetired('other.1.q')).toBe(false)
        expect(claims.isRetired('nonsense')).toBe(false)
    })
})

describe('ambiguous retirement', () => {
    test('ignores ids that are not pending', () => {
        jest.useFakeTimers()
        const { topics, claims } = setup()
        claims.scheduleAmbiguousRetirement('s.1.a')
        expect(topics.ambiguousPendingSelfEchoRetirements.size).toBe(0)
    })

    test('retires an unresolved claim after the timeout and retries reconciliation', () => {
        jest.useFakeTimers()
        const { topics, claims } = setup()
        claim(topics, 's.1.a')
        claims.scheduleAmbiguousRetirement('s.1.a')
        claims.scheduleAmbiguousRetirement('s.1.a')
        expect(topics.ambiguousPendingSelfEchoRetirements.size).toBe(1)

        jest.advanceTimersByTime(AMBIGUOUS_SAVE_CLAIM_TIMEOUT)
        expect(topics.retirePendingSelfEcho).toHaveBeenCalledWith('s.1.a')
        expect(topics.retryDeferredLastTopicReconciliation).toHaveBeenCalledWith('42')
        expect(topics.ambiguousPendingSelfEchoRetirements.size).toBe(0)
    })

    test('keeps a claim resolved before the timeout', () => {
        jest.useFakeTimers()
        const { topics, claims } = setup()
        claim(topics, 's.1.a')
        claim(topics, 's.2.b')
        claim(topics, 's.3.c')
        claims.scheduleAmbiguousRetirement('s.1.a')
        claims.scheduleAmbiguousRetirement('s.2.b')
        claims.scheduleAmbiguousRetirement('s.3.c')
        topics.acknowledgedPendingSelfEchoes.add('s.1.a')
        topics.pendingSelfEchoRemoteRevisions.set('s.2.b', [1, 1])
        topics.pendingSelfEchoCreativeIds.delete('s.3.c')

        jest.advanceTimersByTime(AMBIGUOUS_SAVE_CLAIM_TIMEOUT)
        expect(topics.retirePendingSelfEcho).not.toHaveBeenCalled()
    })

    test('releasing a claim cancels its retirement', () => {
        jest.useFakeTimers()
        const { topics, claims } = setup()
        claim(topics, 's.1.a')
        claims.scheduleAmbiguousRetirement('s.1.a')
        claims.release('s.1.a')
        jest.advanceTimersByTime(AMBIGUOUS_SAVE_CLAIM_TIMEOUT)
        expect(topics.retirePendingSelfEcho).not.toHaveBeenCalled()
    })
})

describe('discardSettledNoLongerNeeded', () => {
    test('keeps tombstones only while an older load is in flight', () => {
        const { topics, claims } = setup()
        topics.settledSelfEchoes.add('old')
        topics.pendingSelfEchoAcknowledgementVersions.set('old', 2)
        topics.settledSelfEchoes.add('new')
        topics.pendingSelfEchoAcknowledgementVersions.set('new', 5)
        topics.activeLoadAcknowledgementVersions.set(1, 3)

        claims.discardSettledNoLongerNeeded()
        expect([...topics.settledSelfEchoes]).toEqual(['new'])
    })
})

describe('connection lifecycle', () => {
    test('a disconnect retires acknowledged claims and marks the rest', () => {
        const { topics, claims } = setup()
        claim(topics, 's.1.a', { topicId: '7' })
        claim(topics, 's.2.b', { creativeId: '43' })
        claim(topics, 's.3.c')
        topics.pendingSelfEchoCreativeIds.delete('s.3.c')
        topics.acknowledgedPendingSelfEchoes.add('s.1.a')

        claims.handleSubscriptionDisconnected()
        expect(topics.lastKnownRemoteTopicIdFor('42')).toBe('7')
        expect(topics.retirePendingSelfEcho).toHaveBeenCalledWith('s.1.a')
        expect(topics.possiblyMissedPendingSelfEchoesDuringDisconnect.has('s.2.b')).toBe(true)
        expect(topics.possiblyMissedPendingSelfEchoesDuringDisconnect.has('s.3.c')).toBe(false)
        expect(topics.retryDeferredLastTopicReconciliation).toHaveBeenCalledTimes(1)
        expect(topics.retryDeferredLastTopicReconciliation).toHaveBeenCalledWith('42')
    })

    test('markPossiblyMissed flags only unacknowledged claims', () => {
        const { topics, claims } = setup()
        claim(topics, 's.1.a')
        claim(topics, 's.2.b')
        topics.acknowledgedPendingSelfEchoes.add('s.2.b')
        claims.markPossiblyMissed()
        expect([...topics.possiblyMissedPendingSelfEchoes]).toEqual(['s.1.a'])
    })

    test('releaseAcknowledged drops only acknowledged claims', () => {
        const { topics, claims } = setup()
        claim(topics, 's.1.a')
        claim(topics, 's.2.b')
        topics.acknowledgedPendingSelfEchoes.add('s.2.b')
        claims.releaseAcknowledged()
        expect(topics.pendingSelfEchoes).toEqual(['s.1.a'])
    })

    test('releaseAcknowledgedOutside keeps claims on the resolved stream', () => {
        const { topics, claims } = setup()
        claim(topics, 's.1.a', { creativeId: '42' })
        claim(topics, 's.2.b', { creativeId: '43' })
        claim(topics, 's.3.c', { creativeId: '43' })
        topics.acknowledgedPendingSelfEchoes.add('s.1.a')
        topics.acknowledgedPendingSelfEchoes.add('s.2.b')
        claims.releaseAcknowledgedOutside(42)
        expect(topics.pendingSelfEchoes).toEqual(['s.1.a', 's.3.c'])
    })

    test('acknowledge marks a pending claim as committed', () => {
        const { topics, claims } = setup()
        claim(topics, 's.1.a', { possiblyMissed: true })
        claims.acknowledge('s.1.a')
        claims.acknowledge('s.9.z')
        expect(topics.acknowledgedPendingSelfEchoes.has('s.1.a')).toBe(true)
        expect(topics.possiblyMissedPendingSelfEchoes.has('s.1.a')).toBe(false)
        expect(topics.acknowledgedPendingSelfEchoes.has('s.9.z')).toBe(false)
    })
})

describe('dropping claims', () => {
    test('dropAll clears every claim and invalidates every known stream', () => {
        const { topics, claims } = setup()
        claim(topics, 's.1.a', { creativeId: '42' })
        topics.saveOrderState.subscriptionGenerationFor('50')
        topics.retiredSelfEchoSequenceHighWaters.set('s', 1)
        topics.settledSelfEchoes.add('s.0.z')

        claims.dropAll()
        expect(topics.pendingSelfEchoes).toEqual([])
        expect(topics.settledSelfEchoes.size).toBe(0)
        expect(topics.retiredSelfEchoSequenceHighWaters.size).toBe(0)
        expect(topics.saveOrderState.subscriptionGenerationFor('42')).toBe(1)
        expect(topics.saveOrderState.subscriptionGenerationFor('50')).toBe(1)
    })

    test('dropForCreative clears only that stream', () => {
        const { topics, claims } = setup()
        claim(topics, 's.1.a', { creativeId: '42' })
        claim(topics, 's.2.b', { creativeId: '43' })
        topics.settledSelfEchoes.add('s.0.z')
        topics.pendingSelfEchoCreativeIds.set('s.0.z', '42')

        claims.dropForCreative(42)
        expect(topics.pendingSelfEchoes).toEqual(['s.2.b'])
        expect(topics.settledSelfEchoes.size).toBe(0)
        expect(topics.saveOrderState.subscriptionGenerationFor('42')).toBe(1)
        expect(topics.saveOrderState.subscriptionGenerationFor('43')).toBe(0)
    })
})

describe('remapForCreative', () => {
    test('is a no-op when the shell is its own stream', () => {
        const { topics, claims } = setup()
        claim(topics, 's.1.a', { creativeId: '42' })
        claims.remapForCreative(42, '42')
        expect(topics.pendingSelfEchoCreativeIds.get('s.1.a')).toBe('42')
    })

    test('moves baselines, revisions and claims from the shell to its origin', () => {
        const { topics, claims } = setup()
        topics.setLastKnownRemoteTopicId('7', 'a')
        topics.observeLastTopicRevision('7', [1, 4])
        claim(topics, 's.1.a', { creativeId: '7' })
        claim(topics, 's.2.b', { creativeId: '8' })
        topics.settledSelfEchoes.add('s.0.z')
        topics.pendingSelfEchoCreativeIds.set('s.0.z', '7')

        claims.remapForCreative('7', '9')
        expect(topics.lastKnownRemoteTopicIdFor('9')).toBe('a')
        expect(topics.lastKnownRemoteTopicIds.has('7')).toBe(false)
        expect(topics.highestLastTopicRevisions.get('9')).toEqual([1, 4])
        expect(topics.highestLastTopicRevisions.has('7')).toBe(false)
        expect(topics.pendingSelfEchoCreativeIds.get('s.1.a')).toBe('9')
        expect(topics.pendingSelfEchoCreativeIds.get('s.0.z')).toBe('9')
        expect(topics.pendingSelfEchoCreativeIds.get('s.2.b')).toBe('8')
    })

    test('never overwrites the origin baseline and tolerates a shell without state', () => {
        const { topics, claims } = setup()
        topics.setLastKnownRemoteTopicId('7', 'a')
        topics.setLastKnownRemoteTopicId('9', 'b')
        claims.remapForCreative('7', '9')
        expect(topics.lastKnownRemoteTopicIdFor('9')).toBe('b')

        claims.remapForCreative('5', '9')
        expect(topics.lastKnownRemoteTopicIdFor('9')).toBe('b')
    })
})
