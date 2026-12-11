/**
 * @jest-environment jsdom
 */

import { jest } from "@jest/globals"
import AvatarModelController from '../../comment_agent_model_controller'
import { Application } from '@hotwired/stimulus'
import RunOptionsController, { STORAGE_PREFIX } from '../run_options_controller'

const tick = (ms = 0) => new Promise((resolve) => setTimeout(resolve, ms))

describe('comments--run-options', () => {
  let application
  let popup

  const FIXTURE = `
    <div id="comments-popup">
      <div data-controller="comment-agent-model">
        <button type="button" data-thinking-toggle style="--thinking-level: 1">Agent default: low</button>
      </div>
      <div data-comments--list-target="list"></div>
      <form data-controller="comments--run-options" data-action="reset->comments--run-options#afterReset">
        <button type="button" data-comments--run-options-target="toggle"
                data-action="click->comments--run-options#toggle keydown->comments--run-options#keydown mousedown->comments--run-options#keepOpen touchstart->comments--run-options#keepOpen" aria-expanded="false">⚙</button>
        <div data-comments--run-options-target="panel" style="display:none">
          <select hidden name="comment[agent_run_options][reasoning_effort]" data-comments--run-options-target="effort" data-action="change->comments--run-options#change">
            <option value="">Agent default</option>
            <option value="high">high</option>
            <option value="max">max — Claude only</option>
          </select>
          <p>Chat → agent → local defaults</p><ul data-popup-list></ul>
        </div>
      </form>
    </div>`

  const form = () => popup.querySelector('form')
  const effort = () => popup.querySelector('select')
  const toggle = () => popup.querySelector('[data-comments--run-options-target="toggle"]')
  const switchTopic = (topicId, mainTopicId = null) => popup.dispatchEvent(
    new CustomEvent('comments--topics:change', { detail: { topicId, mainTopicId } })
  )

  beforeEach(async () => {
    localStorage.clear()
    document.body.dataset.currentUserId = '1'
    document.body.innerHTML = FIXTURE
    popup = document.getElementById('comments-popup')
    application = Application.start()
    application.register('comments--run-options', RunOptionsController)
    application.register('comment-agent-model', AvatarModelController)
    await tick()
  })

  afterEach(() => {
    application.stop()
    document.body.innerHTML = ''
    delete document.body.dataset.currentUserId
  })

  test('shows four battery levels for every effort without changing submitted values', () => {
    const controller = application.getControllerForElementAndIdentifier(form(), 'comments--run-options')
    const levels = { none: 0, minimal: 1, low: 1, medium: 2, high: 3, xhigh: 4, max: 4 }
    Object.entries(levels).forEach(([value, fill]) => {
      if (![...effort().options].some(option => option.value === value)) effort().add(new Option(value, value))
      controller.selectEffort(value)
      expect(toggle().style.getPropertyValue('--thinking-level')).toBe(`${fill}`)
      expect(toggle().classList.contains('active')).toBe(true)
      expect(popup.querySelector('[data-thinking-toggle]').style.getPropertyValue('--thinking-level')).toBe('1')
      expect(new FormData(form()).get('comment[agent_run_options][reasoning_effort]')).toBe(value)
      expect(popup.querySelector('[role="status"]')).toBeNull()
    })
    controller.selectEffort('')
    expect(toggle().style.getPropertyValue('--thinking-level')).toBe('0')
    expect(toggle().title).toBe('Agent default')
    expect(toggle().classList.contains('active')).toBe(false)
  })

  test('chat selection and topic restore never change the avatar default display', () => {
    const avatar = popup.querySelector('[data-thinking-toggle]')
    const original = avatar.outerHTML
    const controller = application.getControllerForElementAndIdentifier(form(), 'comments--run-options')
    switchTopic(7)
    controller.selectEffort('high')
    switchTopic(8)
    switchTopic(7)
    expect(effort().value).toBe('high')
    expect(avatar.outerHTML).toBe(original)
    expect(new FormData(form()).has('user[reasoning_effort]')).toBe(false)
  })

  test('isolates accounts and ignores legacy unscoped options', () => {
    localStorage.setItem(`${STORAGE_PREFIX}7`, JSON.stringify({ reasoning_effort: 'max' }))
    switchTopic(7)
    expect(effort().value).toBe('')
    effort().value = 'high'
    effort().dispatchEvent(new Event('change'))
    document.body.dataset.currentUserId = '2'
    switchTopic(7)
    expect(effort().value).toBe('')
    document.body.dataset.currentUserId = '1'
    switchTopic(7)
    expect(effort().value).toBe('high')
  })

  test('does not persist without a signed-in user', () => {
    delete document.body.dataset.currentUserId
    switchTopic(7)
    effort().value = 'high'
    effort().dispatchEvent(new Event('change'))
    expect(localStorage.length).toBe(0)
  })

  test('ignores stored model overrides', () => {
    localStorage.setItem(`${STORAGE_PREFIX}7:user:1`, JSON.stringify({ model: 'opus', reasoning_effort: 'high' }))
    switchTopic(7)
    expect(effort().value).toBe('high')
    expect(new FormData(form()).has('comment[agent_run_options][model]')).toBe(false)
  })

  test('opens the common list immediately and closes on the same button', async () => {
    toggle().click()
    expect(popup.querySelector('[data-popup-list]').children).toHaveLength(3)
    expect(popup.querySelector('select').hidden).toBe(true)
    await tick(30)
    toggle().dispatchEvent(new MouseEvent('mousedown', { bubbles: true }))
    expect(toggle().getAttribute('aria-expanded')).toBe('true')
    toggle().click()
    expect(popup.querySelector('[data-comments--run-options-target="panel"]').style.display).toBe('none')
  })

  test('selects a level directly, submits it and marks it when reopened', () => {
    switchTopic(7)
    toggle().click()
    popup.querySelectorAll('[data-popup-list] li')[1].click()
    expect(new FormData(form()).get('comment[agent_run_options][reasoning_effort]')).toBe('high')
    expect(toggle().getAttribute('aria-expanded')).toBe('false')
    toggle().click()
    expect(popup.querySelectorAll('[data-popup-list] li')[1].textContent).toBe('✓ high')
  })

  test('supports keyboard selection and escape without submitting the form', () => {
    toggle().click()
    toggle().dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowDown', bubbles: true }))
    toggle().dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }))
    expect(effort().value).toBe('high')
    toggle().click()
    toggle().dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }))
    expect(toggle().getAttribute('aria-expanded')).toBe('false')
  })

  test('closes on outside click', async () => {
    toggle().click()
    await tick(30)
    document.body.dispatchEvent(new MouseEvent('mousedown', { bubbles: true }))
    expect(toggle().getAttribute('aria-expanded')).toBe('false')
  })

  test('stays open and shows the resolved topic when the chat finishes loading', async () => {
    localStorage.setItem(`${STORAGE_PREFIX}8:user:1`, JSON.stringify({ reasoning_effort: 'high' }))
    const panel = popup.querySelector('[data-comments--run-options-target="panel"]')
    const items = () => Array.from(popup.querySelectorAll('[data-popup-list] li'), (item) => item.textContent)

    toggle().click()
    await tick(30)
    expect(items()[0]).toBe('✓ Agent default')

    switchTopic(8)
    expect(toggle().getAttribute('aria-expanded')).toBe('true')
    expect(panel.style.display).toBe('block')
    expect(items()).toEqual(['Agent default', '✓ high', 'max — Claude only'])

    // A closed panel is left alone until it is opened again.
    toggle().click()
    switchTopic(9)
    expect(panel.style.display).toBe('none')
    expect(toggle().getAttribute('aria-expanded')).toBe('false')
  })

  test('shows the usage ring and bar, labels the default limit, and ignores a previous topic response', async () => {
    popup.dataset.creativeId = '5'
    popup.querySelector('[data-popup-list]').insertAdjacentHTML('beforebegin', `
      <p data-comments--run-options-target="context" data-unavailable="Unavailable"
         data-default-limit="%{tokens} / %{limit} default (%{percent})"
         data-model-limit="%{tokens} / %{limit} (%{percent})"></p>
      <div data-comments--run-options-target="contextBar" hidden></div>
      <p data-comments--run-options-target="cumulative" data-unavailable="Unavailable"
         data-total="%{tokens} tokens (scale %{limit})"></p>
      <div data-comments--run-options-target="cumulativeBar" hidden></div>
    `)
    const context = popup.querySelector('[data-comments--run-options-target="context"]')
    const bar = popup.querySelector('[data-comments--run-options-target="contextBar"]')
    const cumulative = popup.querySelector('[data-comments--run-options-target="cumulative"]')
    const cumulativeBar = popup.querySelector('[data-comments--run-options-target="cumulativeBar"]')
    const originalFetch = global.fetch
    let resolveFirst
    global.fetch = jest.fn()
      .mockImplementationOnce(() => new Promise(resolve => { resolveFirst = resolve }))
      .mockResolvedValueOnce({ ok: true, json: async () => ({
        context_tokens: 16000, context_limit: 128000, default_context_limit: true,
        cumulative_tokens: 12000000, cumulative_limit: 10000000
      }) })
    try {
      switchTopic(7)
      switchTopic('', 8)
      await tick()
      expect(global.fetch.mock.calls[1][0]).toBe('/creatives/5/topics/8/token_usage')
      expect(context.textContent).toBe('16,000 / 128,000 default (12.5%)')
      expect(toggle().style.getPropertyValue('--context-progress')).toBe('12.5%')

      expect(bar.hidden).toBe(false)
      expect(bar.style.getPropertyValue('--context-progress')).toBe('12.5%')
      expect(cumulative.textContent).toBe('12,000,000 tokens (scale 10,000,000)')
      expect(cumulativeBar.hidden).toBe(false)
      expect(cumulativeBar.style.getPropertyValue('--context-progress')).toBe('100%')

      resolveFirst({ ok: true, json: async () => null })
      await tick()
      expect(toggle().style.getPropertyValue('--context-progress')).toBe('12.5%')
      await tick()
      switchTopic('', null)
      expect(context.textContent).toBe('Unavailable')
      expect(bar.hidden).toBe(true)
      expect(cumulative.textContent).toBe('Unavailable')
      expect(cumulativeBar.hidden).toBe(true)
      expect(toggle().style.getPropertyValue('--context-progress')).toBe('')
    } finally {
      global.fetch = originalFetch
    }
  })

  test('refreshes only for usage changes to the active topic, not for inserted messages', async () => {
    const controller = application.getControllerForElementAndIdentifier(form(), 'comments--run-options')
    const refresh = jest.spyOn(controller, 'refreshUsage')
    const notify = (topicId) => popup.dispatchEvent(
      new CustomEvent('comments--topics:token-usage-changed', { detail: { topicId } })
    )
    switchTopic('', 8)
    refresh.mockClear()

    popup.querySelector('[data-comments--list-target="list"]').prepend(document.createElement('div'))
    notify(7)
    await tick()
    expect(refresh).not.toHaveBeenCalled()

    notify(8)
    expect(refresh).toHaveBeenCalledTimes(1)
    switchTopic('9')
    refresh.mockClear()
    notify(8)
    notify(9)
    expect(refresh).toHaveBeenCalledTimes(1)

    form().remove()
    await tick()
    notify(9)
    expect(refresh).toHaveBeenCalledTimes(1)
  })

  test('remembers the choice per topic and restores it on switch', () => {
    switchTopic(7)
    effort().value = 'high'
    effort().dispatchEvent(new Event('change'))

    expect(JSON.parse(localStorage.getItem(`${STORAGE_PREFIX}7:user:1`)))
      .toEqual({ reasoning_effort: 'high' })
    expect(toggle().classList.contains('active')).toBe(true)

    switchTopic(8)
    expect(effort().value).toBe('')
    expect(toggle().classList.contains('active')).toBe(false)

    switchTopic(7)
    expect(effort().value).toBe('high')
  })

  test('refills the fields after the form resets itself on send', async () => {
    effort().value = 'max'
    effort().dispatchEvent(new Event('change'))

    form().reset()
    await tick()

    expect(effort().value).toBe('max')
  })

  test('reset clears the choice and its storage', () => {
    switchTopic(7)
    effort().value = 'max'
    effort().dispatchEvent(new Event('change'))
    toggle().click()
    popup.querySelector('[data-popup-list] li').click()

    expect(effort().value).toBe('')
    expect(localStorage.getItem(`${STORAGE_PREFIX}7:user:1`)).toBeNull()
  })

  test('the full-message view uses the main topic, so creatives do not share a choice', () => {
    switchTopic('', 100)
    effort().value = 'max'
    effort().dispatchEvent(new Event('change'))
    expect(JSON.parse(localStorage.getItem(`${STORAGE_PREFIX}100:user:1`)))
      .toEqual({ reasoning_effort: 'max' })

    // Another creative's full-message view starts from the agent defaults.
    switchTopic('', 200)
    expect(effort().value).toBe('')

    // Selecting the main topic explicitly shares the full-message choice.
    switchTopic(100, 100)
    expect(effort().value).toBe('max')
  })

  test('with no topic at all nothing is stored, but a send keeps the choice', async () => {
    effort().value = 'high'
    effort().dispatchEvent(new Event('change'))
    expect(localStorage.length).toBe(0)

    form().reset()
    await tick()
    expect(effort().value).toBe('high')

    switchTopic('', null)
    expect(effort().value).toBe('')
  })

  test('ignores unreadable storage and unknown stored efforts', () => {
    localStorage.setItem(`${STORAGE_PREFIX}9:user:1`, '{broken')
    switchTopic(9)
    expect(effort().value).toBe('')

    localStorage.setItem(`${STORAGE_PREFIX}10:user:1`, JSON.stringify({ reasoning_effort: 'turbo' }))
    switchTopic(10)
    expect(effort().value).toBe('')
  })

  test('keeps working when storage throws', () => {
    switchTopic(7)
    const setItem = Storage.prototype.setItem
    Storage.prototype.setItem = () => { throw new Error('denied') }
    try {
      effort().value = 'high'
      expect(() => effort().dispatchEvent(new Event('change'))).not.toThrow()
      expect(toggle().classList.contains('active')).toBe(true)
    } finally {
      Storage.prototype.setItem = setItem
    }
  })
})
