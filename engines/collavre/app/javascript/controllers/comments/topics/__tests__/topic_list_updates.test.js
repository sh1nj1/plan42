/** @jest-environment jsdom */
import { jest } from '@jest/globals'
import {
    applyArchiveTransition,
    pruneArchivedBadges,
    orderTopicsByIds,
    reorderTopicsFromServer,
    updateTopicInList,
    removeTopic,
    handleNewMessage,
    clearNewMessageBadge,
} from '../topic_list_updates'

function controller(overrides = {}) {
    const listTarget = document.createElement('div')
    return {
        listTarget,
        topics: [{ id: 1, name: 'Main' }, { id: 2, name: 'Two' }],
        archivedTopics: [{ id: 3, name: 'Old' }],
        archivedWithNewMessages: new Set(),
        canManageTopics: true,
        canCreateTopic: false,
        canSetPrimaryAgent: true,
        currentTopicId: '',
        mainTopicId: '1',
        systemTopicId: null,
        _loadTopicsVersion: 1,
        activeLoadAcknowledgementVersions: new Map(),
        renderTopics: jest.fn(),
        restoreSelection: jest.fn(),
        refreshOpenTopicListPopup: jest.fn(),
        fallbackFromRemovedTopic: jest.fn(),
        dispatch: jest.fn(),
        loadTopics: jest.fn(),
        isArchivedTopic: jest.fn(id => String(id) === '3'),
        ...overrides,
    }
}

describe('applyArchiveTransition', () => {
    test('ignores a topic without an id', () => {
        const c = controller()
        applyArchiveTransition(c, 'archived', null)
        applyArchiveTransition(c, 'archived', {})
        expect(c.topics).toHaveLength(2)
    })

    test('moves a known topic into the archive, merging the broadcast payload', () => {
        const c = controller()
        applyArchiveTransition(c, 'archived', { id: '2', loop: null })
        expect(c.topics.map(t => t.id)).toEqual([1])
        expect(c.archivedTopics).toEqual([{ id: 3, name: 'Old' }, { id: '2', name: 'Two', loop: null }])
    })

    test('restores a topic and drops stale archive badges', () => {
        const c = controller({ archivedWithNewMessages: new Set(['3']) })
        applyArchiveTransition(c, 'unarchived', { id: 3 })
        expect(c.topics.map(t => t.id)).toEqual([1, 2, 3])
        expect(c.archivedTopics).toEqual([])
        expect(c.archivedWithNewMessages.size).toBe(0)
    })

    test('handles empty caches and unknown topics', () => {
        const c = controller({ topics: undefined, archivedTopics: undefined })
        applyArchiveTransition(c, 'unarchived', { id: 9 })
        expect(c.topics).toEqual([{ id: 9 }])
        expect(c.archivedTopics).toEqual([])
    })
})

describe('pruneArchivedBadges', () => {
    test('keeps badges only for topics still archived', () => {
        const c = controller({ archivedWithNewMessages: new Set(['3', '2']) })
        pruneArchivedBadges(c)
        expect([...c.archivedWithNewMessages]).toEqual(['3'])

        const empty = controller({ archivedTopics: undefined, archivedWithNewMessages: new Set(['3']) })
        pruneArchivedBadges(empty)
        expect(empty.archivedWithNewMessages.size).toBe(0)

        const none = controller()
        pruneArchivedBadges(none)
        expect(none.archivedWithNewMessages.size).toBe(0)
    })
})

describe('server reorder', () => {
    test('orderTopicsByIds follows the server and appends unlisted topics', () => {
        const topics = [{ id: 1 }, { id: 2 }, { id: 3 }]
        expect(orderTopicsByIds(topics, ['3', 9, 1]).map(t => t.id)).toEqual([3, 1, 2])
    })

    test('reorderTopicsFromServer ignores malformed ids', () => {
        const c = controller()
        reorderTopicsFromServer(c, null)
        reorderTopicsFromServer(c, '1,2')
        expect(c.renderTopics).not.toHaveBeenCalled()
    })

    test('reorderTopicsFromServer re-renders in the new order', () => {
        const c = controller()
        reorderTopicsFromServer(c, [2, 1])
        expect(c.topics.map(t => t.id)).toEqual([2, 1])
        expect(c.renderTopics).toHaveBeenCalledWith(c.topics, true, false, true)
        expect(c.restoreSelection).toHaveBeenCalled()
    })
})

describe('updateTopicInList', () => {
    test('re-renders and refreshes the popup when a listed topic changes', () => {
        const c = controller()
        updateTopicInList(c, { id: 3, name: 'Renamed' })
        expect(c.archivedTopics[0].name).toBe('Renamed')
        expect(c.renderTopics).toHaveBeenCalled()
        expect(c.restoreSelection).toHaveBeenCalled()
        expect(c.refreshOpenTopicListPopup).toHaveBeenCalled()
    })

    test('ignores unknown topics and missing caches', () => {
        const c = controller({ topics: undefined, archivedTopics: undefined })
        updateTopicInList(c, { id: 9, name: 'X' })
        expect(c.renderTopics).not.toHaveBeenCalled()
    })
})

