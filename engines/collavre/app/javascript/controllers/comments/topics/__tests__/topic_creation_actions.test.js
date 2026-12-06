/** @jest-environment jsdom */
import { jest } from '@jest/globals'

const alertDialog = jest.fn()
const confirmDialog = jest.fn()
const fetchNextTopicName = jest.fn()
const createTopicWithComments = jest.fn()
jest.unstable_mockModule('../../../../lib/utils/dialog', () => ({ alertDialog, confirmDialog }))
jest.unstable_mockModule('../../../../lib/api/topics', () => ({ fetchNextTopicName, createTopicWithComments }))

const {
    selectCreatedTopic,
    createTopic,
    createTopicAndMoveComments,
    createTopicWithAgent,
    clearTopicPrimaryAgent,
    setTopicPrimaryAgent,
} = await import('../topic_creation_actions')

function controller(overrides = {}) {
    const listController = { clearSelection: jest.fn() }
    return {
        creativeId: '42',
        mainTopicId: '1',
        element: document.createElement('div'),
        topics: [{ id: 2, name: 'Two', primary_agent: { name: 'Bot' } }],
        _topicScrollInterrupted: true,
        applySelection: jest.fn(),
        reloadTopicSelection: { remember: jest.fn() },
        flushSaveLastTopic: jest.fn().mockResolvedValue(),
        loadTopics: jest.fn().mockResolvedValue(),
        dispatch: jest.fn(),
        updateTopicInList: jest.fn(),
        setTopicPrimaryAgent: jest.fn().mockResolvedValue(),
        application: { getControllerForElementAndIdentifier: jest.fn(() => listController) },
        listController,
        _i18n: key => (key === 'clear_agent_confirm' ? 'Release %{name}?' : `t:${key}`),
        ...overrides,
    }
}

function respond(ok, body, { jsonFails = false } = {}) {
    global.fetch = jest.fn().mockResolvedValue({
        ok,
        json: jsonFails ? async () => { throw new Error('not json') } : async () => body,
    })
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

test('selectCreatedTopic selects, remembers, flushes, then reloads', async () => {
    const order = []
    const c = controller({
        flushSaveLastTopic: jest.fn(async () => order.push('flush')),
        loadTopics: jest.fn(async () => order.push('load')),
    })
    await selectCreatedTopic(c, 7)
    expect(c._topicScrollInterrupted).toBe(false)
    expect(c.applySelection).toHaveBeenCalledWith(7, { pending: true })
    expect(c.reloadTopicSelection.remember).toHaveBeenCalledWith(7)
    expect(c.flushSaveLastTopic).toHaveBeenCalledWith(7)
    expect(order).toEqual(['flush', 'load'])
})

describe('createTopic', () => {
    test('does nothing without a creative', async () => {
        global.fetch = jest.fn()
        await createTopic(controller({ creativeId: null }), 'X')
        expect(global.fetch).not.toHaveBeenCalled()
    })

    test('creates, selects and announces the topic', async () => {
        respond(true, { id: 7 })
        const c = controller()
        const pending = createTopic(c, 'Plan')
        expect(c.creating).toBe(true)
        await pending
        expect(global.fetch).toHaveBeenCalledWith('/creatives/42/topics', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'token' },
            body: JSON.stringify({ topic: { name: 'Plan' } }),
        })
        expect(c.applySelection).toHaveBeenCalledWith(7, { pending: true })
        expect(c.dispatch).toHaveBeenCalledWith('change', { detail: { topicId: 7, mainTopicId: '1' } })
        expect(c.creating).toBe(false)
    })

    test('ignores a second submission while the first is pending', async () => {
        global.fetch = jest.fn()
            .mockResolvedValueOnce({ ok: true, json: async () => ({ id: 7 }) })
            .mockResolvedValueOnce({ ok: false, status: 422 })
        const c = controller()

        await Promise.all([createTopic(c, 'Plan'), createTopic(c, 'Plan')])

        expect(global.fetch).toHaveBeenCalledTimes(1)
        expect(c.dispatch).toHaveBeenCalledTimes(1)
        expect(alertDialog).not.toHaveBeenCalled()
    })

    test('alerts on a rejected create and logs a failed one', async () => {
        respond(false, {})
        const c = controller()
        await createTopic(c, 'Plan')
        expect(alertDialog).toHaveBeenCalledWith('t:create_error')
        expect(c.creating).toBe(false)

        global.fetch = jest.fn().mockRejectedValue(new Error('offline'))
        await createTopic(c, 'Plan')
        expect(consoleError).toHaveBeenCalledWith('Error creating topic', expect.any(Error))
        expect(c.creating).toBe(false)
    })
})

