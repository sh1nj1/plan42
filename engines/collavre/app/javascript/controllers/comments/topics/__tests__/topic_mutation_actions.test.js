/** @jest-environment jsdom */
import { jest } from '@jest/globals'

const alertDialog = jest.fn()
const confirmDialog = jest.fn()
jest.unstable_mockModule('../../../../lib/utils/dialog', () => ({ alertDialog, confirmDialog }))

const {
    saveTopicOrder,
    deleteTopic,
    archiveTopic,
    unarchiveTopic,
    updateTopic,
} = await import('../topic_mutation_actions')

function controller(overrides = {}) {
    const listTarget = document.createElement('div')
    return {
        creativeId: '42',
        listTarget,
        currentTopicId: '',
        mainTopicId: '1',
        systemTopicId: null,
        topics: [{ id: 1, name: 'Main' }, { id: 2, name: 'Two' }],
        canManageTopics: true,
        canCreateTopic: true,
        canSetPrimaryAgent: false,
        _topicScrollInterruptionVersion: 0,
        _topicScrollInterrupted: true,
        reloadTopicSelection: { clear: jest.fn() },
        loadTopics: jest.fn(),
        renderTopics: jest.fn(),
        restoreSelection: jest.fn(),
        fallbackFromRemovedTopic: jest.fn(),
        applyArchiveTransition: jest.fn(),
        changeDetail: jest.fn(id => ({ topicId: id })),
        dispatch: jest.fn(),
        _i18n: key => `t:${key}`,
        ...overrides,
    }
}

function clickOn(id) {
    return { stopPropagation: jest.fn(), currentTarget: { dataset: id === undefined ? {} : { id } } }
}

function respond(ok, body = {}) {
    global.fetch = jest.fn().mockResolvedValue({ ok, json: async () => body })
}

let consoleError
beforeEach(() => {
    jest.clearAllMocks()
    document.head.innerHTML = '<meta name="csrf-token" content="token">'
    consoleError = jest.spyOn(console, 'error').mockImplementation(() => {})
})
afterEach(() => {
    consoleError.mockRestore()
    delete global.fetch
})

describe('saveTopicOrder', () => {
    test('does nothing without a creative', async () => {
        global.fetch = jest.fn()
        await saveTopicOrder(controller({ creativeId: null }), [1])
        expect(global.fetch).not.toHaveBeenCalled()
    })

    test('posts the order with the CSRF token', async () => {
        respond(true)
        const c = controller()
        await saveTopicOrder(c, [2, 1])
        expect(global.fetch).toHaveBeenCalledWith('/creatives/42/topics/reorder', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'token' },
            body: JSON.stringify({ topic_ids: [2, 1] }),
        })
        expect(c.loadTopics).not.toHaveBeenCalled()
    })

    test('reloads after a rejected or failed request', async () => {
        respond(false)
        const rejected = controller()
        await saveTopicOrder(rejected, [1])
        expect(rejected.loadTopics).toHaveBeenCalled()

        global.fetch = jest.fn().mockRejectedValue(new Error('offline'))
        const failed = controller()
        await saveTopicOrder(failed, [1])
        expect(failed.loadTopics).toHaveBeenCalled()
        expect(consoleError).toHaveBeenCalledWith('Error saving topic order', expect.any(Error))
    })
})

describe('deleteTopic', () => {
    test('stops when the user cancels the confirmation', async () => {
        confirmDialog.mockResolvedValue(false)
        global.fetch = jest.fn()
        const c = controller()
        c.listTarget.dataset.confirmDeleteText = 'Sure?'
        const event = clickOn('2')
        await deleteTopic(c, event)
        expect(event.stopPropagation).toHaveBeenCalled()
        expect(confirmDialog).toHaveBeenCalledWith('Sure?', { danger: true })
        expect(global.fetch).not.toHaveBeenCalled()
    })

    test('stops for a button without an id', async () => {
        confirmDialog.mockResolvedValue(true)
        global.fetch = jest.fn()
        await deleteTopic(controller(), clickOn())
        expect(confirmDialog).toHaveBeenCalledWith(expect.stringContaining('delete all messages'), { danger: true })
        expect(global.fetch).not.toHaveBeenCalled()
    })

    test('deletes an unselected topic and reloads', async () => {
        confirmDialog.mockResolvedValue(true)
        respond(true)
        const c = controller()
        await deleteTopic(c, clickOn('2'))
        expect(global.fetch).toHaveBeenCalledWith('/creatives/42/topics/2', { method: 'DELETE', headers: { 'X-CSRF-Token': 'token' } })
        expect(c._topicScrollInterrupted).toBe(true)
        expect(c.fallbackFromRemovedTopic).not.toHaveBeenCalled()
        expect(c.loadTopics).toHaveBeenCalled()
    })

    test('falls back from the deleted selection and re-enables scrolling', async () => {
        confirmDialog.mockResolvedValue(true)
        respond(true)
        const c = controller({ currentTopicId: '2' })
        await deleteTopic(c, clickOn('2'))
        expect(c._topicScrollInterrupted).toBe(false)
        expect(c.fallbackFromRemovedTopic).toHaveBeenCalledWith('2')
        expect(c.dispatch).toHaveBeenCalledWith('change', { detail: { topicId: '', mainTopicId: '1' } })
        expect(c.loadTopics).toHaveBeenCalled()
    })

    test('a newer scroll gesture keeps the strip where the user put it', async () => {
        confirmDialog.mockResolvedValue(true)
        const c = controller({ currentTopicId: '2' })
        global.fetch = jest.fn(async () => {
            c._topicScrollInterruptionVersion += 1
            c.currentTopicId = ''
            return { ok: true }
        })
        await deleteTopic(c, clickOn('2'))
        expect(c._topicScrollInterrupted).toBe(true)
        expect(c.fallbackFromRemovedTopic).not.toHaveBeenCalled()
    })

    test('delegates a reserved topic to the reload path', async () => {
        confirmDialog.mockResolvedValue(true)
        respond(true)
        const c = controller()
        await deleteTopic(c, clickOn('1'))
        expect(c.mainTopicId).toBeNull()
        expect(c.loadTopics).toHaveBeenCalledTimes(1)
    })

    test('alerts on a rejected delete and logs a failed one', async () => {
        confirmDialog.mockResolvedValue(true)
        respond(false)
        await deleteTopic(controller(), clickOn('2'))
        expect(alertDialog).toHaveBeenCalledWith('t:delete_error')

        global.fetch = jest.fn().mockRejectedValue(new Error('offline'))
        await deleteTopic(controller(), clickOn('2'))
        expect(consoleError).toHaveBeenCalledWith('Error deleting topic', expect.any(Error))
    })
})

