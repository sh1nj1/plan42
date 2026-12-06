/** @jest-environment jsdom */
import { jest } from '@jest/globals'
import {
    UNREAD_COUNT_REFRESH_DELAY,
    applyUnreadCounts,
    unreadCountsFrom,
    refreshRenderedUnreadCounts,
    scheduleUnreadCountRefresh,
    cancelUnreadCountRefresh,
    refreshUnreadCounts,
} from '../unread_counts'

afterEach(() => {
    jest.useRealTimers()
    delete global.fetch
})

describe('applyUnreadCounts', () => {
    test('returns the topics unchanged without counts', () => {
        const topics = [{ id: 1 }]
        expect(applyUnreadCounts(topics)).toBe(topics)
        expect(applyUnreadCounts()).toEqual([])
    })

    test('overrides only the topics the counts name', () => {
        const untouched = { id: 2, unread_count: 5 }
        const result = applyUnreadCounts([{ id: 1, unread_count: 0 }, untouched], new Map([['1', 3]]))
        expect(result).toEqual([{ id: 1, unread_count: 3 }, untouched])
        expect(result[1]).toBe(untouched)
    })
})

describe('unreadCountsFrom', () => {
    test('reads active and archived topics from an object response', () => {
        const counts = unreadCountsFrom({ topics: [{ id: 1, unread_count: '2' }], archived_topics: [{ id: 9, unread_count: null }] })
        expect([...counts]).toEqual([['1', 2], ['9', 0]])
    })

    test('reads a bare array response and tolerates missing lists', () => {
        expect([...unreadCountsFrom([{ id: 3, unread_count: 1 }])]).toEqual([['3', 1]])
        expect([...unreadCountsFrom({})]).toEqual([])
    })
})

describe('refreshRenderedUnreadCounts', () => {
    function strip() {
        const el = document.createElement('div')
        el.innerHTML = `
            <span class="topic-tag" data-id="1">One<button></button></span>
            <span class="topic-tag" data-id="2">Two<span class="topic-unread-badge">9</span></span>
            <span class="topic-tag" data-id="3">Three<span class="topic-unread-badge">1</span></span>
            <span class="topic-tag" data-id="4"><input class="topic-edit-input"></span>
            <span class="topic-tag" data-id="5">Unknown</span>`
        return el
    }

    test('adds, updates and removes badges from cached counts', () => {
        const el = strip()
        refreshRenderedUnreadCounts(el,
            [{ id: 1, unread_count: 4 }, { id: 2, unread_count: 7 }, { id: 4, unread_count: 2 }],
            [{ id: 3, unread_count: 0 }])

        const badge = id => el.querySelector(`[data-id="${id}"] .topic-unread-badge`)
        expect(badge(1).textContent).toBe('4')
        expect(badge(1).nextElementSibling.tagName).toBe('BUTTON')
        expect(badge(2).textContent).toBe('7')
        expect(badge(3)).toBeNull()
        expect(badge(4)).toBeNull()
        expect(badge(5)).toBeNull()
    })

    test('tolerates missing caches', () => {
        const el = strip()
        refreshRenderedUnreadCounts(el, undefined, undefined)
        expect(el.querySelector('[data-id="2"] .topic-unread-badge').textContent).toBe('9')
    })
})

