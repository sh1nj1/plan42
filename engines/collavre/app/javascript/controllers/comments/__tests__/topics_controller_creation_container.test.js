/**
 * @jest-environment jsdom
 */

import { jest } from '@jest/globals'

// The add-topic button used to be rendered as the last child of the horizontally
// scrolling topic strip, so it drifted off-screen once enough topics existed.
// It now lives outside the strip, left of the topic-list button, and renderTopics
// only toggles it. These tests pin that it stays out of the strip, that the
// permission gate still applies, and that a re-render no longer wipes a name
// being typed.
jest.unstable_mockModule('../../../lib/utils/dialog', () => ({
  confirmDialog: jest.fn(),
  alertDialog: jest.fn(),
}))

const { Application } = await import('@hotwired/stimulus')
const TopicsController = (await import('../topics_controller')).default

const TOPICS = Array.from({ length: 12 }, (_, i) => ({ id: i + 1, name: `topic-${i + 1}` }))

describe('TopicsController create-button placement', () => {
  let application
  let container
  let controller

  beforeEach(() => {
    container = document.createElement('div')
    container.innerHTML = `
      <div id="topics" data-controller="comments--topics" data-action="keydown.ctrl+t@window->comments--topics#openTopicInputFromShortcut">
        <div class="comment-topics-bar">
          <div data-comments--topics-target="list" class="comment-topics-list"
               data-new-topic-placeholder="New Topic"></div>
          <span class="topic-creation-container"
                data-comments--topics-target="creationContainer" hidden></span>
          <button type="button" class="topic-list-btn"></button>
        </div>
      </div>
    `
    document.body.appendChild(container)

    application = Application.start()
    application.register('comments--topics', TopicsController)

    return new Promise((resolve) => setTimeout(resolve, 0)).then(() => {
      const element = document.getElementById('topics')
      controller = application.getControllerForElementAndIdentifier(element, 'comments--topics')
      controller.creativeIdValue = '42'
      controller.loadTopics = jest.fn()
    })
  })

  afterEach(() => {
    document.body.innerHTML = ''
    application.stop()
    jest.clearAllMocks()
  })

  describe('Ctrl+T', () => {
    const pressShortcut = (options = {}) => {
      const event = new KeyboardEvent('keydown', {
		key: 't', ctrlKey: true, bubbles: true, cancelable: true, ...options,
      })
      document.body.dispatchEvent(event)
      return event
    }

    beforeEach(() => {
      controller.renderTopics(TOPICS, true, true)
      controller.creationContainerTarget.checkVisibility = jest.fn(() => true)
    })

    test('opens the inline input and preserves its draft on a second press', () => {
      expect(pressShortcut().defaultPrevented).toBe(true)
      const input = controller.creationContainerTarget.querySelector('.topic-input')
      input.value = 'Draft topic'

      expect(pressShortcut().defaultPrevented).toBe(true)
      expect(document.activeElement).toBe(input)
      expect(input.value).toBe('Draft topic')
    })

    test.each([
      ['without permission', () => controller.renderTopics(TOPICS, false, false)],
      ['with chat hidden or collapsed', () => controller.creationContainerTarget.checkVisibility.mockReturnValue(false)],
      ['after switching chats', () => { controller.creativeIdValue = '77' }],
      ['while submitting', () => { controller.creating = true }],
      ['without a creation container', () => controller.creationContainerTarget.remove()],
    ])('ignores the shortcut %s', (_condition, arrange) => {
      arrange()
      expect(pressShortcut().defaultPrevented).toBe(false)
      expect(document.querySelector('.topic-input')).toBeNull()
    })

    test('ignores composing and plain T keypresses', () => {
      expect(pressShortcut({ isComposing: true }).defaultPrevented).toBe(false)
      expect(pressShortcut({ ctrlKey: false }).defaultPrevented).toBe(false)
      expect(document.querySelector('.topic-input')).toBeNull()
    })

    test('respects a handler that already consumed the shortcut', () => {
      document.body.addEventListener('keydown', event => event.preventDefault(), { once: true })
      pressShortcut()
      expect(document.querySelector('.topic-input')).toBeNull()
    })
  })

  test('renders the create button outside the scrolling strip, left of the topic-list button', () => {
    controller.renderTopics(TOPICS, true, true)

    expect(controller.listTarget.querySelector('.add-topic-btn')).toBeNull()

    const button = document.querySelector('.add-topic-btn')
    expect(button).not.toBeNull()

    const creation = button.closest('.topic-creation-container')
    expect(creation.hidden).toBe(false)
    expect(creation.previousElementSibling).toBe(controller.listTarget)
    expect(creation.nextElementSibling.classList.contains('topic-list-btn')).toBe(true)
  })

  test('hides and empties the container when the user cannot create topics', () => {
    controller.renderTopics(TOPICS, true, true)
    controller.renderTopics(TOPICS, false, false)

    const creation = controller.creationContainerTarget
    expect(creation.hidden).toBe(true)
    expect(creation.innerHTML).toBe('')
    expect(document.querySelector('.add-topic-btn')).toBeNull()
  })

  test('re-shows the button when permission is regained', () => {
    controller.renderTopics(TOPICS, false, false)
    controller.renderTopics(TOPICS, true, true)

    expect(controller.creationContainerTarget.hidden).toBe(false)
    expect(document.querySelector('.add-topic-btn')).not.toBeNull()
  })

  // A topic broadcast used to re-render the whole strip and destroy the open input.
  test('preserves an in-progress topic name across a re-render', () => {
    controller.renderTopics(TOPICS, true, true)
    controller.showInput({ preventDefault() {} })

    const input = controller.creationContainerTarget.querySelector('.topic-input')
    input.value = 'half-typed'

    controller.renderTopics([...TOPICS, { id: 99, name: 'from-broadcast' }], true, true)

    expect(controller.creationContainerTarget.querySelector('.topic-input')).toBe(input)
    expect(input.value).toBe('half-typed')
  })

  // createTopic keeps `creating` set across its loadTopics() await, so the
  // re-render it triggers must not mistake the submitted input for live typing.
  test('restores the add button after a successful creation', async () => {
    controller.renderTopics(TOPICS, true, true)
    controller.showInput({ preventDefault() {} })

    const input = controller.creationContainerTarget.querySelector('.topic-input')
    input.value = 'shipped'

    document.head.innerHTML = '<meta name="csrf-token" content="tok">'
    global.fetch = jest.fn().mockResolvedValue({
      ok: true,
      json: async () => ({ id: 99, name: 'shipped' }),
    })
    controller.flushSaveLastTopic = jest.fn()
    controller.loadTopics = jest.fn(async () => {
      controller.renderTopics([...TOPICS, { id: 99, name: 'shipped' }], true, true)
    })

    await controller.createTopic('shipped')

    expect(controller.creationContainerTarget.querySelector('.topic-input')).toBeNull()
    expect(document.querySelector('.add-topic-btn')).not.toBeNull()
  })

  test('publishes the read-only state with History topic selection', () => {
    const history = { id: 99, name: 'History', read_only: true }
    controller.topics = [history]
    controller.renderTopics([history], true, true)
    const listener = jest.fn()
    controller.element.addEventListener('comments--topics:change', listener)

    controller.selectTopic(history.id)

    expect(listener.mock.calls[0][0].detail).toMatchObject({
      topicId: history.id,
      readOnly: true,
    })
  })

  test('renders the server-provided shared cron badge inside a topic', () => {
    const cronBadge = '<span class="cron-badge-wrapper"><button class="creative-cron-badge">1</button></span>'

    controller.renderTopics([{ id: 1, name: 'Main', cron_badge_html: cronBadge }], true, true)

    expect(controller.listTarget.querySelector('.topic-tag[data-id="1"] .creative-cron-badge')).not.toBeNull()
  })

  test('preserves a dirty cron message when topics refresh', () => {
    const cronBadge = (message) => `
      <span class="cron-badge-wrapper">
        <span data-cron-key="topic-1">
          <textarea data-cron-badge-target="messageInput"
                    data-cron-saved-message="${message}">${message}</textarea>
        </span>
      </span>
    `
    controller.renderTopics([{ id: 1, name: 'Main', cron_badge_html: cronBadge('Saved message') }], true, true)
    controller.listTarget.querySelector('textarea').value = 'Half-typed message'

    controller.renderTopics([{ id: 1, name: 'Main', cron_badge_html: cronBadge('Server message') }], true, true)

    const input = controller.listTarget.querySelector('textarea')
    expect(input.value).toBe('Half-typed message')
    expect(input.dataset.cronSavedMessage).toBe('Server message')
  })

  test('uses a refreshed cron message when the local message is clean', () => {
    const cronBadge = (message) => `
      <span data-cron-key="topic-1">
        <textarea data-cron-badge-target="messageInput"
                  data-cron-saved-message="${message}">${message}</textarea>
      </span>
    `
    controller.renderTopics([{ id: 1, name: 'Main', cron_badge_html: cronBadge('Saved message') }], true, true)

    controller.renderTopics([{ id: 1, name: 'Main', cron_badge_html: cronBadge('Server message') }], true, true)

    expect(controller.listTarget.querySelector('textarea').value).toBe('Server message')
  })

  test('preserves an in-flight cron message save across topic refreshes', () => {
    const cronBadge = (message) => `
      <span data-cron-key="topic-1">
		<textarea data-cron-badge-target="messageInput"
			data-cron-saved-message="${message}">${message}</textarea>
		<button data-action="click->cron-badge#saveMessage">Save</button>
      </span>
    `
    controller.renderTopics([{ id: 1, name: 'Main', cron_badge_html: cronBadge('Saved message') }], true, true)
    const task = controller.listTarget.querySelector('[data-cron-key="topic-1"]')
    const input = task.querySelector('textarea')
    task.dataset.cronSaveOperation = '42'
    input.value = 'Submitted message'
    input.disabled = true
    task.querySelector('button').disabled = true

    controller.renderTopics([{ id: 1, name: 'Main', cron_badge_html: cronBadge('Server message') }], true, true)

    const replacementTask = controller.listTarget.querySelector('[data-cron-key="topic-1"]')
    expect(replacementTask.dataset.cronSaveOperation).toBe('42')
    expect(replacementTask.querySelector('textarea').value).toBe('Submitted message')
    expect(replacementTask.querySelector('textarea').disabled).toBe(true)
    expect(replacementTask.querySelector('button').disabled).toBe(true)
  })

  test('preserves an in-flight cron deletion across topic refreshes', () => {
		const cronBadge = (message) => `
			<span data-cron-key="topic-1">
				<textarea data-cron-badge-target="messageInput"
					data-cron-saved-message="${message}">${message}</textarea>
				<button data-action="click->cron-badge#destroy">Delete</button>
			</span>
		`
		controller.renderTopics([{ id: 1, name: 'Main', cron_badge_html: cronBadge('Saved message') }], true, true)
		const task = controller.listTarget.querySelector('[data-cron-key="topic-1"]')
		task.dataset.cronDeleteOperation = '84'
		task.querySelector('button').disabled = true

		controller.renderTopics([{ id: 1, name: 'Main', cron_badge_html: cronBadge('Server message') }], true, true)

		const replacementTask = controller.listTarget.querySelector('[data-cron-key="topic-1"]')
		expect(replacementTask.dataset.cronDeleteOperation).toBe('84')
		expect(replacementTask.querySelector('textarea').value).toBe('Server message')
		expect(replacementTask.querySelector('button').disabled).toBe(true)
  })

  test('does not restore a dirty cron message after edit access is lost', () => {
    const editableBadge = `
      <span data-cron-key="topic-1">
        <textarea data-cron-badge-target="messageInput"
                  data-cron-saved-message="Saved message">Saved message</textarea>
      </span>
    `
    const readOnlyBadge = `
      <span data-cron-key="topic-1"><span class="cron-task-message">Server message</span></span>
    `
    controller.renderTopics([{ id: 1, name: 'Main', cron_badge_html: editableBadge }], true, true)
    controller.listTarget.querySelector('textarea').value = 'Half-typed message'

    controller.renderTopics([{ id: 1, name: 'Main', cron_badge_html: readOnlyBadge }], false, false)
    controller.renderTopics([{ id: 1, name: 'Main', cron_badge_html: readOnlyBadge }], false, false)

    expect(controller.listTarget.querySelector('textarea')).toBeNull()
    expect(controller.listTarget.querySelector('.cron-task-message').textContent).toBe('Server message')
  })

  test('dispatches token usage notifications without reloading topics', () => {
    const listener = jest.fn()
    container.addEventListener('comments--topics:token-usage-changed', listener)

    controller.handleTopicMessage({ action: 'token_usage_changed', topic_id: 42 })

    expect(listener).toHaveBeenCalledTimes(1)
    expect(listener.mock.calls[0][0].detail.topicId).toBe(42)
    expect(controller.loadTopics).not.toHaveBeenCalled()
  })

  test('reloads topics when a cron change is broadcast', () => {
    const refetch = jest.fn()
    const invalidate = jest.fn()
    document.addEventListener('creative-sync:refetch', refetch)
    document.addEventListener('workspace-tree:invalidate', invalidate)

    controller.handleTopicMessage({ action: 'cron_changed' })

    expect(controller.loadTopics).toHaveBeenCalled()
    expect(refetch).toHaveBeenCalledTimes(1)
    expect(invalidate).toHaveBeenCalledTimes(1)
    document.removeEventListener('creative-sync:refetch', refetch)
    document.removeEventListener('workspace-tree:invalidate', invalidate)
  })

  test('reloads a cached newly created cron topic to render its badge', () => {
    controller.topics = [{ id: 2, name: 'Scheduled topic' }]
    controller.loadTopics.mockImplementation(() => { controller.topics = [] })
    const renderTopics = jest.spyOn(controller, 'renderTopics')

    controller.handleTopicMessage({
      action: 'created',
      topic: { id: 2, name: 'Scheduled topic' },
      cron_changed: true,
    })

    expect(controller.loadTopics).toHaveBeenCalled()
    expect(renderTopics).not.toHaveBeenCalled()
  })

  test('does not select or edit a topic when its cron badge is clicked', () => {
    controller.currentTopicId = '1'
    const selectTopic = jest.spyOn(controller, 'selectTopic')
    const wrapper = document.createElement('span')
    wrapper.className = 'cron-badge-wrapper'
    const button = document.createElement('button')
    wrapper.appendChild(button)

    controller.select({ target: button, currentTarget: { dataset: { id: '1' } } })

    expect(selectTopic).not.toHaveBeenCalled()
  })

  // Alt+Left/Right chat navigation switches creatives without blurring the input,
  // so a preserved draft would otherwise be posted to the wrong creative.
  test('drops an in-progress topic name when the creative changes', () => {
    controller.renderTopics(TOPICS, true, true)
    controller.showInput({ preventDefault() {} })
    controller.creationContainerTarget.querySelector('.topic-input').value = 'for-42'

    controller.creativeIdValue = '77'
    controller.renderTopics(TOPICS, true, true)

    expect(controller.creationContainerTarget.querySelector('.topic-input')).toBeNull()
    expect(document.querySelector('.add-topic-btn')).not.toBeNull()
  })

  // The container is static markup, but rendering must not throw if a caller
  // mounts the controller on a stripped-down strip.
  test('no-ops when the container is absent', () => {
    controller.creationContainerTarget.remove()

    expect(() => controller.renderTopics(TOPICS, true, true)).not.toThrow()
    expect(() => controller.showInput({ preventDefault() {} })).not.toThrow()
    expect(controller.listTarget.querySelector('.topic-tag[data-id="12"]')).not.toBeNull()
  })
})
