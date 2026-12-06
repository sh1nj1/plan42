/** @jest-environment jsdom */
import SelfEchoOrdering, { lastTopicSaveClientIdParts, isLastTopicSaveFromThisTab } from '../self_echo_ordering'
import { LAST_TOPIC_SAVE_WINDOW_NAME_PREFIX } from '../save_order_state'
import { fakeTopics, claim } from './topics_fixture'

afterEach(() => { window.name = '' })

describe('client id helpers', () => {
    test('lastTopicSaveClientIdParts parses session and sequence', () => {
        expect(lastTopicSaveClientIdParts('abc-1.12.nonce')).toEqual({ sessionId: 'abc-1', sequence: 12 })
        expect(lastTopicSaveClientIdParts('abc.0.nonce')).toBeNull()
        expect(lastTopicSaveClientIdParts(undefined)).toBeNull()
    })

    test('isLastTopicSaveFromThisTab matches the tab session in window.name', () => {
        expect(isLastTopicSaveFromThisTab('tab.1.n')).toBe(false)
        window.name = `${LAST_TOPIC_SAVE_WINDOW_NAME_PREFIX}tab`
        expect(isLastTopicSaveFromThisTab('tab.1.n')).toBe(true)
        expect(isLastTopicSaveFromThisTab('other.1.n')).toBe(false)
        expect(isLastTopicSaveFromThisTab('garbage')).toBe(false)
        expect(isLastTopicSaveFromThisTab(null)).toBe(false)
        window.name = `${LAST_TOPIC_SAVE_WINDOW_NAME_PREFIX}bad session`
        expect(isLastTopicSaveFromThisTab('bad.1.n')).toBe(false)
    })
})

describe('latestTopicIdFor', () => {
    test('returns undefined when no claim follows the snapshot', () => {
        const topics = fakeTopics()
        claim(topics, 'a', { creativeId: '43', previousTopicId: 'x', topicId: 'y' })
        expect(new SelfEchoOrdering(topics).latestTopicIdFor('42', 'x', 0, null)).toBeUndefined()
    })

    test('follows the chain of serialized saves from the snapshot topic', () => {
        const topics = fakeTopics()
        claim(topics, 'b', { previousTopicId: 'y', topicId: 'z' })
        claim(topics, 'a', { previousTopicId: 'x', topicId: 'y' })
        expect(new SelfEchoOrdering(topics).latestTopicIdFor(42, 'x', 0, null)).toBe('z')
    })

    test('uses revisions when both sides have one, and settled tombstones count', () => {
        const topics = fakeTopics()
        topics.settledSelfEchoes.add('a')
        topics.pendingSelfEchoCreativeIds.set('a', '42')
        topics.pendingSelfEchoTopicIds.set('a', 'newer')
        topics.pendingSelfEchoRemoteRevisions.set('a', [1, 5])
        topics.acknowledgedPendingSelfEchoes.add('a')
        topics.pendingSelfEchoAcknowledgementVersions.set('a', 3)

        const ordering = new SelfEchoOrdering(topics)
        expect(ordering.latestTopicIdFor('42', 'x', 2, [1, 4])).toBe('newer')
        // Not newer than the snapshot revision.
        expect(ordering.latestTopicIdFor('42', 'x', 2, [1, 5])).toBeUndefined()
        // Acknowledged before the load began: describes an older snapshot.
        expect(ordering.latestTopicIdFor('42', 'x', 3, [1, 4])).toBeUndefined()
    })
})

describe('pendingPickWasSupersededWhileClosed', () => {
    test('is false without a pending pick', () => {
        expect(new SelfEchoOrdering(fakeTopics()).pendingPickWasSupersededWhileClosed('42', 'x', null)).toBe(false)
    })

    test('detects a snapshot that moved past a save made while closed', () => {
        const topics = fakeTopics({ _pendingPick: { topicId: 'p' } })
        claim(topics, 'a', { previousTopicId: 'base', topicId: 'p', possiblyMissed: true })
        const ordering = new SelfEchoOrdering(topics)
        expect(ordering.pendingPickWasSupersededWhileClosed('42', 'other', null)).toBe(true)
        expect(ordering.pendingPickWasSupersededWhileClosed('42', 'base', null)).toBe(false)

        topics.pendingSelfEchoRemoteRevisions.set('a', [1, 2])
        expect(ordering.pendingPickWasSupersededWhileClosed('42', 'base', [1, 3])).toBe(true)
        expect(ordering.pendingPickWasSupersededWhileClosed('42', 'base', [1, 2])).toBe(false)
    })

    test('ignores claims that were not missed, are elsewhere, or are for another topic', () => {
        const topics = fakeTopics({ _pendingPick: { topicId: 'p' } })
        claim(topics, 'open', { topicId: 'p' })
        claim(topics, 'elsewhere', { creativeId: '43', topicId: 'p', possiblyMissed: true })
        claim(topics, 'other-topic', { topicId: 'q', possiblyMissed: true })
        expect(new SelfEchoOrdering(topics).pendingPickWasSupersededWhileClosed('42', 'zzz', null)).toBe(false)
    })
})

describe('hasUnacknowledgedRevisionedSaveFor', () => {
    test('only applies to revisioned snapshots', () => {
        const topics = fakeTopics()
        claim(topics, 'a')
        expect(new SelfEchoOrdering(topics).hasUnacknowledgedRevisionedSaveFor('42', null)).toBe(false)
    })

    test('is true while a save on the stream has neither acknowledgement nor revision', () => {
        const topics = fakeTopics()
        claim(topics, 'a')
        claim(topics, 'b', { creativeId: '43' })
        const ordering = new SelfEchoOrdering(topics)
        expect(ordering.hasUnacknowledgedRevisionedSaveFor(42, [1, 1])).toBe(true)

        topics.acknowledgedPendingSelfEchoes.add('a')
        expect(ordering.hasUnacknowledgedRevisionedSaveFor('42', [1, 1])).toBe(false)
        topics.acknowledgedPendingSelfEchoes.delete('a')
        topics.pendingSelfEchoRemoteRevisions.set('a', [1, 1])
        expect(ordering.hasUnacknowledgedRevisionedSaveFor('42', [1, 1])).toBe(false)
    })
})
