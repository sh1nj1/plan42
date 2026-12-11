/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'
import { Application } from '@hotwired/stimulus'
import ContextsController from '../contexts_controller'
import EntityListController from '../../entity_list_controller'

describe('CommentsContextsController — pinned add/list buttons', () => {
    let application, controller

    beforeEach(async () => {
        global.requestAnimationFrame = (fn) => { fn(); return 0 }
        global.fetch = jest.fn(() => Promise.resolve({ ok: true, json: () => Promise.resolve({}) }))

        document.body.innerHTML = `
          <div id="comments-popup" data-controller="comments--contexts"
               data-creative-id="42"
               data-close-label="Close"
               data-context-open-creative-text="Open creative in a new tab"
               data-context-enabled-text="Enabled"
               data-context-disabled-text="Disabled"
               data-context-search-placeholder-text="Search contexts...">
            <h3 id="comments-popup-title">Current creative</h3>
            <button data-comments--contexts-target="toggleButton"></button>
            <div class="comment-contexts-bar" data-comments--contexts-target="bar" style="display:none;">
              <div data-comments--contexts-target="list" class="comment-contexts-list"
                   data-inherited-label="Inherited from parent"></div>
              <button data-comments--contexts-target="addButton" class="add-context-btn" style="display:none;">+</button>
              <button data-comments--contexts-target="listButton" class="bar-list-btn" aria-expanded="false"></button>
            </div>
          </div>
        `
        application = Application.start()
        application.register('comments--contexts', ContextsController)
        application.register('entity-list', EntityListController)
        await new Promise((resolve) => setTimeout(resolve, 0))
        controller = application.getControllerForElementAndIdentifier(
            document.getElementById('comments-popup'), 'comments--contexts'
        )
    })

    afterEach(() => {
        document.body.innerHTML = ''
        application.stop()
        jest.restoreAllMocks()
    })

    const anchorEvent = () => ({ currentTarget: controller.listButtonTarget })

    test('renders no add button inside the scrolling chip list', () => {
        controller.canManage = true
        controller.contexts = []
        controller.renderContexts()

        expect(controller.listTarget.querySelector('.add-context-btn')).toBeNull()
    })

    test('shows the pinned add button only when the user can manage contexts', () => {
        controller.canManage = true
        controller.renderContexts()
        expect(controller.addButtonTarget.style.display).toBe('')

        controller.canManage = false
        controller.renderContexts()
        expect(controller.addButtonTarget.style.display).toBe('none')
    })

    test('toggling visibility hides the whole bar, not just the chip list', () => {
        controller.toggleVisibility()
        expect(controller.barTarget.style.display).toBe('')
        expect(controller.listTarget.style.display).toBe('')

        controller.toggleVisibility()
        expect(controller.barTarget.style.display).toBe('none')
    })

    test('anchors the link-creative modal to the pinned add button', () => {
        const open = jest.fn()
        window.Stimulus = { getControllerForElementAndIdentifier: () => ({ open }) }
        document.body.insertAdjacentHTML('beforeend', '<div data-controller="link-creative"></div>')

        controller.addContext()

        expect(open).toHaveBeenCalled()
        delete window.Stimulus
    })

    test('renders system contexts with a badge and without a remove button', async () => {
        controller.listTarget.dataset.systemContextLabel = '시스템'
        controller.canManage = true
        controller.contexts = [
            { id: 5, description: 'PDD template', system: true, order_locked: true },
            { id: 6, description: 'Notes' }
        ]
        controller.renderContexts()

        const system = controller.listTarget.querySelector('[data-context-id="5"]')
        expect(system.classList.contains('context-system')).toBe(true)
        expect(system.querySelector('.context-system-badge').textContent).toBe('시스템')
        expect(system.querySelector('.delete-context-btn')).toBeNull()
        expect(system.title).toBe('시스템')
        expect(controller.listTarget.querySelector('[data-context-id="6"] .delete-context-btn')).not.toBeNull()
        expect(controller.contextListItems()[1].badge).toBe('시스템')
        expect(controller._ownContextIds()).toEqual([6])

        controller._updateContextIds = jest.fn()
        await controller.removeContext({ stopPropagation() {}, currentTarget: { dataset: { contextId: '5' } } })
        expect(controller._updateContextIds).not.toHaveBeenCalled()
    })

    describe('removing a system context', () => {
        const removalEvent = (contextId = '5') => ({ stopPropagation: jest.fn(), currentTarget: { dataset: { contextId, system: 'true' } } })
        const answer = async (selector) => {
            await Promise.resolve()
            document.querySelector(`[role="alertdialog"] ${selector}`).click()
        }

        beforeEach(() => {
            controller.listTarget.dataset.removeSystemContextLabel = 'Remove system context'
            controller.listTarget.dataset.removeSystemContextConfirm = 'Remove this system context?'
            controller.element.dataset.contextUpdateErrorText = 'Could not update contexts.'
            controller.canManage = false
            controller.contexts = [
                { id: 5, description: 'PDD template', system: true, removable: true },
                { id: 7, description: 'Inherited template', system: true, inherited: true, removable: false }
            ]
            controller.renderContexts()
            controller.loadContexts = jest.fn(() => Promise.resolve(true))
        })

        test('writers get a remove button only on removable system contexts', () => {
            const button = controller.listTarget.querySelector('[data-context-id="5"] .delete-context-btn')
            expect(button.dataset.system).toBe('true')
            expect(button.title).toBe('Remove system context')
            expect(controller.listTarget.querySelector('[data-context-id="7"] .delete-context-btn')).toBeNull()

            delete controller.listTarget.dataset.removeSystemContextLabel
            controller.renderContexts()
            expect(controller.listTarget.querySelector('[data-context-id="5"] .delete-context-btn').title).toBe('')
        })

        test('deletes after confirmation and reloads the list', async () => {
            const changed = jest.fn()
            controller.element.addEventListener('comments--contexts:changed', changed)
            const event = removalEvent()

            const removal = controller.removeContext(event)
            expect(document.querySelector('[role="alertdialog"]').textContent).toContain('Remove this system context?')
            await answer('.modal-dialog-btn-danger')
            await removal

            expect(event.stopPropagation).toHaveBeenCalled()
            expect(global.fetch).toHaveBeenCalledWith('/creatives/42/system_contexts/5', expect.objectContaining({ method: 'DELETE' }))
            expect(changed).toHaveBeenCalled()
            expect(controller.loadContexts).toHaveBeenCalled()
        })

        test('does nothing when cancelled or without a context id', async () => {
            const removal = controller.removeContext(removalEvent())
            await answer('.modal-dialog-btn-secondary')
            await removal
            controller.element.dataset.creativeId = ''
            await controller.removeContext(removalEvent())

            expect(global.fetch).not.toHaveBeenCalled()
            expect(document.querySelector('[role="alertdialog"]')).toBeNull()
        })

        test.each([
            ['a rejected request', () => Promise.resolve({ ok: false })],
            ['a network error', () => Promise.reject(new Error('offline'))]
        ])('reports %s without reloading', async (_name, response) => {
            jest.spyOn(console, 'error').mockImplementation(() => {})
            global.fetch = jest.fn(response)

            const removal = controller.removeContext(removalEvent())
            await answer('.modal-dialog-btn-danger')
            await removal

            expect(document.querySelector('[role="alertdialog"]').textContent).toContain('Could not update contexts.')
            expect(controller.loadContexts).not.toHaveBeenCalled()
            document.querySelector('[role="alertdialog"] button').click()
        })

        test('ignores the result once another creative is shown', async () => {
            const removal = controller.removeContext(removalEvent())
            await answer('.modal-dialog-btn-danger')
            controller.element.dataset.creativeId = '43'
            await removal

            expect(controller.loadContexts).not.toHaveBeenCalled()
            expect(document.querySelector('[role="alertdialog"]')).toBeNull()
        })
    })

    test('builds list items: self first, then contexts with disabled/inherited state', () => {
        controller._selfContextDisabled = true
        controller.contexts = [
            { id: 1, description: 'Alpha', disabled: false, inherited: false },
            { id: 2, description: 'Beta', disabled: true, inherited: true }
        ]

        expect(controller.contextListItems()).toEqual([
            {
                id: 'self', creativeId: '42', openCreativeLabel: 'Open creative in a new tab', label: 'Current creative', iconKey: 'pin', muted: true,
                selected: false, actionable: false, statusLabel: 'Disabled'
            },
            {
                id: 1, creativeId: 1, openCreativeLabel: 'Open creative in a new tab', label: 'Alpha', iconKey: 'context', muted: false,
                selected: true, actionable: false, statusLabel: 'Enabled', badge: null,
                systemRemoval: false, removeLabel: null
            },
            {
                id: 2, creativeId: 2, openCreativeLabel: 'Open creative in a new tab', label: 'Beta', iconKey: 'context', muted: true,
                selected: false, actionable: false, statusLabel: 'Disabled', badge: 'Inherited from parent',
                systemRemoval: false, removeLabel: null
            }
        ])
    })

    describe('remove button in the context list popup', () => {
        const removeLabels = () => controller.contextListItems().map(item => item.removeLabel)

        beforeEach(() => {
            controller.contexts = [
                { id: 1, description: 'Own' },
                { id: 2, description: 'Inherited', inherited: true },
                { id: 5, description: 'PDD template', system: true, removable: true },
                { id: 7, description: 'Inherited template', system: true, inherited: true, removable: false }
            ]
        })

        test('offers removal on the same contexts as the chip bar', () => {
            controller.listTarget.dataset.removeContextLabel = '컨텍스트 빼기'
            controller.listTarget.dataset.removeSystemContextLabel = '시스템 컨텍스트 빼기'

            controller.canManage = true
            expect(removeLabels()).toEqual([undefined, '컨텍스트 빼기', null, '시스템 컨텍스트 빼기', null])
            expect(controller.contextListItems().map(item => item.systemRemoval)).toEqual([undefined, false, false, true, false])

            // A writer cannot manage contexts but may still remove a removable system one.
            controller.canManage = false
            expect(removeLabels()).toEqual([undefined, null, null, '시스템 컨텍스트 빼기', null])
        })

        test('falls back to a default label when the list carries none', () => {
            controller.canManage = true
            expect(removeLabels()).toEqual([undefined, 'Remove context', null, 'Remove context', null])
        })

        test('the popup remove callback removes that context', () => {
            const modal = document.createElement('div')
            modal.id = 'context-list-modal'
            controller.element.appendChild(modal)
            const popup = { popup: { isOpen: () => false }, openForItems: jest.fn() }
            jest.spyOn(controller.application, 'getControllerForElementAndIdentifier').mockReturnValue(popup)
            const remove = jest.spyOn(controller, 'removeContextById').mockReturnValue(Promise.resolve())

            controller.openContextListPopup(anchorEvent())
            popup.openForItems.mock.calls[0][2].onRemove({ id: 5, systemRemoval: true })

            expect(remove).toHaveBeenCalledWith(5, true)
        })

        test('clicking a row remove button drops an own context without toggling it', async () => {
            controller.canManage = true
            controller.renderContexts()
            controller._updateContextIds = jest.fn(() => Promise.resolve(true))
            controller.loadContexts = jest.fn(() => Promise.resolve(true))
            const toggle = jest.spyOn(controller, 'toggleContextById')
            // Let Stimulus connect the freshly created entity-list modal before it opens.
            global.requestAnimationFrame = (fn) => setTimeout(fn, 0)
            controller.openContextListPopup(anchorEvent())
            await new Promise((resolve) => setTimeout(resolve, 10))

            const buttons = document.querySelectorAll('#context-list-modal .entity-list-item-remove')
            expect(buttons.length).toBe(2)
            buttons[0].click()
            await controller._contextMutationChain

            expect(controller._updateContextIds).toHaveBeenCalledWith([])
            expect(toggle).not.toHaveBeenCalled()
        })

        test('removing a system context from the list asks for confirmation first', async () => {
            controller.listTarget.dataset.removeSystemContextConfirm = 'Remove this system context?'
            controller._updateContextIds = jest.fn()

            const removal = controller.removeContextById(5, true)
            await Promise.resolve()
            expect(document.querySelector('[role="alertdialog"]').textContent).toContain('Remove this system context?')
            document.querySelector('[role="alertdialog"] .modal-dialog-btn-cancel, [role="alertdialog"] button:not(.modal-dialog-btn-danger)').click()
            await removal

            expect(controller._updateContextIds).not.toHaveBeenCalled()
            expect(global.fetch).not.toHaveBeenCalled()
        })
    })

    test('marks contexts that hold workflow rules with ⚡ instead of the link icon', () => {
        controller.contexts = [
            { id: 1, description: 'Automation', disabled: false, inherited: false, rule_count: 2 },
            { id: 2, description: 'Inherited rules', disabled: false, inherited: true, rule_count: 1 },
            { id: 3, description: 'Docs', disabled: false, inherited: false, rule_count: 0 }
        ]
        controller.renderContexts()

        const chip = (id) => controller.listTarget.querySelector(`.context-chip[data-context-id="${id}"]`)
        expect(chip(1).querySelector('.context-rule-icon').textContent).toBe('\u26A1')
        expect(chip(1).querySelector('svg')).toBeNull()
        expect(chip(1).title).toBe('Automation rules apply from this context')
        expect(chip(2).title).toBe('Automation rules apply from this context · Inherited from parent')
        expect(chip(3).querySelector('.context-rule-icon')).toBeNull()
        expect(chip(3).querySelector('svg')).not.toBeNull()
        expect(chip(3).title).toBe('')
        expect(controller.contextListItems().map(item => item.iconKey)).toEqual(['pin', 'rule', 'rule', 'context'])
    })

    test('preserves quotes and ampersands in context tooltips', () => {
        const label = 'Use "Review & Reply"'
        controller.listTarget.dataset.ruleContextLabel = label
        controller.contexts = [{ id: 1, description: 'Automation', rule_count: 1 }]
        controller.renderContexts()

        expect(controller.listTarget.querySelector('.context-chip[data-context-id="1"]').title).toBe(label)
    })

    test('uses the translated rule context label from the list', () => {
        controller.listTarget.dataset.ruleContextLabel = '자동화 규칙'
        controller.contexts = [{ id: 1, description: 'Automation', disabled: false, inherited: false, rule_count: 1 }]
        controller.renderContexts()

        expect(controller.listTarget.querySelector('.context-chip[data-context-id="1"]').title).toBe('자동화 규칙')
    })

    test.each([true, false])('offers creative links independently of context toggles (canManage=%s)', async (canManage) => {
        controller.canManage = canManage
        controller.contexts = [{ id: 1, description: 'Alpha', disabled: true, inherited: true }]
        const select = jest.spyOn(controller, 'selectContextListItem')
        controller.openContextListPopup(anchorEvent())
        await new Promise((resolve) => setTimeout(resolve, 0))

        controller.openContextListPopup(anchorEvent())
        const modal = document.getElementById('context-list-modal')
        const links = [...modal.querySelectorAll('a')]
        expect(links.map(link => link.getAttribute('href'))).toEqual(['/creatives/42', '/creatives/1'])
        expect(links[1].target).toBe('_blank')
        expect(links[1].getAttribute('aria-label')).toBe('Open creative in a new tab')

        const tab = new KeyboardEvent('keydown', { key: 'Tab', bubbles: true, cancelable: true })
        modal.querySelector('input').dispatchEvent(tab)
        expect(tab.defaultPrevented).toBe(false)

        const icon = links[1].firstElementChild
        const down = new MouseEvent('mousedown', { bubbles: true, cancelable: true })
        const touchStart = new Event('touchstart', { bubbles: true })
        const touchEnd = new Event('touchend', { bubbles: true, cancelable: true })
        Object.defineProperty(touchStart, 'touches', { value: [{ clientY: 10 }] })
        Object.defineProperty(touchEnd, 'changedTouches', { value: [{ clientY: 10 }] })
        icon.dispatchEvent(down)
        icon.dispatchEvent(touchStart)
        icon.dispatchEvent(touchEnd)
        links[1].addEventListener('click', event => event.preventDefault())
        icon.click()

        expect(down.defaultPrevented).toBe(false)
        expect(touchEnd.defaultPrevented).toBe(false)
        expect(select).not.toHaveBeenCalled()
        expect(controller.contexts[0].disabled).toBe(true)
    })

    test('creates the entity-list modal caged inside the chat box', () => {
        controller.contexts = []
        controller.openContextListPopup(anchorEvent())

        const modal = document.getElementById('context-list-modal')
        expect(modal).not.toBeNull()
        expect(modal.dataset.controller).toBe('entity-list')
        expect(modal.parentElement).toBe(controller.element)
        expect(modal.querySelector('[data-entity-list-target="input"]').placeholder).toBe('Search contexts...')
        expect(modal.querySelector('[data-entity-list-target="list"]')).not.toBeNull()
        expect(modal.querySelector('[data-entity-list-target="close"]')).not.toBeNull()
    })

    test('gives the popup close button the localized accessible label', async () => {
        controller.openContextListPopup(anchorEvent())
        await new Promise((resolve) => setTimeout(resolve, 0))

        expect(document.querySelector('#context-list-modal .popup-close-btn').getAttribute('aria-label')).toBe('Close')
    })

    test('toggles an open popup closed and clears the button state', () => {
        const modal = document.createElement('div')
        modal.id = 'context-list-modal'
        controller.element.appendChild(modal)
        const popup = { popup: { isOpen: () => true }, close: jest.fn() }
        jest.spyOn(controller.application, 'getControllerForElementAndIdentifier').mockReturnValue(popup)

        controller.openContextListPopup(anchorEvent())

        expect(popup.close).toHaveBeenCalled()
        expect(controller.listButtonTarget.getAttribute('aria-expanded')).toBe('false')
    })

    test('marks the button expanded while open and clears it on close', () => {
        const modal = document.createElement('div')
        modal.id = 'context-list-modal'
        controller.element.appendChild(modal)
        const popup = { popup: { isOpen: () => false }, openForItems: jest.fn() }
        jest.spyOn(controller.application, 'getControllerForElementAndIdentifier').mockReturnValue(popup)

        controller.openContextListPopup(anchorEvent())
        expect(popup.openForItems).toHaveBeenCalledWith(
            expect.any(Array), expect.any(Function), { onSelect: expect.any(Function), onRemove: expect.any(Function) }, controller.element
        )
        expect(controller.listButtonTarget.getAttribute('aria-expanded')).toBe('true')

        modal.dispatchEvent(new CustomEvent('entity-list:close', { bubbles: true }))
        expect(controller.listButtonTarget.getAttribute('aria-expanded')).toBe('false')
    })

    test('routes popup selection through the context-list handler', () => {
	const modal = document.createElement('div')
	modal.id = 'context-list-modal'
	controller.element.appendChild(modal)
	const popup = { popup: { isOpen: () => false }, openForItems: jest.fn() }
	jest.spyOn(controller.application, 'getControllerForElementAndIdentifier').mockReturnValue(popup)
	const select = jest.spyOn(controller, 'selectContextListItem').mockReturnValue(true)

	controller.openContextListPopup(anchorEvent())
	popup.openForItems.mock.calls[0][2].onSelect({ id: 'self' })

	expect(select).toHaveBeenCalledWith({ id: 'self' })
    })

    test('ignores close events from another popup sharing the entity-list controller', () => {
        controller.setContextListButtonExpanded(true)
        const other = document.createElement('div')
        other.id = 'participant-list-modal'
        controller.element.appendChild(other)

        other.dispatchEvent(new CustomEvent('entity-list:close', { bubbles: true }))

        expect(controller.listButtonTarget.getAttribute('aria-expanded')).toBe('true')
    })

    test('a pointerdown that closed the popup swallows the following click', () => {
        const modal = document.createElement('div')
        modal.id = 'context-list-modal'
        controller.element.appendChild(modal)
        const popup = { popup: { isOpen: () => true }, close: jest.fn(), openForItems: jest.fn() }
        jest.spyOn(controller.application, 'getControllerForElementAndIdentifier').mockReturnValue(popup)

        // The popup's own outside-click handler closes it on pointerdown.
        controller.prepareContextListToggle({
            isPrimary: true, button: 0, pointerId: 1, currentTarget: controller.listButtonTarget
        })
        controller.openContextListPopup(anchorEvent())

        expect(popup.openForItems).not.toHaveBeenCalled()
    })

    test('a pointerdown with no popup open lets the click through', () => {
        const modal = document.createElement('div')
        modal.id = 'context-list-modal'
        controller.element.appendChild(modal)
        const popup = { popup: { isOpen: () => false }, openForItems: jest.fn() }
        jest.spyOn(controller.application, 'getControllerForElementAndIdentifier').mockReturnValue(popup)

        controller.prepareContextListToggle({
            isPrimary: true, button: 0, pointerId: 1, currentTarget: controller.listButtonTarget
        })
        controller.openContextListPopup(anchorEvent())

        expect(popup.openForItems).toHaveBeenCalled()
    })

    test('releasing the pointer outside the button re-arms the click', () => {
        const modal = document.createElement('div')
        modal.id = 'context-list-modal'
        controller.element.appendChild(modal)
        const popup = { popup: { isOpen: () => true }, close: jest.fn(), openForItems: jest.fn() }
        jest.spyOn(controller.application, 'getControllerForElementAndIdentifier').mockReturnValue(popup)
        jest.spyOn(controller.listButtonTarget, 'getBoundingClientRect')
            .mockReturnValue({ left: 10, right: 20, top: 10, bottom: 20 })

        controller.prepareContextListToggle({
            isPrimary: true, button: 0, pointerId: 1, currentTarget: controller.listButtonTarget
        })
        controller.finishContextListToggle({
            currentTarget: controller.listButtonTarget, clientX: 99, clientY: 99, pointerId: 1
        })
        controller.openContextListPopup(anchorEvent())

        expect(popup.close).toHaveBeenCalled()
    })

    test('cancelling the gesture lets the next click through', () => {
        const modal = document.createElement('div')
        modal.id = 'context-list-modal'
        controller.element.appendChild(modal)
        const popup = { popup: { isOpen: () => true }, close: jest.fn() }
        jest.spyOn(controller.application, 'getControllerForElementAndIdentifier').mockReturnValue(popup)

        controller.prepareContextListToggle({
            isPrimary: true, button: 0, pointerId: 1, currentTarget: controller.listButtonTarget
        })
        controller.cancelContextListToggle({ pointerId: 1 })
        controller.openContextListPopup(anchorEvent())

        expect(popup.close).toHaveBeenCalled()
    })

    test('selecting a context toggles it and keeps the popup open', () => {
        controller.canManage = true
        controller.contexts = [{ id: 1, description: 'Alpha', disabled: false, inherited: false }]

        const keepOpen = controller.selectContextListItem({ id: 1 })

        expect(keepOpen).toBe(true)
        expect(controller.contexts[0].disabled).toBe(true)
    })

    test('routes chip clicks through the shared context toggle', () => {
	const target = document.createElement('span')
	const currentTarget = document.createElement('button')
	currentTarget.dataset.contextId = '1'
	const toggle = jest.spyOn(controller, 'toggleContextById')

	controller.toggleContext({ target, currentTarget })

	expect(toggle).toHaveBeenCalledWith('1')
    })

    test('selecting the self entry toggles the self context', () => {
        controller.canManage = true
        controller._selfContextDisabled = false

        expect(controller.selectContextListItem({ id: 'self' })).toBe(true)
        expect(controller.selfContextDisabled).toBe(true)
    })

    test('keeps context rows read-only when the user cannot manage contexts', () => {
        controller.canManage = false
        controller.contexts = [{ id: 1, description: 'Alpha', disabled: false, inherited: false }]
        const save = jest.spyOn(controller, '_saveDisabledState')

        expect(controller.selectContextListItem({ id: 1 })).toBe(true)
        controller.toggleSelfContext()
        controller.toggleContextById(1)

        expect(controller.contexts[0].disabled).toBe(false)
        expect(controller.selfContextDisabled).toBe(false)
        expect(save).not.toHaveBeenCalled()
        expect(controller.contextListItems().every((item) => item.actionable === false)).toBe(true)
    })

    test('passes a live list-button anchor to the popup', () => {
        const firstRect = { top: 10, left: 20, bottom: 30, right: 40 }
        const secondRect = { top: 110, left: 120, bottom: 130, right: 140 }
        const getRect = jest.spyOn(controller.listButtonTarget, 'getBoundingClientRect')
            .mockReturnValueOnce(firstRect)
            .mockReturnValue(secondRect)
        const modal = document.createElement('div')
        modal.id = 'context-list-modal'
        controller.element.appendChild(modal)
        const popup = { popup: { isOpen: () => false }, openForItems: jest.fn() }
        jest.spyOn(controller.application, 'getControllerForElementAndIdentifier').mockReturnValue(popup)

        controller.openContextListPopup(anchorEvent())
        const anchor = popup.openForItems.mock.calls[0][1]

        expect(anchor()).toBe(firstRect)
        expect(anchor()).toBe(secondRect)
        expect(getRect).toHaveBeenCalledTimes(2)
    })

    test('re-rendering refreshes an open popup so toggles are reflected', () => {
        const modal = document.createElement('div')
        modal.id = 'context-list-modal'
        controller.element.appendChild(modal)
        const popup = { popup: { isOpen: () => true }, updateItems: jest.fn() }
        jest.spyOn(controller.application, 'getControllerForElementAndIdentifier').mockReturnValue(popup)

        controller.contexts = [{ id: 1, description: 'Alpha', disabled: false, inherited: false }]
        controller.renderContexts()

        expect(popup.updateItems).toHaveBeenCalledWith(
            expect.arrayContaining([expect.objectContaining({ id: 1, label: 'Alpha' })])
        )
    })

    test('switching creatives closes stale items before loading the replacement', async () => {
        controller._activeCreativeId = '42'
        controller.contexts = [{ id: 1, description: 'Old context', disabled: false, inherited: false }]
        controller.canManage = true
        controller.renderContexts()
        controller.openContextListPopup(anchorEvent())
        await new Promise((resolve) => setTimeout(resolve, 0))
        document.getElementById('comments-popup').dataset.creativeId = '77'
        jest.spyOn(controller, 'loadContexts').mockResolvedValue()

        await controller.onPopupOpened({ creativeId: '77' })

        expect(document.getElementById('context-list-modal')).toBeNull()
        expect(controller.contexts).toEqual([])
        expect(controller.canManage).toBe(false)
        expect(controller.addButtonTarget.style.display).toBe('none')
        expect(controller.listButtonTarget.getAttribute('aria-expanded')).toBe('false')
    })

    test('preparing a creative switch clears stale contexts without starting the next load', async () => {
	controller._activeCreativeId = '42'
	controller.contexts = [{ id: 1, description: 'Old context', disabled: false, inherited: false }]
	controller.canManage = true
	controller.renderContexts()
	controller.openContextListPopup(anchorEvent())
	await new Promise((resolve) => setTimeout(resolve, 0))
	const loadContexts = jest.spyOn(controller, 'loadContexts')

	controller.onChatWillOpen({ creativeId: '77' })

	expect(controller._activeCreativeId).toBe('77')
	expect(document.getElementById('context-list-modal')).toBeNull()
	expect(controller.contexts).toEqual([])
	expect(controller.canManage).toBe(false)
	expect(loadContexts).not.toHaveBeenCalled()
    })

    test('closing the chat clears context state and invalidates pending loads', () => {
        controller._activeCreativeId = '42'
        controller.contexts = [{ id: 1, description: 'Old context' }]
	controller.listVisible = true
	controller._updateListVisibility()
        const loadVersion = controller._contextLoadVersion

        controller.onPopupClosed()

        expect(controller._activeCreativeId).toBeNull()
        expect(controller.contexts).toEqual([])
	expect(controller.listVisible).toBe(false)
	expect(controller.barTarget.style.display).toBe('none')
	expect(controller.toggleButtonTarget.style.display).toBe('none')
        expect(controller._contextLoadVersion).toBeGreaterThan(loadVersion)
    })

    test('shows the context toggle again after the next creative contexts load', async () => {
	controller.onPopupClosed()
	global.fetch.mockResolvedValueOnce({
	    ok: true,
	    json: async () => ({ contexts: [], can_manage: false })
	})

	await controller.onPopupOpened({ creativeId: '42' })

	expect(controller.toggleButtonTarget.style.display).toBe('')
    })

    test('disconnecting invalidates pending loads and closes the list popup', () => {
        const close = jest.spyOn(controller, '_closeContextListPopup')
        const loadVersion = controller._contextLoadVersion

        controller.disconnect()

        expect(controller._contextLoadVersion).toBe(loadVersion + 1)
        expect(close).toHaveBeenCalled()
    })

    test('ignores a contexts response from the creative that was left', async () => {
        let resolveOld
        let resolveCurrent
        global.fetch
            .mockImplementationOnce(() => new Promise((resolve) => { resolveOld = resolve }))
            .mockImplementationOnce(() => new Promise((resolve) => { resolveCurrent = resolve }))

        const oldLoad = controller.loadContexts('42')
        document.getElementById('comments-popup').dataset.creativeId = '77'
        const currentLoad = controller.loadContexts('77')
        resolveCurrent({
            ok: true,
            json: async () => ({ contexts: [{ id: 2, description: 'Current' }], can_manage: true })
        })
        await currentLoad
        resolveOld({
            ok: true,
            json: async () => ({ contexts: [{ id: 1, description: 'Old' }], can_manage: false })
        })
        await oldLoad

        expect(controller.contexts).toEqual([{ id: 2, description: 'Current' }])
        expect(controller.canManage).toBe(true)
    })

    test('reports a contexts load failure for the current creative', async () => {
        const error = new Error('network failed')
        const consoleError = jest.spyOn(console, 'error').mockImplementation(() => {})
        global.fetch.mockRejectedValueOnce(error)

        await controller.loadContexts('42')

        expect(consoleError).toHaveBeenCalledWith('Failed to load contexts', error)
    })

    test('serializes context patches and preserves their captured creative', async () => {
        let resolveFirst
        global.fetch
            .mockImplementationOnce(() => new Promise((resolve) => { resolveFirst = resolve }))
            .mockResolvedValueOnce({ ok: true })

        const first = controller._patchContexts({ disabled_self_context: true })
        const second = controller._patchContexts({ disabled_context_ids: [1] })
        await Promise.resolve()

        expect(global.fetch).toHaveBeenCalledTimes(1)
        document.getElementById('comments-popup').dataset.creativeId = '77'
        resolveFirst({ ok: true })
        await first
        await second

        expect(global.fetch).toHaveBeenCalledTimes(2)
        expect(global.fetch.mock.calls.map(([url]) => url)).toEqual([
            '/creatives/42/update_contexts',
            '/creatives/42/update_contexts'
        ])
        expect(JSON.parse(global.fetch.mock.calls[1][1].body)).toEqual({ disabled_context_ids: [1] })
    })

    test('announces saved context changes but not failed ones', async () => {
        const changed = jest.fn()
        const popup = document.getElementById('comments-popup')
        popup.addEventListener('comments--contexts:changed', (event) => changed(event.detail))
        global.fetch
            .mockResolvedValueOnce({ ok: true })
            .mockResolvedValueOnce({ ok: false })
        jest.spyOn(console, 'error').mockImplementation(() => {})

        await controller._patchContexts({ disabled_context_ids: [1] })
        await controller._patchContexts({ disabled_context_ids: [2] })

        expect(changed).toHaveBeenCalledTimes(1)
        expect(changed).toHaveBeenCalledWith({ creativeId: '42' })
    })
})
