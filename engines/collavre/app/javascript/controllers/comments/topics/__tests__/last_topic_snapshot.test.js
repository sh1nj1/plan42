/** @jest-environment jsdom */
import { jest } from '@jest/globals'
import { reconcileLastTopicSnapshot } from '../last_topic_snapshot'
import { fakeTopics, claim } from './topics_fixture'

function snapshot(overrides = {}) {
    return {
        creativeId: '7',
        effectiveCreativeId: '42',
        selectionEpoch: 1,
        acknowledgedSaveVersion: 0,
        snapshotTopicId: '5',
        snapshotAllMessages: false,
        snapshotTopicRevision: null,
        ...overrides,
    }
}

function setup(overrides) {
    const topics = fakeTopics(overrides)
    topics.hasUnacknowledgedRevisionedSaveFor = jest.fn(() => false)
    topics.latestPendingSelfEchoTopicIdFor = jest.fn(() => undefined)
    return topics
}

test('a stale snapshot is display data only', () => {
    const topics = setup({ _explicitAllMessagesSelection: true, serverLastTopicId: '3' })
    topics.observeLastTopicRevision('42', [1, 5])
    const result = reconcileLastTopicSnapshot(topics, snapshot({ snapshotTopicRevision: [1, 4] }))
    expect(result).toEqual({ skipLastTopicReconciliation: true, keepEmptySelection: false })
    expect(topics.reloadTopicSelection.reconcile).not.toHaveBeenCalled()
    expect(topics.serverLastTopicId).toBe('3')
    expect(topics._explicitAllMessagesSelection).toBe(true)
})

test('an unacknowledged revisioned save defers reconciliation', () => {
    const topics = setup()
    topics.hasUnacknowledgedRevisionedSaveFor.mockReturnValue(true)
    const result = reconcileLastTopicSnapshot(topics, snapshot({ snapshotTopicRevision: [1, 1] }))
    expect(result.skipLastTopicReconciliation).toBe(true)
    expect(topics.deferredLastTopicReconciliations.has('42')).toBe(true)
})

describe('a pick made while the fetch was in flight', () => {
    test('wins, keeping the snapshot as the first remote baseline', () => {
        const topics = setup({ _pickTopicId: '9' })
        topics.reloadTopicSelection.reconcile.mockReturnValue(true)
        const result = reconcileLastTopicSnapshot(topics, snapshot({ snapshotTopicRevision: [2, 1] }))
        expect(topics.reloadTopicSelection.reconcile).toHaveBeenCalledWith('7', '42', 1, { topicId: '5', revision: [2, 1] })
        expect(result).toEqual({ skipLastTopicReconciliation: false, keepEmptySelection: false })
        expect(topics.serverLastTopicId).toBe('9')
        expect(topics.lastKnownRemoteTopicIdFor('42')).toBe('5')
        expect(topics._explicitAllMessagesSelection).toBe(false)
    })

    test('an empty winning pick is All Messages and keeps a newer baseline', () => {
        const topics = setup({ _pickTopicId: '' })
        topics.setLastKnownRemoteTopicId('42', '8')
        topics.reloadTopicSelection.reconcile.mockReturnValue(true)
        const result = reconcileLastTopicSnapshot(topics, snapshot())
        expect(result.keepEmptySelection).toBe(true)
        expect(topics._explicitAllMessagesSelection).toBe(true)
        expect(topics.lastKnownRemoteTopicIdFor('42')).toBe('8')
    })
})

describe('the snapshot preference', () => {
    test('is adopted when no own save follows it', () => {
        const topics = setup()
        const result = reconcileLastTopicSnapshot(topics, snapshot({ acknowledgedSaveVersion: 4, snapshotTopicRevision: [1, 1] }))
        expect(topics.latestPendingSelfEchoTopicIdFor).toHaveBeenCalledWith('42', '5', 4, [1, 1])
        expect(result.keepEmptySelection).toBe(false)
        expect(topics.serverLastTopicId).toBe('5')
        expect(topics.lastKnownRemoteTopicIdFor('42')).toBe('5')
    })

    test('an explicit empty preference is All Messages', () => {
        const topics = setup()
        const result = reconcileLastTopicSnapshot(topics, snapshot({ snapshotTopicId: '', snapshotAllMessages: true }))
        expect(result.keepEmptySelection).toBe(true)
        expect(topics._explicitAllMessagesSelection).toBe(true)
    })

    test('yields to the newest own save the snapshot predates', () => {
        const topics = setup()
        claim(topics, 'a')
        topics.latestPendingSelfEchoTopicIdFor.mockReturnValueOnce('6').mockReturnValueOnce('')
        expect(reconcileLastTopicSnapshot(topics, snapshot()).keepEmptySelection).toBe(false)
        expect(topics.serverLastTopicId).toBe('6')
        expect(topics.lastKnownRemoteTopicIdFor('42')).toBeUndefined()

        expect(reconcileLastTopicSnapshot(topics, snapshot()).keepEmptySelection).toBe(true)
        expect(topics.serverLastTopicId).toBe('')
    })
})