describe('createTopicAndMoveComments', () => {
    test('does nothing without a creative or a name', async () => {
        await createTopicAndMoveComments(controller({ creativeId: null }), [1])
        fetchNextTopicName.mockResolvedValue(null)
        await createTopicAndMoveComments(controller(), [1])
        expect(createTopicWithComments).not.toHaveBeenCalled()
    })

    test('uses the next suggested name, selects the topic and clears the list selection', async () => {
        fetchNextTopicName.mockResolvedValue('Topic 3')
        createTopicWithComments.mockResolvedValue({ ok: true, topic: { id: 9 } })
        const c = controller()
        await createTopicAndMoveComments(c, [5, 6])
        expect(fetchNextTopicName).toHaveBeenCalledWith('42')
        expect(createTopicWithComments).toHaveBeenCalledWith('42', 'Topic 3', [5, 6])
        expect(c.dispatch).toHaveBeenCalledWith('change', { detail: { topicId: 9, mainTopicId: '1' } })
        expect(c.application.getControllerForElementAndIdentifier).toHaveBeenCalledWith(c.element, 'comments--list')
        expect(c.listController.clearSelection).toHaveBeenCalled()
    })

    test('uses a given name and tolerates a missing list controller', async () => {
        createTopicWithComments.mockResolvedValue({ ok: true, topic: { id: 9 } })
        const c = controller()
        c.application.getControllerForElementAndIdentifier.mockReturnValue(null)
        await createTopicAndMoveComments(c, [5], 'Named')
        expect(fetchNextTopicName).not.toHaveBeenCalled()
        expect(createTopicWithComments).toHaveBeenCalledWith('42', 'Named', [5])
    })

    test('alerts the server error', async () => {
        createTopicWithComments.mockResolvedValue({ ok: false, error: 'Nope' })
        await createTopicAndMoveComments(controller(), [5], 'Named')
        expect(alertDialog).toHaveBeenCalledWith('Nope')
    })
})

describe('createTopicWithAgent', () => {
    const agent = { id: 4, name: 'Bot' }

    test('does nothing without a creative', async () => {
        global.fetch = jest.fn()
        await createTopicWithAgent(controller({ creativeId: null }), agent)
        expect(global.fetch).not.toHaveBeenCalled()
    })

    test('creates a topic named for the agent and selects it', async () => {
        respond(true, { id: 8 })
        const c = controller()
        await createTopicWithAgent(c, agent)
        expect(global.fetch).toHaveBeenCalledWith('/creatives/42/topics', expect.objectContaining({
            body: JSON.stringify({ topic: { name: 'Talk to Bot' }, agent_id: 4 }),
        }))
        expect(c.dispatch).toHaveBeenCalledWith('change', { detail: { topicId: 8, mainTopicId: '1' } })
    })

    test('alerts the first server error, the error field, or the fallback', async () => {
        respond(false, { errors: ['No access'] })
        await createTopicWithAgent(controller(), agent)
        expect(alertDialog).toHaveBeenLastCalledWith('No access')

        respond(false, { error: 'Denied' })
        await createTopicWithAgent(controller(), agent)
        expect(alertDialog).toHaveBeenLastCalledWith('Denied')

        respond(false, null, { jsonFails: true })
        await createTopicWithAgent(controller(), agent)
        expect(alertDialog).toHaveBeenLastCalledWith('t:create_error')
        expect(consoleError).toHaveBeenCalledWith('Failed to create topic with agent', undefined)
    })

    test('alerts the fallback when the request fails', async () => {
        global.fetch = jest.fn().mockRejectedValue(new Error('offline'))
        await createTopicWithAgent(controller(), agent)
        expect(consoleError).toHaveBeenCalledWith('Error creating topic with agent', expect.any(Error))
        expect(alertDialog).toHaveBeenCalledWith('t:create_error')
    })
})