describe('archiveTopic', () => {
    test('ignores a button without an id', async () => {
        global.fetch = jest.fn()
        await archiveTopic(controller(), clickOn())
        expect(global.fetch).not.toHaveBeenCalled()
    })

    test('archives an unselected topic', async () => {
        respond(true)
        const c = controller()
        await archiveTopic(c, clickOn('2'))
        expect(global.fetch).toHaveBeenCalledWith('/creatives/42/topics/2/archive', { method: 'PATCH', headers: { 'X-CSRF-Token': 'token' } })
        expect(c.archivedAwayTopicId).toBeUndefined()
        expect(c.applyArchiveTransition).toHaveBeenCalledWith('archived', { id: '2' })
        expect(c.loadTopics).toHaveBeenCalled()
    })

    test('moves off an archived selection and guards against the stale preference', async () => {
        respond(true)
        const c = controller({ currentTopicId: '2' })
        await archiveTopic(c, clickOn('2'))
        expect(c._topicScrollInterrupted).toBe(false)
        expect(c.archivedAwayTopicId).toBe('2')
        expect(c.reloadTopicSelection.clear).toHaveBeenCalledWith('42', '2')
        expect(c.currentTopicId).toBe('')
        expect(c.dispatch).toHaveBeenCalledWith('change', { detail: { topicId: '', mainTopicId: '1' } })
    })

    test('alerts on a rejected archive and logs a failed one', async () => {
        respond(false)
        await archiveTopic(controller(), clickOn('2'))
        expect(alertDialog).toHaveBeenCalledWith('t:archive_error')

        document.head.innerHTML = ''
        global.fetch = jest.fn()
        await archiveTopic(controller(), clickOn('2'))
        expect(consoleError).toHaveBeenCalledWith('Error archiving topic', expect.any(TypeError))
    })
})

describe('unarchiveTopic', () => {
    test('ignores a button without an id', async () => {
        global.fetch = jest.fn()
        await unarchiveTopic(controller(), clickOn())
        expect(global.fetch).not.toHaveBeenCalled()
    })

    test('restores the topic and reloads', async () => {
        respond(true)
        const c = controller()
        await unarchiveTopic(c, clickOn('3'))
        expect(global.fetch).toHaveBeenCalledWith('/creatives/42/topics/3/unarchive', { method: 'PATCH', headers: { 'X-CSRF-Token': 'token' } })
        expect(c.applyArchiveTransition).toHaveBeenCalledWith('unarchived', { id: '3' })
        expect(c.loadTopics).toHaveBeenCalled()
    })

    test('alerts on a rejected restore and logs a failed one', async () => {
        respond(false)
        await unarchiveTopic(controller(), clickOn('3'))
        expect(alertDialog).toHaveBeenCalledWith('t:restore_error')

        global.fetch = jest.fn().mockRejectedValue(new Error('offline'))
        await unarchiveTopic(controller(), clickOn('3'))
        expect(consoleError).toHaveBeenCalledWith('Error restoring topic', expect.any(Error))
    })
})

describe('updateTopic', () => {
    test('does nothing without a creative', async () => {
        global.fetch = jest.fn()
        await updateTopic(controller({ creativeId: null }), 2, 'X')
        expect(global.fetch).not.toHaveBeenCalled()
    })

    test('merges the renamed topic and re-renders', async () => {
        respond(true, { id: 2, name: 'Renamed' })
        const c = controller()
        await updateTopic(c, '2', 'Renamed')
        expect(global.fetch).toHaveBeenCalledWith('/creatives/42/topics/2', {
            method: 'PATCH',
            headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'token' },
            body: JSON.stringify({ topic: { name: 'Renamed' } }),
        })
        expect(c.topics[1]).toEqual({ id: 2, name: 'Renamed' })
        expect(c.renderTopics).toHaveBeenCalledWith(c.topics, true, true, false)
        expect(c.restoreSelection).toHaveBeenCalled()
    })

    test('re-renders even when the topic left the cache meanwhile', async () => {
        respond(true, { id: 9, name: 'Gone' })
        const c = controller()
        await updateTopic(c, '9', 'Gone')
        expect(c.topics).toHaveLength(2)
        expect(c.renderTopics).toHaveBeenCalled()
    })

    test('alerts and reloads on a rejected or failed rename', async () => {
        respond(false)
        const rejected = controller()
        await updateTopic(rejected, '2', 'X')
        expect(alertDialog).toHaveBeenCalledWith('t:update_error')
        expect(rejected.loadTopics).toHaveBeenCalled()

        global.fetch = jest.fn().mockRejectedValue(new Error('offline'))
        const failed = controller()
        await updateTopic(failed, '2', 'X')
        expect(failed.loadTopics).toHaveBeenCalled()
        expect(consoleError).toHaveBeenCalledWith('Error updating topic', expect.any(Error))
    })
})