describe('removeTopic', () => {
    test('ignores a blank id', () => {
        const c = controller()
        removeTopic(c, '')
        expect(c.renderTopics).not.toHaveBeenCalled()
    })

    test('hands a reserved topic to the reload path', () => {
        const c = controller({ currentTopicId: '1', changeDetail: jest.fn(() => ({})) })
        removeTopic(c, '1')
        expect(c.mainTopicId).toBeNull()
        expect(c.loadTopics).toHaveBeenCalled()
        expect(c.renderTopics).not.toHaveBeenCalled()
    })

    test('defers to the replacement load while one is in flight', () => {
        const c = controller({ currentTopicId: '2' })
        c.activeLoadAcknowledgementVersions.set(1, 0)
        removeTopic(c, '2')
        expect(c.fallbackFromRemovedTopic).toHaveBeenCalledWith('2')
        expect(c.dispatch).toHaveBeenCalledWith('change', { detail: { topicId: '', mainTopicId: '1' } })
        expect(c.loadTopics).toHaveBeenCalled()
        expect(c.renderTopics).not.toHaveBeenCalled()

        const unselected = controller()
        unselected.activeLoadAcknowledgementVersions.set(1, 0)
        removeTopic(unselected, '2')
        expect(unselected.fallbackFromRemovedTopic).not.toHaveBeenCalled()
        expect(unselected.loadTopics).toHaveBeenCalled()
    })

    test('ignores a topic that is neither cached nor selected', () => {
        const c = controller()
        removeTopic(c, '9')
        expect(c.renderTopics).not.toHaveBeenCalled()
    })

    test('drops an archived topic, its badge and the selection', () => {
        const c = controller({ currentTopicId: '3', archivedWithNewMessages: new Set(['3']) })
        removeTopic(c, '3')
        expect(c.archivedTopics).toEqual([])
        expect(c.archivedWithNewMessages.size).toBe(0)
        expect(c.fallbackFromRemovedTopic).toHaveBeenCalledWith('3')
        expect(c.renderTopics).toHaveBeenCalled()
        expect(c.restoreSelection).toHaveBeenCalled()
    })

    test('falls back from a selected topic that is no longer cached', () => {
        const c = controller({ topics: undefined, archivedTopics: undefined, currentTopicId: '7' })
        removeTopic(c, '7')
        expect(c.fallbackFromRemovedTopic).toHaveBeenCalledWith('7')
        expect(c.topics).toEqual([])
    })

    test('drops a live topic without touching the selection', () => {
        const c = controller()
        removeTopic(c, 2)
        expect(c.topics.map(t => t.id)).toEqual([1])
        expect(c.fallbackFromRemovedTopic).not.toHaveBeenCalled()
    })
})

describe('new message badges', () => {
    function strip(c) {
        c.listTarget.innerHTML = `
            <span class="topic-tag" data-id="2">Two<span class="topic-unread-badge">1</span></span>
            <span class="topic-tag topic-archived" data-id="3">Old</span>
            <span class="topic-archived-toggle"></span>`
        return c
    }

    beforeEach(() => jest.useFakeTimers())
    afterEach(() => jest.useRealTimers())

    test('ignores messages without a topic or for the open topic', () => {
        const c = strip(controller({ currentTopicId: '2' }))
        handleNewMessage(c, { detail: {} })
        handleNewMessage(c, { detail: { topicId: 2 } })
        expect(c.listTarget.querySelector('.has-new-messages')).toBeNull()
    })

    test('badges a live chip and schedules a count refresh', () => {
        const c = strip(controller())
        handleNewMessage(c, { detail: { topicId: '2' } })
        expect(c.listTarget.querySelector('[data-id="2"]').classList.contains('has-new-messages')).toBe(true)
        expect(c.listTarget.querySelector('.topic-archived-toggle').classList.contains('has-new-messages')).toBe(false)
        expect(c._unreadCountRefreshTimer).toBeDefined()
    })

    test('badges an archived topic on its chip and the toggle, even when collapsed', () => {
        const c = strip(controller())
        handleNewMessage(c, { detail: { topicId: '3' } })
        expect(c.archivedWithNewMessages.has('3')).toBe(true)
        expect(c.listTarget.querySelector('.topic-archived-toggle').classList.contains('has-new-messages')).toBe(true)

        const collapsed = controller()
        handleNewMessage(collapsed, { detail: { topicId: '3' } })
        expect(collapsed.archivedWithNewMessages.has('3')).toBe(true)
        handleNewMessage(collapsed, { detail: { topicId: '8' } })
    })

    test('clearNewMessageBadge clears the chip, the cached count and the last toggle badge', () => {
        const c = strip(controller({ archivedWithNewMessages: new Set(['3', '4']) }))
        c.listTarget.querySelector('.topic-archived-toggle').classList.add('has-new-messages')
        c.topics[1].unread_count = 1
        clearNewMessageBadge(c, '2')
        expect(c.listTarget.querySelector('.topic-unread-badge')).toBeNull()
        expect(c.topics[1].unread_count).toBe(0)

        clearNewMessageBadge(c, '3')
        expect(c.listTarget.querySelector('.topic-archived-toggle').classList.contains('has-new-messages')).toBe(true)
        clearNewMessageBadge(c, '4')
        expect(c.listTarget.querySelector('.topic-archived-toggle').classList.contains('has-new-messages')).toBe(false)
    })

    test('clearNewMessageBadge tolerates missing chips, caches and toggle', () => {
        const c = controller({ topics: undefined, archivedTopics: undefined, archivedWithNewMessages: new Set(['9']) })
        clearNewMessageBadge(c, '9')
        expect(c.archivedWithNewMessages.size).toBe(0)
    })
})
