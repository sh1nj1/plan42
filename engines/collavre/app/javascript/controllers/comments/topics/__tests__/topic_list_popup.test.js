/** @jest-environment jsdom */
import { jest } from '@jest/globals'
import {
    topicListData,
    topicListPopupFor,
    setTopicListButtonExpanded,
    openTopicListPopup,
    refreshOpenTopicListPopup,
    prepareTopicListToggle,
} from '../topic_list_popup'

function popupController(isOpen) {
    return {
        popup: { isOpen: () => isOpen },
        openForTopics: jest.fn(),
        close: jest.fn(),
        updateTopics: jest.fn(),
    }
}

function controller({ popup = null, overrides = {} } = {}) {
    const element = document.createElement('div')
    document.body.appendChild(element)
    const button = document.createElement('button')
    return {
        element,
        topics: [{ id: 1 }],
        archivedTopics: [{ id: 2 }],
        mainTopicId: '1',
        hasTopicListButtonTarget: true,
        topicListButtonTarget: button,
        topicListToggleGuard: { consume: jest.fn(() => false), prepare: jest.fn() },
        selectTopic: jest.fn(),
        application: { getControllerForElementAndIdentifier: jest.fn(() => popup) },
        ...overrides,
    }
}

function clickEvent() {
    return { currentTarget: { getBoundingClientRect: () => ({ left: 1, top: 2 }) } }
}

afterEach(() => {
    document.body.innerHTML = ''
})

test('topicListData snapshots the caches with defaults', () => {
    const c = controller()
    c.element.dataset.topicMainText = 'Everything'
    expect(topicListData(c)).toEqual({
        topics: [{ id: 1 }], archivedTopics: [{ id: 2 }], mainTopicId: '1', allMessagesLabel: 'Everything',
    })
    expect(topicListData(controller({ overrides: { topics: null, archivedTopics: undefined } })))
        .toEqual({ topics: [], archivedTopics: [], mainTopicId: '1', allMessagesLabel: 'All Messages' })
})

test('topicListPopupFor tolerates a missing modal', () => {
    const c = controller()
    expect(topicListPopupFor(c, null)).toBeNull()
    expect(c.application.getControllerForElementAndIdentifier).not.toHaveBeenCalled()
})

test('setTopicListButtonExpanded updates aria-expanded only when the button exists', () => {
    const c = controller()
    setTopicListButtonExpanded(c, true)
    expect(c.topicListButtonTarget.getAttribute('aria-expanded')).toBe('true')
    const without = controller({ overrides: { hasTopicListButtonTarget: false } })
    setTopicListButtonExpanded(without, true)
    expect(without.topicListButtonTarget.hasAttribute('aria-expanded')).toBe(false)
})

describe('openTopicListPopup', () => {
    test('does nothing when the toggle guard consumes the click', () => {
        const c = controller()
        c.topicListToggleGuard.consume.mockReturnValue(true)
        openTopicListPopup(c, clickEvent())
        expect(document.getElementById('topic-list-modal')).toBeNull()
    })

    test('creates the modal on first use and opens it on the next frame', () => {
        const popup = popupController(false)
        const c = controller({ popup })
        c.element.dataset.topicSearchPlaceholderText = 'Find…'
        let frame
        global.requestAnimationFrame = fn => { frame = fn; return 1 }
        openTopicListPopup(c, clickEvent())

        const modal = c.element.querySelector('#topic-list-modal')
        expect(modal.dataset.controller).toBe('topic-list')
        expect(modal.style.display).toBe('none')
        expect(modal.querySelector('input').placeholder).toBe('Find…')

        frame()
        expect(popup.openForTopics).toHaveBeenCalledWith(topicListData(c), { left: 1, top: 2 }, expect.any(Function), c.element)
        expect(c.topicListButtonTarget.getAttribute('aria-expanded')).toBe('true')
        popup.openForTopics.mock.calls[0][2]({ id: 5 })
        expect(c.selectTopic).toHaveBeenCalledWith(5, { userInitiated: true })
    })

    test('logs when the popup controller never connects', () => {
        const error = jest.spyOn(console, 'error').mockImplementation(() => {})
        const c = controller({ popup: null })
        global.requestAnimationFrame = fn => { fn(); return 1 }
        openTopicListPopup(c, clickEvent())
        expect(c.element.querySelector('input').placeholder).toBe('Search topics...')
        expect(error).toHaveBeenCalledWith('topic-list controller not found after creation')
        error.mockRestore()
    })

    test('reopens an existing closed popup and closes an open one', () => {
        const closed = popupController(false)
        const c = controller({ popup: closed })
        const modal = document.createElement('div')
        modal.id = 'topic-list-modal'
        c.element.appendChild(modal)

        openTopicListPopup(c, clickEvent())
        expect(closed.openForTopics).toHaveBeenCalled()

        const open = popupController(true)
        c.application.getControllerForElementAndIdentifier.mockReturnValue(open)
        openTopicListPopup(c, clickEvent())
        expect(open.close).toHaveBeenCalled()
        expect(c.topicListButtonTarget.getAttribute('aria-expanded')).toBe('false')

        c.application.getControllerForElementAndIdentifier.mockReturnValue(null)
        openTopicListPopup(c, clickEvent())
        expect(c.element.querySelectorAll('#topic-list-modal').length).toBe(1)
    })
})

describe('refreshOpenTopicListPopup', () => {
    test('pushes fresh data only into an open popup', () => {
        const open = popupController(true)
        const c = controller({ popup: open })
        refreshOpenTopicListPopup(c)
        expect(open.updateTopics).not.toHaveBeenCalled()

        const modal = document.createElement('div')
        modal.id = 'topic-list-modal'
        c.element.appendChild(modal)
        refreshOpenTopicListPopup(c)
        expect(open.updateTopics).toHaveBeenCalledWith(topicListData(c))

        const closed = popupController(false)
        c.application.getControllerForElementAndIdentifier.mockReturnValue(closed)
        refreshOpenTopicListPopup(c)
        expect(closed.updateTopics).not.toHaveBeenCalled()
    })
})

describe('prepareTopicListToggle', () => {
    test('tells the guard whether the popup was open at pointerdown', () => {
        const c = controller({ popup: popupController(true) })
        const event = {}
        prepareTopicListToggle(c, event)
        expect(c.topicListToggleGuard.prepare).toHaveBeenLastCalledWith(event, false)

        const modal = document.createElement('div')
        modal.id = 'topic-list-modal'
        c.element.appendChild(modal)
        prepareTopicListToggle(c, event)
        expect(c.topicListToggleGuard.prepare).toHaveBeenLastCalledWith(event, true)
    })
})