describe('clearTopicPrimaryAgent', () => {
    function click(id) {
        return { preventDefault: jest.fn(), stopPropagation: jest.fn(), currentTarget: { dataset: id ? { id } : {} } }
    }

    test('ignores an avatar without a topic id', async () => {
        const c = controller()
        const event = click()
        await clearTopicPrimaryAgent(c, event)
        expect(event.preventDefault).toHaveBeenCalled()
        expect(event.stopPropagation).toHaveBeenCalled()
        expect(confirmDialog).not.toHaveBeenCalled()
    })

    test('releases after confirmation naming the agent', async () => {
        confirmDialog.mockResolvedValue(true)
        const c = controller()
        await clearTopicPrimaryAgent(c, click('2'))
        expect(confirmDialog).toHaveBeenCalledWith('Release Bot?')
        expect(c.setTopicPrimaryAgent).toHaveBeenCalledWith('2', null)
    })

    test('keeps the agent when the user declines, even for an uncached topic', async () => {
        confirmDialog.mockResolvedValue(false)
        const c = controller({ topics: undefined })
        await clearTopicPrimaryAgent(c, click('5'))
        expect(confirmDialog).toHaveBeenCalledWith('Release ?')
        expect(c.setTopicPrimaryAgent).not.toHaveBeenCalled()
    })
})

describe('setTopicPrimaryAgent', () => {
    test('does nothing without a creative', async () => {
        global.fetch = jest.fn()
        await setTopicPrimaryAgent(controller({ creativeId: null }), 2, { id: 4 })
        expect(global.fetch).not.toHaveBeenCalled()
    })

    test('assigns or releases and renders the returned topic', async () => {
        respond(true, { topic: { id: 2, primary_agent: { id: 4 } } })
        const c = controller()
        await setTopicPrimaryAgent(c, 2, { id: 4 })
        expect(global.fetch).toHaveBeenCalledWith('/creatives/42/topics/2/set_primary_agent', {
            method: 'PATCH',
            headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'token' },
            body: JSON.stringify({ agent_id: 4 }),
        })
        expect(c.updateTopicInList).toHaveBeenCalledWith({ id: 2, primary_agent: { id: 4 } })

        respond(true, null, { jsonFails: true })
        const released = controller()
        await setTopicPrimaryAgent(released, 2, null)
        expect(JSON.parse(global.fetch.mock.calls[0][1].body)).toEqual({ agent_id: null })
        expect(released.updateTopicInList).not.toHaveBeenCalled()
    })

    test('alerts the server error or the fallback', async () => {
        respond(false, { error: 'Locked' })
        await setTopicPrimaryAgent(controller(), 2, { id: 4 })
        expect(alertDialog).toHaveBeenLastCalledWith('Locked')

        respond(false, {})
        await setTopicPrimaryAgent(controller(), 2, { id: 4 })
        expect(alertDialog).toHaveBeenLastCalledWith('t:set_agent_error')

        global.fetch = jest.fn().mockRejectedValue(new Error('offline'))
        await setTopicPrimaryAgent(controller(), 2, { id: 4 })
        expect(consoleError).toHaveBeenCalledWith('Error setting primary agent', expect.any(Error))
        expect(alertDialog).toHaveBeenLastCalledWith('t:set_agent_error')
    })
})
