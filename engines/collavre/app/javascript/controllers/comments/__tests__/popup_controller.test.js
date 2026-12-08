
/**
 * @jest-environment jsdom
 */

import { Application } from '@hotwired/stimulus'
import { jest } from '@jest/globals'
import '../../../collavre_history'
import CommentsPopupController from '../popup_controller'
import { focusWhenAvailable } from '../../../lib/utils/focus'
import chatDrafts from '../../../lib/chat_drafts'

describe('CommentsPopupController', () => {
    let application
    let container
    let controller

    beforeEach(() => {
        history.replaceState(null, '', '/')
        window.localStorage.clear()
        document.body.dataset.currentUserId = '9'
        container = document.createElement('div')
        container.innerHTML = `
      <div id="comments-popup" data-controller="comments--popup" data-fullscreen-url-template="/creatives/__CREATIVE_ID__/comments/fullscreen" style="width: 300px; height: 400px; position: absolute;">
        <h3 data-comments--popup-target="title">Title</h3>
        <div data-comments--popup-target="list">List</div>
        <a data-comments--popup-target="fullscreenLink" href="#"></a>
        <button data-comments--popup-target="closeButton">
          <span data-comments--popup-target="closeIcon" aria-hidden="true"><svg data-icon="close"></svg></span>
          <span data-comments--popup-target="expandDockedIcon" aria-hidden="true" style="display:none;"><svg data-icon="expand"></svg></span>
        </button>
        <div data-comments--popup-target="leftHandle"></div>
        <div data-comments--popup-target="rightHandle"></div>
      </div>
      <button id="trigger-btn" data-creative-id="123" data-can-comment="true">Open</button>
      <form id="logout-form" action="/session"></form>
      <form id="mounted-logout-form" action="/collavre/session"></form>
    `
        document.body.appendChild(container)

        application = Application.start()
        application.register('comments--popup', CommentsPopupController)

        // Manual controller access for testing internals if needed, 
        // though usually better to test via DOM/events.
        // Wait for connection and the deferred URL-open frame before each test.
        return new Promise(resolve => setTimeout(resolve, 0))
          .then(() => new Promise(resolve => requestAnimationFrame(resolve))).then(() => {
            const element = document.getElementById('comments-popup')
            controller = application.getControllerForElementAndIdentifier(element, 'comments--popup')
        })
    })

    afterEach(async () => {
        document.body.innerHTML = ''
        await Promise.resolve()
        delete document.body.dataset.currentUserId
        application.stop()
    })

    test('keeps floating mobile fullscreen on the popup entry', async () => {
        const popup = controller.element
        const originalState = history.state
        const back = jest.spyOn(history, 'back').mockImplementation(() => {})
        try {
            controller.dockedMediaQuery = { matches: false, removeEventListener() {} }
            await controller.open(document.getElementById('trigger-btn'))
            const depth = history.length
            const url = location.href

            controller.toggleFullscreen()
            expect(popup.dataset.fullscreen).toBe('true')
            controller.toggleFullscreen()
            expect(popup.dataset.fullscreen).toBe('false')
            controller.toggleFullscreen()
            expect(history.length).toBe(depth)
            expect(location.href).toBe(url)

            controller.close()
            history.replaceState(originalState, '')
            window.dispatchEvent(new PopStateEvent('popstate', { state: originalState }))
            expect(popup.dataset.fullscreen).toBe('false')
            expect(popup.style.display).toBe('none')
            expect(location.href).toBe(url)
            expect(back).toHaveBeenCalledTimes(1)
        } finally {
            back.mockRestore()
            history.replaceState(originalState, '')
        }
    })

    test('ignores creative chat events without a trigger', () => {
        const open = jest.spyOn(controller, 'open').mockResolvedValue()
        controller.handleCreativeClick({})
        expect(open).not.toHaveBeenCalled()
    })

    test('workspace root navigation closes the previous floating creative chat', () => {
        const popup = document.getElementById('comments-popup')
        popup.style.display = 'flex'
        popup.dataset.creativeId = '123'
        jest.spyOn(controller, 'isDocked').mockReturnValue(false)
        const close = jest.spyOn(controller, 'close').mockImplementation(() => {})
        controller.handleCreativeClick({ detail: { button: document.createElement('button'), workspaceSync: true } })
        expect(close).toHaveBeenCalledTimes(1)
    })

    test('rebinds chat progress when the tree replaces its rows', async () => {
        const progress = document.createElement('creative-header-progress')
        progress.setAttribute('data-comments--popup-target', 'progress')
        controller.element.appendChild(progress)

        const tree = document.createElement('div')
        tree.innerHTML = '<creative-tree-row creative-id="123" data-progress-value="0.2"></creative-tree-row>'
        container.appendChild(tree)
        await controller.open(document.getElementById('trigger-btn'))
        expect(progress.value).toBe(0.2)

        tree.innerHTML = '<creative-tree-row creative-id="123" data-progress-value="0.4"></creative-tree-row>'
        const row = tree.firstElementChild
        tree.dispatchEvent(new CustomEvent('creative-tree:updated', { bubbles: true }))
        expect(progress.value).toBe(0.4)
        expect(row.classList.contains('chat-active')).toBe(true)

        row.dataset.progressValue = '0.6'
        await Promise.resolve()
        expect(progress.value).toBe(0.6)

        tree.replaceChildren()
        tree.dispatchEvent(new CustomEvent('creative-tree:updated', { bubbles: true }))
        expect(progress.hasAttribute('data-row-progress')).toBe(false)
        controller.close()
    })

    test.each(['open_comments=true', 'topic_id=44'])('chat URL opens on a mobile viewport (%s)', query => {
        const previousWidth = window.innerWidth
        const previousUrl = window.location.href
        const trigger = document.getElementById('trigger-btn')
        trigger.setAttribute('name', 'show-comments-btn')
        const open = jest.spyOn(controller, 'open').mockImplementation(() => {})
        try {
            window.innerWidth = 390
            window.history.replaceState({}, '', `/creatives/123?${query}`)
            controller.openFromUrl()
            expect(open).toHaveBeenCalledWith(trigger, { highlightId: undefined })
        } finally {
            window.innerWidth = previousWidth
            window.history.replaceState({}, '', previousUrl)
            open.mockRestore()
        }
    })

    test('docks the chat and unwinds mobile fullscreen history when the viewport widens', async () => {
		const media = { matches: false, removeEventListener() {} }
		controller.dockedMediaQuery = media
		const back = jest.spyOn(history, 'back').mockImplementation(() => {})
		try {
			await controller.open(document.getElementById('trigger-btn'))
			controller.toggleFullscreen()
			expect(controller.element.dataset.fullscreen).toBe('true')

			controller.element.dataset.docked = 'true'
			media.matches = true
			controller.handleDockedMediaChange(media)

			expect(controller.element.dataset.fullscreen).toBe('false')
			expect(controller.element.classList.contains('docked')).toBe(true)
			expect(back).toHaveBeenCalledTimes(1)
		} finally {
			back.mockRestore()
		}
    })

    describe('deferred URL opening', () => {
		let open

		beforeEach(() => {
			jest.useFakeTimers()
			history.replaceState({}, '', '/creatives/123/comments/456')
			open = jest.spyOn(controller, 'open').mockResolvedValue()
		})

		afterEach(() => {
			controller.clearPendingOpenFromUrl()
			jest.restoreAllMocks()
			jest.useRealTimers()
		})

		test('opens and highlights the comment when its creative button arrives', async () => {
			controller.openFromUrl()
			const previousObserver = controller.openFromUrlObserver
			const disconnect = jest.spyOn(previousObserver, 'disconnect')
			jest.advanceTimersByTime(1000)
			controller.openFromUrl()
			expect(disconnect).toHaveBeenCalledTimes(1)

			document.body.append(document.createElement('div'))
			await Promise.resolve()
			expect(open).not.toHaveBeenCalled()
			jest.advanceTimersByTime(4000)
			expect(controller.openFromUrlObserver).not.toBeNull()

			const trigger = document.createElement('button')
			trigger.name = 'show-comments-btn'
			trigger.dataset.creativeId = '123'
			document.body.append(trigger)
			await Promise.resolve()

			expect(open).toHaveBeenCalledTimes(1)
			expect(open).toHaveBeenCalledWith(trigger, { highlightId: '456' })
			expect(controller.openFromUrlObserver).toBeNull()
			expect(controller.openFromUrlTimeout).toBeNull()
		})

		test('stops waiting after five seconds when the creative button never arrives', () => {
			controller.openFromUrl()
			const disconnect = jest.spyOn(controller.openFromUrlObserver, 'disconnect')
			jest.advanceTimersByTime(5000)

			expect(disconnect).toHaveBeenCalledTimes(1)
			expect(controller.openFromUrlObserver).toBeNull()
			expect(controller.openFromUrlTimeout).toBeNull()
			expect(open).not.toHaveBeenCalled()
		})
    })

    test('close in fullscreen exits fullscreen state and cleans up body class', () => {
        const popup = document.getElementById('comments-popup')
        const triggerBtn = document.getElementById('trigger-btn')

        // Open popup
        controller.open(triggerBtn)

        // Simulate entering fullscreen
        popup.dataset.fullscreen = 'true'
        popup.dataset.creativeId = '123'
        document.body.classList.add('chat-fullscreen')

        // Close popup
        controller.close()

        expect(popup.style.display).toBe('none')
        expect(popup.dataset.fullscreen).toBe('false')
        expect(document.body.classList.contains('chat-fullscreen')).toBe(false)
    })

    test('scrolls to the active topic only once after exiting fullscreen', () => {
        jest.useFakeTimers()
        const popup = document.getElementById('comments-popup')
        const scrollToActiveTopic = jest.fn()
        Object.defineProperty(controller, 'topicsController', {
            configurable: true,
            value: {
                clearOverrideTopicId: jest.fn(),
                onPopupClosed: jest.fn(),
                onPopupOpened: jest.fn(),
                scrollToActiveTopic,
            },
        })
        popup.dataset.fullscreen = 'true'
        popup.dataset.creativeId = '123'
        controller._savedStyles = {
            top: '10px',
            right: '20px',
            left: '',
            width: '300px',
            height: '400px',
        }
        const addEventListener = jest.spyOn(popup, 'addEventListener')

        try {
            controller.toggleFullscreen()
            const transitionCleanup = addEventListener.mock.calls.find(
                ([type]) => type === 'transitionend',
            )[1]
            transitionCleanup()
            transitionCleanup()
            jest.advanceTimersByTime(300)

            expect(scrollToActiveTopic).toHaveBeenCalledTimes(1)
            expect(jest.getTimerCount()).toBe(0)
        } finally {
            addEventListener.mockRestore()
            delete controller.topicsController
            jest.useRealTimers()
        }
    })

    test('clears resized dataset attribute on close', () => {
        const triggerBtn = document.getElementById('trigger-btn')
        const popup = document.getElementById('comments-popup')

        // Open popup
        controller.open(triggerBtn)
        expect(popup.style.display).not.toBe('none')

        // Simulate resize start
        const leftHandle = popup.querySelector('[data-comments--popup-target="leftHandle"]')
        leftHandle.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, clientX: 100, clientY: 100 }))

        // Moving mouse to resize
        window.dispatchEvent(new MouseEvent('mousemove', { bubbles: true, clientX: 90, clientY: 100 }))

        expect(popup.dataset.resized).toBe('true')

        // Close popup
        controller.close()

        expect(popup.style.display).toBe('none')
        expect(popup.dataset.resized).toBeUndefined()
    })

    test('keeps the mobile chat open while scrolling down inside the topic-list popup', () => {
		const popup = document.getElementById('comments-popup')
		const topicListModal = document.createElement('div')
		const topicListItem = document.createElement('li')
		topicListModal.id = 'topic-list-modal'
		topicListModal.className = 'common-popup'
		topicListModal.appendChild(topicListItem)
		popup.appendChild(topicListModal)
		jest.spyOn(controller, 'isMobile').mockReturnValue(true)
		const close = jest.spyOn(controller, 'close')

		controller.handleTouchStart({
			target: topicListItem,
			touches: [{ clientY: 100 }]
		})
		controller.handleTouchEnd({ changedTouches: [{ clientY: 180 }] })

		expect(close).not.toHaveBeenCalled()
		expect(controller.touchStartY).toBeNull()
    })

	test.each(['context-list-modal', 'participant-list-modal'])(
		'keeps the mobile chat open while scrolling down inside %s',
		(modalId) => {
			const popup = document.getElementById('comments-popup')
			const modal = document.createElement('div')
			const item = document.createElement('li')
			modal.id = modalId
			modal.className = 'common-popup'
			modal.appendChild(item)
			popup.appendChild(modal)
			jest.spyOn(controller, 'isMobile').mockReturnValue(true)
			const close = jest.spyOn(controller, 'close')

			controller.handleTouchStart({
				target: item,
				touches: [{ clientY: 100 }]
			})
			controller.handleTouchEnd({ changedTouches: [{ clientY: 180 }] })

			expect(close).not.toHaveBeenCalled()
			expect(controller.touchStartY).toBeNull()
		}
	)

    test('inherits auto-focus preference from trigger button', async () => {
        const triggerBtn = document.getElementById('trigger-btn')
        const popup = document.getElementById('comments-popup')

        triggerBtn.dataset.autoFocusOnOpen = 'false'

        await controller.open(triggerBtn)

        expect(popup.dataset.autoFocusOnOpen).toBe('false')
    })

    test('openForCreative resets auto-focus preference to default', async () => {
        const triggerBtn = document.getElementById('trigger-btn')
        const popup = document.getElementById('comments-popup')

        triggerBtn.dataset.autoFocusOnOpen = 'false'
        await controller.open(triggerBtn)
        expect(popup.dataset.autoFocusOnOpen).toBe('false')

        await controller.openForCreative()

        expect(popup.dataset.autoFocusOnOpen).toBe('true')
    })

    test('docked chat opens by default and close collapses instead of hiding it', async () => {
        const popup = document.getElementById('comments-popup')
        popup.dataset.docked = 'true'
        popup.dataset.collapseDockedLabel = 'Collapse chat'
        popup.dataset.expandDockedLabel = 'Expand chat'

        controller.enterDockedMode()
        controller.close()

        expect(popup.style.display).toBe('flex')
        expect(popup.classList.contains('docked-collapsed')).toBe(true)
        expect(controller.closeButtonTarget.getAttribute('aria-label')).toBe('Expand chat')
    })

    test('docked close button shows the close asset while expanded and a chevron when collapsed', () => {
        const popup = document.getElementById('comments-popup')
        popup.dataset.docked = 'true'
        popup.dataset.collapseDockedLabel = 'Collapse chat'
        popup.dataset.expandDockedLabel = 'Expand chat'

        controller.enterDockedMode()
        controller.syncDockedUI()
        expect(controller.closeIconTarget.style.display).toBe('')
        expect(controller.expandDockedIconTarget.style.display).toBe('none')
        expect(controller.closeIconTarget.getAttribute('aria-hidden')).toBe('true')
        expect(controller.closeIconTarget.querySelector('[data-icon="close"]')).not.toBeNull()
        expect(controller.closeButtonTarget.getAttribute('aria-label')).toBe('Collapse chat')

        controller.toggleDocked()
        expect(popup.classList.contains('docked-collapsed')).toBe(true)
        expect(controller.closeIconTarget.style.display).toBe('none')
        expect(controller.expandDockedIconTarget.style.display).toBe('')
        expect(controller.expandDockedIconTarget.getAttribute('aria-hidden')).toBe('true')
        expect(controller.expandDockedIconTarget.querySelector('[data-icon="expand"]')).not.toBeNull()
        expect(controller.closeButtonTarget.getAttribute('aria-label')).toBe('Expand chat')

        controller.toggleDocked()
        expect(popup.classList.contains('docked-collapsed')).toBe(false)
        expect(controller.closeIconTarget.style.display).toBe('')
        expect(controller.expandDockedIconTarget.style.display).toBe('none')
        expect(controller.closeButtonTarget.getAttribute('aria-label')).toBe('Collapse chat')
    })

    test('leaving docked mode while collapsed restores the close asset', () => {
        const popup = document.getElementById('comments-popup')
        popup.dataset.docked = 'true'
        popup.dataset.closeLabel = 'Close chat'
        popup.dataset.expandDockedLabel = 'Expand chat'

        controller.enterDockedMode()
        controller.toggleDocked()
        expect(controller.expandDockedIconTarget.style.display).toBe('')

        controller.dockedMediaQuery.matches = false
        controller.syncDockedUI()

        expect(controller.closeIconTarget.style.display).toBe('')
        expect(controller.expandDockedIconTarget.style.display).toBe('none')
    })

    test('restores the floating close button label after leaving docked mode', () => {
        const popup = document.getElementById('comments-popup')
        popup.dataset.docked = 'true'
        popup.dataset.closeLabel = 'Close chat'
        controller.enterDockedMode()
        controller.dockedMediaQuery.matches = false

        controller.syncDockedUI()

        expect(controller.closeIconTarget.style.display).toBe('')
        expect(controller.expandDockedIconTarget.style.display).toBe('none')
        expect(controller.closeButtonTarget.getAttribute('aria-label')).toBe('Close chat')
        expect(controller.closeButtonTarget.title).toBe('Close chat')
    })

    test('empty docked workspace does not request a wake lock', () => {
        const popup = document.getElementById('comments-popup')
        const requestWakeLock = jest.spyOn(controller, '_requestWakeLock')
        const releaseWakeLock = jest.spyOn(controller, '_releaseWakeLock')
        popup.dataset.docked = 'true'
        popup.dataset.creativeId = ''

        controller.enterDockedMode()

        expect(requestWakeLock).not.toHaveBeenCalled()
        expect(releaseWakeLock).toHaveBeenCalled()
    })

    test('collapsing docked chat releases wake lock and expanding reacquires it', () => {
        const popup = document.getElementById('comments-popup')
        popup.dataset.docked = 'true'
        popup.dataset.creativeId = '123'
        controller.enterDockedMode()
        const requestWakeLock = jest.spyOn(controller, '_requestWakeLock')
        const releaseWakeLock = jest.spyOn(controller, '_releaseWakeLock')

        controller.toggleDocked()

        expect(releaseWakeLock).toHaveBeenCalledTimes(1)
        expect(requestWakeLock).not.toHaveBeenCalled()

        controller.toggleDocked()

        expect(requestWakeLock).toHaveBeenCalledTimes(1)
    })

    test('pending wake lock is released if docked chat collapses before acquisition', async () => {
        const popup = document.getElementById('comments-popup')
        const release = jest.fn()
        let finishRequest
        Object.defineProperty(navigator, 'wakeLock', {
            configurable: true,
            value: {
                request: jest.fn(() => new Promise(resolve => { finishRequest = resolve })),
            },
        })
        popup.dataset.docked = 'true'
        popup.dataset.creativeId = '123'
        controller.enterDockedMode()

        controller.toggleDocked()
        finishRequest({ release, addEventListener: jest.fn() })
        await Promise.resolve()

        expect(release).toHaveBeenCalledTimes(1)
        expect(controller._wakeLock).toBeNull()
        delete navigator.wakeLock
    })

    test('deduplicates concurrent wake lock requests', async () => {
        const popup = document.getElementById('comments-popup')
        const wakeLock = { release: jest.fn(), addEventListener: jest.fn() }
        let finishRequest
        Object.defineProperty(navigator, 'wakeLock', {
            configurable: true,
            value: {
                request: jest.fn(() => new Promise(resolve => { finishRequest = resolve })),
            },
        })
        popup.dataset.docked = 'true'
        popup.dataset.creativeId = '123'
        popup.style.display = 'flex'

        const firstRequest = controller._requestWakeLock()
        const secondRequest = controller._requestWakeLock()

        expect(navigator.wakeLock.request).toHaveBeenCalledTimes(1)
        finishRequest(wakeLock)
        await Promise.all([firstRequest, secondRequest])
        expect(controller._wakeLock).toBe(wakeLock)
        delete navigator.wakeLock
    })

    test('docked chat forwards a comment deep link without starting a second open', async () => {
        const popup = document.getElementById('comments-popup')
        popup.dataset.docked = 'true'
        popup.dataset.creativeId = '123'
        window.history.replaceState({}, '', '/creatives/123/comments/456')
        const openForCreative = jest.spyOn(controller, 'openForCreative').mockResolvedValue()
        const openFromUrl = jest.spyOn(controller, 'openFromUrl')

        controller.enterDockedMode()
        await new Promise(resolve => requestAnimationFrame(resolve))
        await new Promise(resolve => setTimeout(resolve, 110))

        expect(openForCreative).toHaveBeenCalledWith({ highlightId: '456' })
        expect(openFromUrl).not.toHaveBeenCalled()
    })

    test('workspace navigation restores chat highlighting on the replacement title without reopening chat', async () => {
        const popup = document.getElementById('comments-popup')
        const trigger = document.getElementById('trigger-btn')
        popup.dataset.docked = 'true'
        await controller.open(trigger)
        const open = jest.spyOn(controller, 'open')
        const title = document.createElement('creative-tree-row')
        title.setAttribute('creative-id', '123')
        title.setAttribute('is-title', '')
        container.appendChild(title)

        controller.handleCreativeClick({ detail: { button: trigger, creativeId: '123', workspaceSync: true } })

        expect(title.classList.contains('chat-active')).toBe(true)
        expect(open).not.toHaveBeenCalled()

        const replacement = title.cloneNode(false)
        replacement.classList.remove('chat-active')
        title.replaceWith(replacement)
        controller.handleCreativeClick({ detail: { button: trigger, creativeId: '123', workspaceSync: true } })
        expect(replacement.classList.contains('chat-active')).toBe(true)
        expect(open).not.toHaveBeenCalled()
    })

    test('same-creative workspace deep links reload only the highlighted comment window', () => {
        const popup = document.getElementById('comments-popup')
        const triggerBtn = document.getElementById('trigger-btn')
        popup.dataset.docked = 'true'
        popup.dataset.creativeId = '123'
        popup.style.display = 'flex'
        const open = jest.spyOn(controller, 'open').mockResolvedValue()
        const listController = {
            onPopupOpened: jest.fn(),
            onPopupClosed: jest.fn(),
        }
        Object.defineProperty(controller, 'listController', {
            configurable: true,
            value: listController,
        })
        Object.defineProperty(controller, 'topicsController', {
            configurable: true,
            value: {
                currentTopicId: '7',
                onPopupClosed: jest.fn(),
            },
        })

        document.dispatchEvent(new CustomEvent('creative-comments-click', {
            detail: {
                button: triggerBtn,
                creativeId: '123',
                workspaceSync: true,
                highlightId: '456',
            },
        }))

        expect(open).not.toHaveBeenCalled()
        expect(listController.onPopupOpened).toHaveBeenCalledWith({
            creativeId: '123',
            highlightId: '456',
            topicId: '7',
        })
    })

    test('a click naming a topic opens the chat on that topic over the saved one', async () => {
        const triggerBtn = document.getElementById('trigger-btn')
        const calls = []
        const topicsController = {
            clearOverrideTopicId: jest.fn(() => calls.push('clear')),
            setOverrideTopicId: jest.fn(id => calls.push(`override:${id}`)),
            onPopupOpened: jest.fn(() => { calls.push('load'); return Promise.resolve() }),
            onPopupClosed: jest.fn(),
        }
        Object.defineProperty(controller, 'topicsController', { configurable: true, value: topicsController })
        const open = jest.spyOn(controller, 'open')

        document.dispatchEvent(new CustomEvent('creative-comments-click', {
            detail: { button: triggerBtn, creativeId: '123', topicId: '42', openRequested: true },
        }))
        await open.mock.results[0].value

        expect(open).toHaveBeenCalledWith(triggerBtn, { creativeId: '123', topicId: '42' })
        expect(calls).toEqual(['override:42', 'load'])
        delete controller.topicsController
    })

    test('a click naming a topic switches a chat already open on that creative', () => {
        const popup = document.getElementById('comments-popup')
        const triggerBtn = document.getElementById('trigger-btn')
        popup.dataset.creativeId = '123'
        popup.style.display = 'flex'
        const open = jest.spyOn(controller, 'open').mockResolvedValue()
        const selectTopic = jest.fn()
        Object.defineProperty(controller, 'topicsController', {
            configurable: true,
            value: { selectTopic, onPopupClosed: jest.fn() },
        })

        document.dispatchEvent(new CustomEvent('creative-comments-click', {
            detail: { button: triggerBtn, creativeId: '123', topicId: '42', openRequested: true },
        }))

        expect(selectTopic).toHaveBeenCalledWith('42', { userInitiated: true })
        expect(open).not.toHaveBeenCalled()
        expect(popup.style.display).toBe('flex')
        delete controller.topicsController
    })

	test.each([false, true])('click-open autofocus preserves focus moved during topic loading: %s', async moved => {
		const opener = document.getElementById('trigger-btn')
		const textarea = document.createElement('textarea')
		const other = document.createElement('button')
		container.append(textarea, other)
		let finishTopicsLoad
		Object.defineProperty(controller, 'topicsController', { configurable: true, value: {
			clearOverrideTopicId: jest.fn(),
			onPopupOpened: () => new Promise(resolve => { finishTopicsLoad = resolve }),
		} })
		Object.defineProperty(controller, 'formController', { configurable: true, value: {
			onPopupOpened: ({ openingControl }) => focusWhenAvailable(textarea, { openingControl }),
			onPopupClosed: jest.fn(),
		} })
		opener.focus()
		const pendingOpen = controller.open(opener)
		if (moved) other.focus()
		finishTopicsLoad()
		await pendingOpen
		await new Promise(resolve => requestAnimationFrame(resolve))
		expect(document.activeElement).toBe(moved ? other : textarea)
		delete controller.formController
		delete controller.topicsController
	})

    test('same-creative deep links clear suppression from a canceled pending open', async () => {
        const popup = document.getElementById('comments-popup')
        const triggerBtn = document.getElementById('trigger-btn')
        popup.dataset.docked = 'true'
        let finishTopicsLoad
        const listController = {
            creativeId: null,
            suppressTopicChangeLoad: false,
            onPopupOpened: jest.fn(),
            onPopupClosed: jest.fn(),
        }
        const topicsController = {
            clearOverrideTopicId: jest.fn(),
            currentTopicId: '7',
            onPopupOpened: jest.fn(() => new Promise(resolve => { finishTopicsLoad = resolve })),
            onPopupClosed: jest.fn(),
        }
        Object.defineProperty(controller, 'listController', { configurable: true, value: listController })
        Object.defineProperty(controller, 'topicsController', { configurable: true, value: topicsController })

        const pendingOpen = controller.open(triggerBtn)
        await Promise.resolve()
        expect(listController.suppressTopicChangeLoad).toBe(true)

        document.dispatchEvent(new CustomEvent('creative-comments-click', {
            detail: {
                button: triggerBtn,
                creativeId: '123',
                workspaceSync: true,
                highlightId: '456',
            },
        }))

        const suppressionAfterReload = listController.suppressTopicChangeLoad
        expect(listController.onPopupOpened).toHaveBeenCalledWith({
            creativeId: '123',
            highlightId: '456',
            topicId: '7',
        })

        finishTopicsLoad()
        await pendingOpen
        expect(suppressionAfterReload).toBe(false)
    })

    test('collapsed dock keeps an already loaded deep-link target visible after animation frames', () => {
        const popup = document.getElementById('comments-popup')
        const triggerBtn = document.getElementById('trigger-btn')
        const listTarget = document.createElement('div')
        const comment = document.createElement('div')
        comment.id = 'comment_456'
        listTarget.appendChild(comment)
        popup.appendChild(listTarget)
        popup.dataset.docked = 'true'
        popup.dataset.creativeId = '123'
        popup.style.display = 'flex'
        popup.classList.add('docked-collapsed')
        const frames = []
        const raf = jest.spyOn(window, 'requestAnimationFrame').mockImplementation(callback => frames.push(callback))
        const listController = {
            listTarget,
            highlightComment: jest.fn(() => { listTarget.scrollTop = 100 }),
            scrollToBottom: jest.fn(() => { listTarget.scrollTop = 900 }),
            onPopupOpened: jest.fn(),
            onPopupClosed: jest.fn(),
        }
        Object.defineProperty(controller, 'listController', {
            configurable: true,
            value: listController,
        })

        document.dispatchEvent(new CustomEvent('creative-comments-click', {
            detail: {
                button: triggerBtn,
                creativeId: '123',
                workspaceSync: true,
                openRequested: true,
                highlightId: '456',
            },
        }))

        frames.forEach(callback => callback())
        raf.mockRestore()
        expect(popup.classList.contains('docked-collapsed')).toBe(false)
        expect(listTarget.scrollTop).toBe(100)
        expect(listController.scrollToBottom).not.toHaveBeenCalled()
        expect(listController.highlightComment).toHaveBeenCalledWith('456')
        expect(listController.onPopupOpened).not.toHaveBeenCalled()
    })

    test('same-creative workspace sync without a deep link keeps the docked chat', () => {
        const popup = document.getElementById('comments-popup')
        const triggerBtn = document.getElementById('trigger-btn')
        popup.dataset.docked = 'true'
        popup.dataset.creativeId = '123'
        popup.style.display = 'flex'
        const open = jest.spyOn(controller, 'open').mockResolvedValue()

        document.dispatchEvent(new CustomEvent('creative-comments-click', {
            detail: { button: triggerBtn, creativeId: '123', workspaceSync: true },
        }))

        expect(open).not.toHaveBeenCalled()
        expect(popup.dataset.creativeId).toBe('123')
    })

    test('same-creative workspace link explicitly requesting comments expands docked chat', () => {
	const popup = document.getElementById('comments-popup')
	const triggerBtn = document.getElementById('trigger-btn')
	popup.dataset.docked = 'true'
	popup.dataset.creativeId = '123'
	controller.enterDockedMode()
	controller.toggleDocked()

	document.dispatchEvent(new CustomEvent('creative-comments-click', {
	    detail: {
		button: triggerBtn,
		creativeId: '123',
		workspaceSync: true,
		openRequested: true,
	    },
	}))

	expect(popup.classList.contains('docked-collapsed')).toBe(false)
    })

    test('same-creative comment deep link expands and refreshes the docked chat highlight', () => {
	const popup = document.getElementById('comments-popup')
	const triggerBtn = document.getElementById('trigger-btn')
	popup.dataset.docked = 'true'
	popup.dataset.creativeId = '123'
	controller.enterDockedMode()
	controller.toggleDocked()
	const reload = jest.spyOn(controller, 'reloadDockedHighlight').mockImplementation(() => {})

	document.dispatchEvent(new CustomEvent('creative-comments-click', {
	    detail: {
		button: triggerBtn,
		creativeId: '123',
		workspaceSync: true,
		highlightId: '456',
		openRequested: true,
	    },
	}))

	expect(popup.classList.contains('docked-collapsed')).toBe(false)
	expect(reload).toHaveBeenCalledWith('123', '456')
    })

    test('chat icon expands a collapsed docked chat showing the same creative', () => {
        const popup = document.getElementById('comments-popup')
        const triggerBtn = document.getElementById('trigger-btn')
        popup.dataset.docked = 'true'
        popup.dataset.creativeId = '123'
        popup.dataset.collapseDockedLabel = 'Collapse chat'
        popup.dataset.expandDockedLabel = 'Expand chat'
        controller.enterDockedMode()
        controller.toggleDocked()
        expect(popup.classList.contains('docked-collapsed')).toBe(true)
        const open = jest.spyOn(controller, 'open').mockResolvedValue()

        document.dispatchEvent(new CustomEvent('creative-comments-click', {
            detail: { button: triggerBtn, creativeId: '123' },
        }))

        expect(popup.classList.contains('docked-collapsed')).toBe(false)
        expect(controller.closeButtonTarget.getAttribute('aria-label')).toBe('Collapse chat')
        // The chat is already loaded for this creative — expanding must not
        // reload it, which would drop the draft and subscriptions.
        expect(open).not.toHaveBeenCalled()
    })

    test('chat icon expands a collapsed docked chat when switching creatives', () => {
        const popup = document.getElementById('comments-popup')
        const triggerBtn = document.getElementById('trigger-btn')
        popup.dataset.docked = 'true'
        popup.dataset.creativeId = '999'
        controller.enterDockedMode()
        controller.toggleDocked()
        const open = jest.spyOn(controller, 'open').mockResolvedValue()

        document.dispatchEvent(new CustomEvent('creative-comments-click', {
            detail: { button: triggerBtn, creativeId: '123' },
        }))

        expect(popup.classList.contains('docked-collapsed')).toBe(false)
        expect(open).toHaveBeenCalledWith(triggerBtn, { creativeId: '123' })
    })

    test('workspace navigation keeps a collapsed docked chat collapsed', () => {
        const popup = document.getElementById('comments-popup')
        const triggerBtn = document.getElementById('trigger-btn')
        popup.dataset.docked = 'true'
        popup.dataset.creativeId = '999'
        controller.enterDockedMode()
        controller.toggleDocked()
        const open = jest.spyOn(controller, 'open').mockResolvedValue()

        document.dispatchEvent(new CustomEvent('creative-comments-click', {
            detail: { button: triggerBtn, creativeId: '123', workspaceSync: true },
        }))

        expect(open).toHaveBeenCalledWith(triggerBtn, { creativeId: '123' })
        expect(popup.classList.contains('docked-collapsed')).toBe(true)
    })

    test('workspace deep links pass the highlight when switching creatives', () => {
        const popup = document.getElementById('comments-popup')
        const triggerBtn = document.getElementById('trigger-btn')
        popup.dataset.docked = 'true'
        popup.dataset.creativeId = '999'
        popup.style.display = 'flex'
        const open = jest.spyOn(controller, 'open').mockResolvedValue()

        document.dispatchEvent(new CustomEvent('creative-comments-click', {
            detail: {
                button: triggerBtn,
                creativeId: '123',
                workspaceSync: true,
                highlightId: '456',
            },
        }))

        expect(open).toHaveBeenCalledWith(triggerBtn, {
            creativeId: '123',
            highlightId: '456',
        })
    })

    test('root workspace navigation resets docked chat to its empty state', () => {
        const popup = document.getElementById('comments-popup')
        popup.dataset.docked = 'true'
        popup.dataset.creativeId = '123'
        popup.dataset.defaultTitle = 'Comments'
        popup.dataset.dockedEmptyText = 'Select a creative'
        const state = document.createElement('div')
        state.dataset.workspaceNavigationState = 'true'

        document.dispatchEvent(new CustomEvent('creative-comments-click', {
            detail: { button: state, creativeId: undefined },
        }))

        expect(popup.dataset.creativeId).toBe('')
        expect(controller.titleTarget.textContent).toBe('Comments')
        expect(controller.listTarget.textContent).toBe('Select a creative')
        expect(controller.listTarget.classList.contains('docked-empty')).toBe(true)
        expect(popup.style.display).toBe('flex')
    })

    test('resetting a fullscreen docked chat exits fullscreen before showing empty state', () => {
        const popup = document.getElementById('comments-popup')
        popup.dataset.docked = 'true'
        popup.dataset.creativeId = '123'
        popup.dataset.fullscreen = 'true'
        popup.dataset.dockedEmptyText = 'Select a creative'
        popup.style.display = 'flex'
        popup.style.position = 'fixed'
        popup.style.width = '100%'
        popup.style.height = '100%'
        document.body.classList.add('chat-fullscreen')
        window.history.replaceState({}, '', '/creatives/123/comments/fullscreen')
        controller._previousUrl = '/creatives/123'

        controller.resetDockedToEmpty()

        expect(popup.dataset.fullscreen).toBe('false')
        expect(document.body.classList.contains('chat-fullscreen')).toBe(false)
        expect(popup.dataset.creativeId).toBe('')
        expect(controller.listTarget.textContent).toBe('Select a creative')
        expect(popup.style.display).toBe('flex')
        expect(popup.style.position).toBe('')
        expect(popup.style.width).toBe('')
        expect(popup.style.height).toBe('')
        expect(window.location.pathname).toBe('/creatives/123')
    })

    test('workspace navigation does not auto-open chat outside the docked layout', async () => {
        const popup = document.getElementById('comments-popup')
        const triggerBtn = document.getElementById('trigger-btn')
        const open = jest.spyOn(controller, 'open')
        popup.dataset.docked = 'true'
        controller.dockedMediaQuery.matches = false

        document.dispatchEvent(new CustomEvent('creative-comments-click', {
            detail: { button: triggerBtn, creativeId: '123', workspaceSync: true },
        }))

        expect(open).not.toHaveBeenCalled()
        expect(popup.style.display).not.toBe('flex')

        document.dispatchEvent(new CustomEvent('creative-comments-click', {
            detail: { button: triggerBtn, creativeId: '123' },
        }))
        await Promise.resolve()

        expect(open).toHaveBeenCalledWith(triggerBtn, { creativeId: '123' })
    })

    test('workspace link explicitly requesting comments opens chat outside the docked layout', () => {
	const popup = document.getElementById('comments-popup')
	const triggerBtn = document.getElementById('trigger-btn')
	const open = jest.spyOn(controller, 'open').mockResolvedValue()
	popup.dataset.docked = 'true'
	controller.dockedMediaQuery.matches = false

	document.dispatchEvent(new CustomEvent('creative-comments-click', {
	    detail: {
		button: triggerBtn,
		creativeId: '123',
		workspaceSync: true,
		openRequested: true,
	    },
	}))

	expect(open).toHaveBeenCalledWith(triggerBtn, { creativeId: '123' })
    })

    test('repeated explicit workspace sync keeps an open floating chat open', async () => {
	const popup = document.getElementById('comments-popup')
	const triggerBtn = document.getElementById('trigger-btn')
	popup.dataset.docked = 'true'
	controller.dockedMediaQuery.matches = false
	await controller.open(triggerBtn)
	const open = jest.spyOn(controller, 'open')
	const close = jest.spyOn(controller, 'close')

	document.dispatchEvent(new CustomEvent('creative-comments-click', {
	    detail: {
		button: triggerBtn,
		creativeId: '123',
		workspaceSync: true,
		openRequested: true,
	    },
	}))

	expect(open).not.toHaveBeenCalled()
	expect(close).not.toHaveBeenCalled()
	expect(popup.style.display).toBe('flex')
    })

    test('repeated explicit workspace deep link refreshes the floating chat highlight', async () => {
	const popup = document.getElementById('comments-popup')
	const triggerBtn = document.getElementById('trigger-btn')
	popup.dataset.docked = 'true'
	controller.dockedMediaQuery.matches = false
	await controller.open(triggerBtn)
	const open = jest.spyOn(controller, 'open').mockResolvedValue()

	document.dispatchEvent(new CustomEvent('creative-comments-click', {
	    detail: {
		button: triggerBtn,
		creativeId: '123',
		workspaceSync: true,
		highlightId: '456',
		openRequested: true,
	    },
	}))

	expect(open).toHaveBeenCalledWith(triggerBtn, {
	    creativeId: '123',
	    highlightId: '456',
	})
    })

    test('workspace navigation closes an existing floating chat', async () => {
        const popup = document.getElementById('comments-popup')
        const triggerBtn = document.getElementById('trigger-btn')
        popup.dataset.docked = 'true'
        controller.dockedMediaQuery.matches = false
        const originalState = history.state
        const back = jest.spyOn(history, 'back').mockImplementation(() => {})
        await controller.open(triggerBtn)

        document.dispatchEvent(new CustomEvent('creative-comments-click', {
            detail: { button: triggerBtn, creativeId: '456', workspaceSync: true },
        }))

        expect(back).toHaveBeenCalledTimes(1)
        back.mockRestore()
        history.replaceState(originalState, '')
        window.dispatchEvent(new PopStateEvent('popstate', { state: originalState }))
        expect(popup.style.display).toBe('none')
        expect(popup.dataset.creativeId).toBe('123')
    })

    test('late workspace sync keeps a manually opened chat for the same creative', async () => {
        const popup = document.getElementById('comments-popup')
        const triggerBtn = document.getElementById('trigger-btn')
        popup.dataset.docked = 'true'
        controller.dockedMediaQuery.matches = false
        await controller.open(triggerBtn)

        document.dispatchEvent(new CustomEvent('creative-comments-click', {
            detail: { button: triggerBtn, creativeId: '123', workspaceSync: true },
        }))

        expect(popup.style.display).toBe('flex')
        expect(popup.dataset.creativeId).toBe('123')
    })

    test('destroying the active creative resets docked chat instead of collapsing it', () => {
        const popup = document.getElementById('comments-popup')
        popup.dataset.docked = 'true'
        popup.dataset.creativeId = '123'
        popup.dataset.defaultTitle = 'Comments'
        popup.dataset.dockedEmptyText = 'Select a creative'
        controller.enterDockedMode()
        const closeChildControllers = jest.spyOn(controller, 'closeChildControllers')

        document.dispatchEvent(new CustomEvent('creative-destroyed', {
            detail: { creativeIds: ['123'] },
        }))

        expect(popup.dataset.creativeId).toBe('')
        expect(controller.listTarget.textContent).toBe('Select a creative')
        expect(popup.classList.contains('docked-collapsed')).toBe(false)
        expect(popup.style.display).toBe('flex')
        expect(closeChildControllers).toHaveBeenCalled()
    })

    test('destroying the active creative closes a floating chat', async () => {
        const popup = document.getElementById('comments-popup')
        const triggerBtn = document.getElementById('trigger-btn')
        await controller.open(triggerBtn)

        document.dispatchEvent(new CustomEvent('creative-destroyed', {
            detail: { creativeIds: ['123'] },
        }))

        expect(popup.style.display).toBe('none')
    })

	test('saves the docked chat on pagehide and restores it on reload', async () => {
		const popup = document.getElementById('comments-popup')
		const key = 'collavre:docked-chat-on-reload:9'
		popup.dataset.docked = 'true'
		popup.dataset.action = 'pagehide@window->comments--popup#saveDockedChat'
		await controller.open(document.getElementById('trigger-btn'))
		window.dispatchEvent(new Event('pagehide'))
		expect(JSON.parse(sessionStorage.getItem(key)).creativeId).toBe('123')

		Object.defineProperty(performance, 'getEntriesByType', {
			configurable: true,
			value: () => [{ type: 'reload' }],
		})
		try {
			popup.removeAttribute('data-controller')
			await Promise.resolve()
			popup.dataset.creativeId = '1'
			popup.dataset.controller = 'comments--popup'
			await Promise.resolve()

			expect(popup.dataset.creativeId).toBe('123')
			expect(sessionStorage.getItem(key)).toBeNull()
		} finally {
			delete performance.getEntriesByType
			sessionStorage.removeItem(key)
		}
	})

    test('destroying a creative invalidates its pending docked chat open', async () => {
        const popup = document.getElementById('comments-popup')
        const triggerBtn = document.getElementById('trigger-btn')
        popup.dataset.docked = 'true'
        popup.dataset.creativeId = '123'
        popup.dataset.defaultTitle = 'Comments'
        popup.dataset.dockedEmptyText = 'Select a creative'
        controller.enterDockedMode()

        let finishTopicsLoad
        Object.defineProperty(controller, 'topicsController', {
            configurable: true,
            value: {
                clearOverrideTopicId: jest.fn(),
                onPopupOpened: jest.fn(() => new Promise(resolve => { finishTopicsLoad = resolve })),
                onPopupClosed: jest.fn(),
            },
        })
        const dispatchEvent = jest.spyOn(popup, 'dispatchEvent')
        const pendingOpen = controller.open(triggerBtn)
        await Promise.resolve()

        document.dispatchEvent(new CustomEvent('creative-destroyed', {
            detail: { creativeIds: ['123'] },
        }))
        finishTopicsLoad()
        await pendingOpen

        expect(popup.dataset.creativeId).toBe('')
        expect(dispatchEvent).not.toHaveBeenCalledWith(expect.objectContaining({ type: 'comments-popup:opened' }))
    })

    test('an obsolete open does not clear the current topic suppression guard', async () => {
        const listController = {
            creativeId: null,
            suppressTopicChangeLoad: false,
            onPopupOpened: jest.fn(),
        }
        const pendingTopics = new Map()
        const topicsController = {
            clearOverrideTopicId: jest.fn(),
            currentTopicId: '7',
            onPopupOpened: jest.fn(({ creativeId }) => new Promise(resolve => {
                pendingTopics.set(creativeId, resolve)
            })),
        }
        Object.defineProperty(controller, 'listController', { configurable: true, value: listController })
        Object.defineProperty(controller, 'topicsController', { configurable: true, value: topicsController })

        controller.openGeneration = 1
        const firstOpen = controller.notifyChildControllers({
            creativeId: '123', canComment: true, openGeneration: 1,
        })
        await Promise.resolve()

        controller.openGeneration = 2
        const secondOpen = controller.notifyChildControllers({
            creativeId: '456', canComment: true, openGeneration: 2,
        })
        await Promise.resolve()

        pendingTopics.get('123')()
        expect(await firstOpen).toBe(false)
        expect(listController.suppressTopicChangeLoad).toBe(true)

        pendingTopics.get('456')()
        expect(await secondOpen).toBe(true)
        expect(listController.suppressTopicChangeLoad).toBe(false)
        expect(listController.onPopupOpened).toHaveBeenCalledWith({
            creativeId: '456', highlightId: undefined, topicId: '7',
        })
    })

    test('notifies the form of a chat switch before awaiting topics', async () => {
        let finishTopicsLoad
        const formController = {
            currentTopicId: 'old-topic',
            _mainTopicId: 'old-main',
            onChatWillOpen: jest.fn(),
            onPopupOpened: jest.fn(),
        }
        const topicsController = {
            clearOverrideTopicId: jest.fn(),
            currentTopicId: 'new-topic',
            onPopupOpened: jest.fn(() => new Promise(resolve => { finishTopicsLoad = resolve })),
        }
        Object.defineProperty(controller, 'formController', { configurable: true, value: formController })
        Object.defineProperty(controller, 'topicsController', { configurable: true, value: topicsController })

        controller.openGeneration = 1
        const pendingOpen = controller.notifyChildControllers({
            creativeId: '456', canComment: true, openGeneration: 1,
        })
        await Promise.resolve()

        expect(formController.onChatWillOpen).toHaveBeenCalledWith({ creativeId: '456' })
        expect(formController.onPopupOpened).not.toHaveBeenCalled()

        finishTopicsLoad()
        await pendingOpen
        expect(formController.onPopupOpened).toHaveBeenCalledWith({
            creativeId: '456', canComment: true,
        })
    })

    test('clears stale contexts before awaiting topics and loads them after topics resolve', async () => {
	let finishTopicsLoad
	const topicsController = {
	    clearOverrideTopicId: jest.fn(),
	    currentTopicId: 'new-topic',
	    onPopupOpened: jest.fn(() => new Promise(resolve => { finishTopicsLoad = resolve })),
	}
	const contextsController = {
	    onChatWillOpen: jest.fn(),
	    onPopupOpened: jest.fn(),
	}
	Object.defineProperty(controller, 'topicsController', { configurable: true, value: topicsController })
	Object.defineProperty(controller, 'contextsController', { configurable: true, value: contextsController })

	controller.openGeneration = 1
	const pendingOpen = controller.notifyChildControllers({
	    creativeId: '456', canComment: true, openGeneration: 1,
	})
	await Promise.resolve()

	expect(contextsController.onChatWillOpen).toHaveBeenCalledWith({ creativeId: '456' })
	expect(contextsController.onPopupOpened).not.toHaveBeenCalled()

	finishTopicsLoad()
	await pendingOpen

	expect(contextsController.onPopupOpened).toHaveBeenCalledWith({ creativeId: '456' })
    })

    test('clears stale participants before awaiting topics and loads them after topics resolve', async () => {
        let finishTopicsLoad
        const topicsController = {
            clearOverrideTopicId: jest.fn(),
            currentTopicId: 'new-topic',
            onPopupOpened: jest.fn(() => new Promise(resolve => { finishTopicsLoad = resolve })),
        }
        const presenceController = {
            onChatWillOpen: jest.fn(),
            onPopupOpened: jest.fn(),
        }
        Object.defineProperty(controller, 'topicsController', { configurable: true, value: topicsController })
        Object.defineProperty(controller, 'presenceController', { configurable: true, value: presenceController })

        controller.openGeneration = 1
        const pendingOpen = controller.notifyChildControllers({
            creativeId: '456', canComment: true, openGeneration: 1,
        })
        await Promise.resolve()

        expect(presenceController.onChatWillOpen).toHaveBeenCalledWith({ creativeId: '456' })
        expect(presenceController.onPopupOpened).not.toHaveBeenCalled()

        finishTopicsLoad()
        await pendingOpen

        expect(presenceController.onPopupOpened).toHaveBeenCalledWith({ creativeId: '456' })
    })

    test('logout submit clears popup size and chat drafts from localStorage', () => {
        window.localStorage.setItem('commentsPopupSize', '{"w":300}')
        window.localStorage.setItem('collavre_chat_drafts_9', '{"77":{"text":"x","updatedAt":1}}')

        const formController = { discardDraft: jest.fn() }
        Object.defineProperty(controller, 'formController', {
            configurable: true,
            value: formController,
        })

        document.getElementById('logout-form').dispatchEvent(
            new Event('submit', { bubbles: true, cancelable: true }),
        )

        expect(formController.discardDraft).toHaveBeenCalledTimes(1)
        expect(window.localStorage.getItem('commentsPopupSize')).toBeNull()
        expect(window.localStorage.getItem('collavre_chat_drafts_9')).toBeNull()
    })

    test('mounted logout submit clears chat drafts', () => {
	chatDrafts.set('77', 'private draft')

	const formController = { discardDraft: jest.fn() }
	Object.defineProperty(controller, 'formController', {
	    configurable: true,
	    value: formController,
	})

	document.getElementById('mounted-logout-form').dispatchEvent(
	    new Event('submit', { bubbles: true, cancelable: true }),
	)

	expect(formController.discardDraft).toHaveBeenCalledTimes(1)
	expect(chatDrafts.get('77')).toBeNull()
    })

    test('logout submit discards drafts when the localStorage getter is denied', () => {
        const formController = { discardDraft: jest.fn() }
        Object.defineProperty(controller, 'formController', {
            configurable: true,
            value: formController,
        })
        const storageGetter = jest.spyOn(window, 'localStorage', 'get').mockImplementation(() => {
            throw new DOMException('Storage access denied', 'SecurityError')
        })

        try {
            chatDrafts.set('77', 'private draft')

            expect(() => document.getElementById('logout-form').dispatchEvent(
                new Event('submit', { bubbles: true, cancelable: true }),
            )).not.toThrow()

            expect(formController.discardDraft).toHaveBeenCalledTimes(1)
            expect(chatDrafts.get('77')).toBeNull()
        } finally {
            storageGetter.mockRestore()
        }
    })

})
