/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'
import { Application } from '@hotwired/stimulus'
import EntityListController from '../entity_list_controller'

describe('EntityListController', () => {
    let application, controller

    const mount = () => {
        document.body.innerHTML = `
          <div id="entity-list-modal" class="common-popup" data-controller="entity-list" data-close-label="Close">
            <button data-entity-list-target="close">×</button>
            <input data-entity-list-target="input" placeholder="Search entities...">
            <ul class="common-popup-list" data-popup-list data-entity-list-target="list"></ul>
          </div>
        `
        application = Application.start()
        application.register('entity-list', EntityListController)
        return new Promise((resolve) => setTimeout(resolve, 0)).then(() => {
            controller = application.getControllerForElementAndIdentifier(
                document.getElementById('entity-list-modal'), 'entity-list'
            )
        })
    }

    const RECT = { top: 0, left: 0, bottom: 0, right: 0, width: 0, height: 0 }
    const ITEMS = [
        { id: 'self', label: 'This creative', iconKey: 'pin' },
        { id: 1, label: 'Alpha', iconKey: 'context' },
        { id: 2, label: 'Beta', iconKey: 'context', muted: true, badge: 'Inherited' }
    ]

    const items = () => Array.from(document.querySelectorAll('#entity-list-modal li.common-popup-item'))

    beforeEach(() => {
        global.requestAnimationFrame = (fn) => { fn(); return 0 }
        return mount()
    })

    afterEach(() => {
        document.body.innerHTML = ''
        application.stop()
        jest.clearAllMocks()
    })

    test('renders the items it is given, in order', () => {
        controller.openForItems(ITEMS, RECT, () => {})
        expect(items().map((li) => li.textContent.trim())).toEqual([
            'This creative', 'Alpha', 'BetaInherited'
        ])
    })

    test('exposes combobox, listbox, option, and active-row semantics', () => {
        controller.openForItems(ITEMS.map((item, index) => ({ ...item, selected: index === 1 })), RECT, () => {})
        const rows = items()

        expect(controller.inputTarget.getAttribute('role')).toBe('combobox')
        expect(controller.inputTarget.getAttribute('aria-label')).toBe('Search entities...')
        expect(controller.inputTarget.getAttribute('aria-expanded')).toBe('true')
        expect(controller.inputTarget.getAttribute('aria-controls')).toBe(controller.listTarget.id)
        expect(controller.listTarget.getAttribute('role')).toBe('listbox')
        expect(controller.listTarget.getAttribute('aria-multiselectable')).toBe('true')
        expect(rows.every((row) => row.getAttribute('role') === 'option')).toBe(true)
        expect(controller.inputTarget.getAttribute('aria-activedescendant')).toBe(rows[0].id)
        expect(rows.map((row) => row.getAttribute('aria-selected'))).toEqual(['false', 'true', 'false'])

        controller.handleInputKeydown({ key: 'ArrowDown', preventDefault: jest.fn() })

        expect(controller.inputTarget.getAttribute('aria-activedescendant')).toBe(rows[1].id)
        expect(rows.map((row) => row.getAttribute('aria-selected'))).toEqual(['false', 'true', 'false'])
    })

    test('removes multiselect semantics when items do not expose selection state', () => {
        controller.openForItems([{ id: 1, label: 'Alpha', selected: true }], RECT, () => {})
        controller.updateItems(ITEMS)

        expect(controller.listTarget.hasAttribute('aria-multiselectable')).toBe(false)
    })

    test('uses stable option ids across filtering', () => {
        controller.openForItems(ITEMS, RECT, () => {})
        const alphaId = items()[1].id
        controller.inputTarget.value = 'alpha'
        controller._onInput()

        expect(items()[0].id).toBe(alphaId)
    })

    test('labels the close button and clears expanded state on close', () => {
        expect(controller.closeTarget.getAttribute('aria-label')).toBe('Close')
        controller.openForItems(ITEMS, RECT, () => {})

        controller.close()

        expect(controller.inputTarget.getAttribute('aria-expanded')).toBe('false')
        expect(controller.inputTarget.hasAttribute('aria-activedescendant')).toBe(false)
    })

    test('marks muted items with the distinguishing class', () => {
        controller.openForItems(ITEMS, RECT, () => {})
        expect(items()[1].querySelector('.entity-list-item--muted')).toBeNull()
        expect(items()[2].querySelector('.entity-list-item--muted')).not.toBeNull()
    })

    test('exposes localized item status text to assistive technology', () => {
        controller.openForItems([{ id: 1, label: 'Ada', muted: true, statusLabel: 'Offline' }], RECT, () => {})

        expect(items()[0].querySelector('.entity-list-item-status').textContent).toBe('Offline')
    })

    test('marks non-actionable options disabled and does not select them', () => {
        const cb = jest.fn()
        controller.openForItems([{ id: 1, label: 'Read only', actionable: false }], RECT, cb)

        expect(items()[0].getAttribute('aria-disabled')).toBe('true')
        controller.select(controller.popup.items[0])
        expect(cb).not.toHaveBeenCalled()
        expect(controller.popup.isOpen()).toBe(true)
    })

    test('renders an avatar when the item carries one', () => {
        controller.openForItems([{ id: 9, label: 'Ada', avatarUrl: '/avatars/9.png' }], RECT, () => {})
        expect(items()[0].querySelector('.entity-list-item-avatar').getAttribute('src')).toBe('/avatars/9.png')
    })

    test('filters by label substring', () => {
        const reposition = jest.spyOn(controller.popup, 'reposition')
        controller.openForItems(ITEMS, RECT, () => {})
        controller.inputTarget.value = 'alp'
        controller._onInput()
        expect(items().map((li) => li.textContent.trim())).toEqual(['Alpha'])

        controller.inputTarget.value = 'nothing'
        controller._onInput()
        expect(items()).toHaveLength(0)
        expect(reposition).toHaveBeenCalled()
    })

    test('updateItems keeps the current search and the active row', () => {
        controller.openForItems(ITEMS, RECT, () => {})
        controller.popup.setActiveIndex(1)

        controller.updateItems([...ITEMS, { id: 3, label: 'Gamma' }])

        expect(controller.inputTarget.value).toBe('')
        expect(controller.popup.activeIndex).toBe(1)
        expect(items()).toHaveLength(4)
    })

    test('escapes labels, badges and avatar urls', () => {
        controller.openForItems([{
            id: 1,
            label: '<img src=x onerror=alert(1)>',
            badge: '<b>bad</b>',
            avatarUrl: '" onerror="alert(1)'
        }], RECT, () => {})

        expect(controller.listTarget.querySelectorAll('img')).toHaveLength(1) // only the avatar
        expect(controller.listTarget.querySelector('b')).toBeNull()
        expect(controller.listTarget.textContent).toContain('<img src=x onerror=alert(1)>')
        expect(controller.listTarget.querySelector('img').getAttribute('onerror')).toBeNull()
    })

    test('a rule context renders ⚡ as its icon', () => {
        controller.openForItems([{ id: 1, label: 'Automation', iconKey: 'rule' }], RECT, () => {})
        expect(controller.listTarget.querySelector('.entity-list-item-icon-rule').textContent).toBe('\u26A1')
        expect(controller.listTarget.querySelector('svg')).toBeNull()
    })

    test('unknown icon keys render nothing rather than raw markup', () => {
        controller.openForItems([{ id: 1, label: 'Alpha', iconKey: '<script>x</script>' }], RECT, () => {})
        expect(controller.listTarget.querySelector('svg')).toBeNull()
        expect(controller.listTarget.querySelector('script')).toBeNull()
    })

    test('select invokes the callback and closes by default', () => {
        const cb = jest.fn()
        controller.openForItems(ITEMS, RECT, cb)
        controller.select(ITEMS[1])
        expect(cb).toHaveBeenCalledWith(ITEMS[1])
        expect(controller.popup.isOpen()).toBe(false)
    })

    test('select keeps the popup open when the callback returns true', () => {
        const cb = jest.fn(() => true)
        controller.openForItems(ITEMS, RECT, cb)
        controller.select(ITEMS[1])
        expect(cb).toHaveBeenCalled()
        expect(controller.popup.isOpen()).toBe(true)
    })

    test('Enter selects the active row', () => {
        const cb = jest.fn()
        controller.openForItems(ITEMS, RECT, cb)
        controller.popup.setActiveIndex(2)
        controller.handleInputKeydown({ key: 'Enter', preventDefault: jest.fn() })
        expect(cb).toHaveBeenCalledWith(expect.objectContaining({ id: 2 }))
    })

    test('Escape closes the popup', () => {
        controller.openForItems(ITEMS, RECT, () => {})
        controller.handleInputKeydown({ key: 'Escape', preventDefault: jest.fn() })
        expect(controller.popup.isOpen()).toBe(false)
    })

    test('Escape closes the popup when filtering leaves no items', () => {
	controller.openForItems(ITEMS, RECT, () => {})
	controller.inputTarget.value = 'nothing'
	controller._onInput()

	controller.handleInputKeydown({ key: 'Escape', preventDefault: jest.fn() })

	expect(controller.popup.items).toEqual([])
	expect(controller.popup.isOpen()).toBe(false)
    })

    describe('remove button', () => {
        const REMOVABLE = [
            { id: 1, label: 'Alpha', selected: true },
            { id: 2, label: 'Beta "quoted"', selected: true, removeLabel: 'Remove "context"' }
        ]
        const removeButtons = () => Array.from(document.querySelectorAll('#entity-list-modal .entity-list-item-remove'))

        test('sits before the open link so the link keeps the last column', () => {
            controller.openForItems([
                { id: 1, label: 'Alpha', creativeId: '1', openCreativeLabel: 'Open' },
                { id: 2, label: 'Beta', creativeId: '2', openCreativeLabel: 'Open', removeLabel: 'Remove' }
            ], RECT, () => {})
            const rows = Array.from(document.querySelectorAll('#entity-list-modal li'))
            const controls = (row) => Array.from(row.children).slice(1).map((el) => el.className)

            expect(controls(rows[0])).toEqual(['entity-list-item-link'])
            expect(controls(rows[1])).toEqual(['entity-list-item-remove', 'entity-list-item-link'])
        })

        test('renders only for items that carry a remove label', () => {
            controller.openForItems(REMOVABLE, RECT, () => {})
            const [button] = removeButtons()

            expect(removeButtons().length).toBe(1)
            expect(button.closest('li').dataset.index).toBe('1')
            expect(button.type).toBe('button')
            expect(button.getAttribute('aria-label')).toBe('Remove "context"')
            expect(button.title).toBe('Remove "context"')
        })

        test('keeps the option role on the row content, not on the row holding the button', () => {
            controller.openForItems(REMOVABLE, RECT, () => {})
            const [plain, withButton] = items()

            expect(plain.getAttribute('role')).toBe('option')
            expect(withButton.getAttribute('role')).toBe('presentation')
            expect(withButton.firstElementChild.getAttribute('role')).toBe('option')
            expect(withButton.firstElementChild.getAttribute('aria-selected')).toBe('true')
        })

        test('pressing it reports the item without selecting the row or closing', () => {
            const select = jest.fn()
            const remove = jest.fn()
            controller.openForItems(REMOVABLE, RECT, { onSelect: select, onRemove: remove })
            const mousedown = new MouseEvent('mousedown', { bubbles: true, cancelable: true })

            removeButtons()[0].dispatchEvent(mousedown)
            removeButtons()[0].click()

            expect(remove).toHaveBeenCalledWith(REMOVABLE[1])
            expect(select).not.toHaveBeenCalled()
            expect(mousedown.defaultPrevented).toBe(false)
            expect(controller.popup.isOpen()).toBe(true)
        })

        test('a tap on it does not select the row', () => {
            const select = jest.fn()
            controller.openForItems(REMOVABLE, RECT, { onSelect: select, onRemove: jest.fn() })
            const touch = (type) => {
                const event = new Event(type, { bubbles: true, cancelable: true })
                event.touches = event.changedTouches = [{ clientY: 5 }]
                return event
            }

            removeButtons()[0].dispatchEvent(touch('touchstart'))
            removeButtons()[0].dispatchEvent(touch('touchend'))

            expect(select).not.toHaveBeenCalled()
        })

        test('row clicks elsewhere never reach the remove callback', () => {
            const remove = jest.fn()
            controller.openForItems(REMOVABLE, RECT, { onSelect: () => true, onRemove: remove })

            items()[1].firstElementChild.click()

            expect(remove).not.toHaveBeenCalled()
        })

        test('is inert without a remove callback, after close, and for a stale row', () => {
            const remove = jest.fn()
            controller.openForItems(REMOVABLE, RECT)
            expect(() => removeButtons()[0].click()).not.toThrow()

            controller.openForItems(REMOVABLE, RECT, { onRemove: remove })
            const [button] = removeButtons()
            controller.popup.items = [REMOVABLE[0]]
            button.click()
            controller.close()
            button.click()

            expect(remove).not.toHaveBeenCalled()
            expect(controller.onRemoveCallback).toBeNull()
        })

        test('Tab moves on to the button instead of closing the popup', () => {
            controller.openForItems(REMOVABLE, RECT, () => {})

            controller.handleInputKeydown({ key: 'Tab', preventDefault: jest.fn() })

            expect(controller.popup.isOpen()).toBe(true)
        })

        test('disconnect stops listening for remove clicks', () => {
            const remove = jest.fn()
            controller.openForItems(REMOVABLE, RECT, { onRemove: remove })
            const [button] = removeButtons()
            controller.disconnect()
            controller.onRemoveCallback = remove

            button.click()

            expect(remove).not.toHaveBeenCalled()
            controller.connect()
        })
    })

    test('Tab closes without selecting or preventing focus traversal', () => {
        const cb = jest.fn()
        const preventDefault = jest.fn()
        controller.openForItems(ITEMS, RECT, cb)

        controller.handleInputKeydown({ key: 'Tab', preventDefault })

        expect(cb).not.toHaveBeenCalled()
        expect(preventDefault).not.toHaveBeenCalled()
        expect(controller.popup.isOpen()).toBe(false)
    })

    describe('search-box focus', () => {
        const originalInnerWidth = window.innerWidth
        const setViewportWidth = (value) =>
            Object.defineProperty(window, 'innerWidth', { value, configurable: true })

        afterEach(() => setViewportWidth(originalInnerWidth))

        test('focuses the search box on desktop widths', () => {
            setViewportWidth(1024)
            controller.openForItems(ITEMS, RECT, () => {})
            expect(document.activeElement).toBe(controller.inputTarget)
        })

        test('focuses the close button instead of the search box on mobile widths', () => {
            setViewportWidth(390)
            const chatInput = document.createElement('textarea')
            document.body.appendChild(chatInput)
            chatInput.focus()

            controller.openForItems(ITEMS, RECT, () => {})

            expect(document.activeElement).toBe(controller.closeTarget)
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

    test('refresh falls back to first row when the active item disappears', () => {
        controller.updateItems([{ id: 1, label: 'One' }, { id: 2, label: 'Two' }])
        controller.popup.setActiveIndex(1)
        controller.updateItems([{ id: 1, label: 'One' }])
        expect(controller.popup.activeIndex).toBe(0)
    })

})