describe('scheduling', () => {
    function controller(overrides = {}) {
        return { refreshUnreadCounts: jest.fn().mockResolvedValue(), ...overrides }
    }

    test('debounces a refresh and runs it once', async () => {
        jest.useFakeTimers()
        const c = controller()
        scheduleUnreadCountRefresh(c)
        scheduleUnreadCountRefresh(c)
        jest.advanceTimersByTime(UNREAD_COUNT_REFRESH_DELAY)
        expect(c.refreshUnreadCounts).toHaveBeenCalledTimes(1)
        expect(c._unreadCountRefreshInFlight).toBe(true)
        await Promise.resolve()
        await Promise.resolve()
        expect(c._unreadCountRefreshInFlight).toBe(false)
        jest.advanceTimersByTime(UNREAD_COUNT_REFRESH_DELAY)
        expect(c.refreshUnreadCounts).toHaveBeenCalledTimes(1)
    })

    test('queues one follow-up while a refresh is in flight and logs failures', async () => {
        jest.useFakeTimers()
        const error = jest.spyOn(console, 'error').mockImplementation(() => {})
        let reject
        const c = controller({
            refreshUnreadCounts: jest.fn()
                .mockImplementationOnce(() => new Promise((_, r) => { reject = r }))
                .mockResolvedValue(),
        })
        scheduleUnreadCountRefresh(c)
        jest.advanceTimersByTime(UNREAD_COUNT_REFRESH_DELAY)
        scheduleUnreadCountRefresh(c)
        expect(c._unreadCountRefreshQueued).toBe(true)

        reject(new Error('boom'))
        for (let i = 0; i < 4; i++) await Promise.resolve()
        expect(error).toHaveBeenCalledWith('Failed to refresh topic unread counts', expect.any(Error))
        expect(c._unreadCountRefreshQueued).toBe(false)
        jest.advanceTimersByTime(UNREAD_COUNT_REFRESH_DELAY)
        expect(c.refreshUnreadCounts).toHaveBeenCalledTimes(2)
        error.mockRestore()
    })

    test('cancel clears a pending refresh and the queue', () => {
        jest.useFakeTimers()
        const c = controller({ _unreadCountRefreshQueued: true })
        scheduleUnreadCountRefresh(c)
        cancelUnreadCountRefresh(c)
        expect(c._unreadCountRefreshTimer).toBeNull()
        expect(c._unreadCountRefreshQueued).toBe(false)
        jest.advanceTimersByTime(UNREAD_COUNT_REFRESH_DELAY)
        expect(c.refreshUnreadCounts).not.toHaveBeenCalled()
    })
})

describe('refreshUnreadCounts', () => {
    function controller(overrides = {}) {
        const listTarget = document.createElement('div')
        listTarget.innerHTML = '<span class="topic-tag" data-id="1">One</span>'
        return {
            creativeId: '42',
            _loadTopicsVersion: 3,
            currentTopicId: '',
            listTarget,
            topics: [{ id: 1, unread_count: 0 }],
            archivedTopics: [{ id: 2, unread_count: 0 }],
            clearNewMessageBadge: jest.fn(),
            refreshOpenTopicListPopup: jest.fn(),
            ...overrides,
        }
    }

    function respond(body, ok = true) {
        global.fetch = jest.fn().mockResolvedValue({ ok, json: async () => body })
    }

    test('does nothing without a creative', async () => {
        global.fetch = jest.fn()
        await refreshUnreadCounts(controller({ creativeId: null }))
        expect(global.fetch).not.toHaveBeenCalled()
    })

    test('ignores a failed response', async () => {
        respond({}, false)
        const c = controller()
        await refreshUnreadCounts(c)
        expect(c._unreadCountsOverlay).toBeUndefined()
    })

    test('discards a response outrun by a creative switch or a reload', async () => {
        const c = controller()
        global.fetch = jest.fn().mockResolvedValue({
            ok: true,
            json: async () => { c._loadTopicsVersion += 1; return { topics: [] } },
        })
        await refreshUnreadCounts(c)
        expect(c._unreadCountsOverlay).toBeUndefined()

        const switched = controller()
        global.fetch = jest.fn().mockResolvedValue({
            ok: true,
            json: async () => { switched.creativeId = '43'; return { topics: [] } },
        })
        await refreshUnreadCounts(switched)
        expect(switched._unreadCountsOverlay).toBeUndefined()
    })

    test('merges counts, re-badges the strip and refreshes the popup', async () => {
        respond({ topics: [{ id: 1, unread_count: 5 }], archived_topics: [{ id: 2, unread_count: 1 }] })
        const c = controller({ currentTopicId: '2' })
        await refreshUnreadCounts(c)
        expect(global.fetch).toHaveBeenCalledWith('/creatives/42/topics')
        expect(c._unreadCountsOverlay).toEqual({ loadVersion: 3, counts: new Map([['1', 5], ['2', 1]]) })
        expect(c.topics).toEqual([{ id: 1, unread_count: 5 }])
        expect(c.archivedTopics).toEqual([{ id: 2, unread_count: 1 }])
        expect(c.clearNewMessageBadge).toHaveBeenCalledWith('2')
        expect(c.listTarget.querySelector('.topic-unread-badge').textContent).toBe('5')
        expect(c.refreshOpenTopicListPopup).toHaveBeenCalled()
    })

    test('skips the badge clear without a selection', async () => {
        respond({ topics: [] })
        const c = controller()
        await refreshUnreadCounts(c)
        expect(c.clearNewMessageBadge).not.toHaveBeenCalled()
    })
})
