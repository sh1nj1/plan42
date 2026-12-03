/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'
import { Application } from '@hotwired/stimulus'
import TopicListController from '../topic_list_controller'

describe('TopicListController', () => {
    let application, controller

    const mount = () => {
        document.body.innerHTML = `
          <div id="topic-list-modal" class="common-popup" data-controller="topic-list">
            <button data-topic-list-target="close">×</button>
            <input data-topic-list-target="input">
            <ul class="common-popup-list" data-popup-list data-topic-list-target="list"></ul>
          </div>
        `
        application = Application.start()
        application.register('topic-list', TopicListController)
        return new Promise((resolve) => setTimeout(resolve, 0)).then(() => {
            controller = application.getControllerForElementAndIdentifier(
                document.getElementById('topic-list-modal'), 'topic-list'
            )
        })
    }

    const RECT = { top: 0, left: 0, bottom: 0, right: 0, width: 0, height: 0 }
    const DATA = {
        topics: [{ id: 1, name: 'Main' }, { id: 2, name: 'Alpha' }],
        archivedTopics: [{ id: 3, name: 'Zeta' }],
        mainTopicId: '1',
        allMessagesLabel: 'All Messages'
    }

    const items = () => Array.from(document.querySelectorAll('#topic-list-modal li.common-popup-item'))

    beforeEach(() => {
        global.requestAnimationFrame = (fn) => { fn(); return 0 }
        return mount()
    })

    afterEach(() => {
        document.body.innerHTML = ''
        application.stop()
        jest.clearAllMocks()
    })

    test('builds items in bar order: main, others, All Messages, archived', () => {
        controller.openForTopics(DATA, RECT, () => {})
        const labels = items().map((li) => li.textContent.trim())
        expect(labels).toEqual(['#Main', '#Alpha', '📋 All Messages', '#Zeta'])
    })

    test('a topic whose loop is in progress lists with ⚡ but still matches "#" searches', () => {
        controller.openForTopics({
            ...DATA,
            topics: [{ id: 1, name: 'Main' }, { id: 2, name: 'Alpha', loop: { state: 'running', source: 'rule' } }]
        }, RECT, () => {})
        expect(items().map((li) => li.textContent.trim())).toEqual(['#Main', '⚡Alpha', '📋 All Messages', '#Zeta'])
        expect(items()[1].querySelector('.topic-loop-marker').title).toBe('running')

        controller.inputTarget.value = '#alp'
        controller._onInput()
        expect(items().map((li) => li.textContent.trim())).toEqual(['⚡Alpha'])
    })

    test('marks archived items with the distinguishing class', () => {
        controller.openForTopics(DATA, RECT, () => {})
        const archived = items().filter((li) => li.querySelector('.topic-list-item--archived'))
        expect(archived).toHaveLength(1)
        expect(archived[0].textContent).toContain('#Zeta')
    })

    test('renders unread badges for active and archived topics, but not zero counts', () => {
        controller.openForTopics({
            ...DATA,
            topics: [
                { id: 1, name: 'Main', unread_count: 2 },
                { id: 2, name: 'Alpha', unread_count: 0 }
            ],
            archivedTopics: [{ id: 3, name: 'Zeta', unread_count: 4 }]
        }, RECT, () => {})

        expect(items()[0].querySelector('.topic-unread-badge').textContent).toBe('2')
        expect(items()[1].querySelector('.topic-unread-badge')).toBeNull()
        expect(items()[2].querySelector('.topic-unread-badge')).toBeNull()
        expect(items()[3].querySelector('.topic-unread-badge').textContent).toBe('4')
    })

    test('filters by label substring and adds NO create option', () => {
        controller.openForTopics(DATA, RECT, () => {})
        controller.inputTarget.value = 'alpha'
        controller._onInput()
        const labels = items().map((li) => li.textContent.trim())
        expect(labels).toEqual(['#Alpha'])

        controller.inputTarget.value = 'brandnew'
        controller._onInput()
        expect(items()).toHaveLength(0) // no "create and move" pseudo-item
    })

    test('does not include unread counts in topic search', () => {
        controller.openForTopics({
            ...DATA,
            topics: [{ id: 1, name: 'Main', unread_count: 42 }],
            archivedTopics: []
        }, RECT, () => {})
        controller.inputTarget.value = '42'
        controller._onInput()

        expect(items()).toHaveLength(0)
    })

    test('refreshes unread counts without clearing the current search', () => {
        controller.openForTopics(DATA, RECT, () => {})
        controller.inputTarget.value = 'alpha'
        controller._onInput()

        controller.updateTopics({
            ...DATA,
            topics: [{ id: 1, name: 'Main' }, { id: 2, name: 'Alpha', unread_count: 3 }]
        })

        expect(controller.inputTarget.value).toBe('alpha')
        expect(items()).toHaveLength(1)
        expect(items()[0].querySelector('.topic-unread-badge').textContent).toBe('3')
    })

    test('preserves the active topic across unread count refreshes', () => {
        const onSelect = jest.fn()
        controller.openForTopics(DATA, RECT, onSelect)
        controller.popup.setActiveIndex(1)

        controller.updateTopics({
            ...DATA,
            topics: [{ id: 1, name: 'Main' }, { id: 2, name: 'Alpha', unread_count: 3 }]
        })

        expect(controller.popup.activeIndex).toBe(1)
        expect(items()[1].classList).toContain('active')
        controller.handleInputKeydown({ key: 'Enter', preventDefault: jest.fn() })

        expect(onSelect).toHaveBeenCalledWith(expect.objectContaining({ id: 2 }))
    })

    test('escapes topic labels and rejects non-numeric unread counts', () => {
        controller.openForTopics({
            ...DATA,
            topics: [{ id: 1, name: '<img src=x onerror=alert(1)>', unread_count: '<img src=x>' }],
            archivedTopics: []
        }, RECT, () => {})

        expect(controller.listTarget.querySelector('img')).toBeNull()
        expect(controller.listTarget.textContent).toContain('#<img src=x onerror=alert(1)>')
        expect(controller.listTarget.querySelector('.topic-unread-badge')).toBeNull()
    })

    test('select invokes the callback with the item and closes', () => {
        const cb = jest.fn()
        controller.openForTopics(DATA, RECT, cb)
        const item = { id: 2, label: '#Alpha', archived: false }
        controller.select(item)
        expect(cb).toHaveBeenCalledWith(item)
        expect(controller.popup.isOpen()).toBe(false)
    })

    describe('search-box focus', () => {
        const originalInnerWidth = window.innerWidth
        const setViewportWidth = (value) =>
            Object.defineProperty(window, 'innerWidth', { value, configurable: true })

        afterEach(() => setViewportWidth(originalInnerWidth))

        test('focuses the search box on desktop widths', () => {
            setViewportWidth(1024)
            controller.openForTopics(DATA, RECT, () => {})
            expect(document.activeElement).toBe(controller.inputTarget)
        })

        test('does not focus the search box on mobile widths', () => {
            setViewportWidth(390)
            controller.openForTopics(DATA, RECT, () => {})
            expect(document.activeElement).not.toBe(controller.inputTarget)
        })

        test('blurs the previously focused element on mobile so the keyboard closes', () => {
            setViewportWidth(390)
            const chatInput = document.createElement('textarea')
            document.body.appendChild(chatInput)
            chatInput.focus()
            expect(document.activeElement).toBe(chatInput)

            controller.openForTopics(DATA, RECT, () => {})

            expect(document.activeElement).toBe(document.body)
        })

        test('tolerates a mobile open with nothing focused', () => {
            setViewportWidth(390)
            expect(document.activeElement).toBe(document.body)
            expect(() => controller.openForTopics(DATA, RECT, () => {})).not.toThrow()
            expect(document.activeElement).toBe(document.body)
        })
    })
    test('reconnect removes old input, keyboard and close listeners', () => {
        controller.disconnect()
        controller.connect()
        const input = jest.spyOn(controller, 'setItems')
        controller.inputTarget.dispatchEvent(new Event('input'))
        expect(input).toHaveBeenCalledTimes(1)
        const key = jest.spyOn(controller, 'handleKey')
        controller.inputTarget.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowDown' }))
        expect(key).toHaveBeenCalledTimes(1)
        const close = jest.spyOn(controller, 'close')
        controller.closeTarget.click()
        expect(close).toHaveBeenCalledTimes(1)
    })

})
