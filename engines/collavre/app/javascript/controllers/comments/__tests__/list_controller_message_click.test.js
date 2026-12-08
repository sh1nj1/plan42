/** @jest-environment jsdom */
import { jest } from '@jest/globals'
import ListController from '../list_controller'

let controller

beforeEach(() => {
  document.body.innerHTML = '<div id="messages"></div>'
  const list = document.querySelector('#messages')
  for (const id of ['7', '9']) {
    list.insertAdjacentHTML('beforeend', `
<div class="comment-item" id="comment_${id}">
  <input type="checkbox" class="comment-select-checkbox" value="${id}">
  <div class="comment-content">
    <p><strong>Message</strong></p>
    <a href="#link">Link</a>
    <button type="button">Copy</button>
    <img alt="Attachment">
    <div contenteditable="true">Editing</div>
  </div>
</div>
    `)
  }

  controller = Object.create(ListController.prototype)
  Object.defineProperty(controller, 'listTarget', { value: list })
  controller.selection = new Set()
  controller.notifySelectionChange = jest.fn()
  controller.updateSelectionActionBar = jest.fn()
  list.addEventListener('click', event => controller.handleClick(event))
  list.addEventListener('change', event => controller.handleChange(event))
})

afterEach(() => {
  window.getSelection().removeAllRanges()
  document.body.innerHTML = ''
})

test('message clicks toggle independently and stay in sync with checkboxes', () => {
  document.querySelector('#comment_7 strong').click()
  document.querySelector('#comment_9 strong').click()
  expect([...controller.selection]).toEqual(['7', '9'])

  const first = document.querySelector('#comment_7')
  expect(first.querySelector('input').checked).toBe(true)
  expect(first.classList.contains('selected-for-move')).toBe(true)
  expect(first.draggable).toBe(true)

  first.querySelector('strong').click()
  expect([...controller.selection]).toEqual(['9'])
  expect(first.querySelector('input').checked).toBe(false)
  expect(first.draggable).toBe(false)
  document.querySelector('#comment_9 input').click()
  expect(controller.selection.size).toBe(0)
  expect(controller.updateSelectionActionBar).toHaveBeenCalledTimes(4)
})

test.each(['a', 'button', 'img', '[contenteditable]'])('clicking %s leaves selection alone', selector => {
  document.querySelector(selector).click()
  expect(controller.selection.size).toBe(0)
})

test('dragging to select text leaves message selection alone', () => {
  const text = document.querySelector('strong')
  window.getSelection().selectAllChildren(text)
  text.click()
  expect(controller.selection.size).toBe(0)
})

test('a handled click or content outside a message leaves selection alone', () => {
  const text = document.querySelector('strong')
  text.addEventListener('click', event => event.preventDefault())
  text.click()
  document.querySelector('.comment-item').click()
  document.querySelector('input').remove()
  text.parentElement.click()
  expect(controller.selection.size).toBe(0)
})


function clickText(id, detail) {
  document.querySelector(`#comment_${id} strong`).dispatchEvent(
    new MouseEvent('click', { bubbles: true, detail })
  )
}

describe('pointer clicks on message text', () => {
  beforeEach(() => jest.useFakeTimers())
  afterEach(() => jest.useRealTimers())

  test('rapid clicks on different messages select both after the double-click window', () => {
    clickText('7', 1)
    clickText('9', 1)
    expect(controller.selection.size).toBe(0)
    jest.runAllTimers()
    expect([...controller.selection]).toEqual(['7', '9'])
  })

  test('a second click on the same message cancels its pending toggle', () => {
    clickText('7', 1)
    window.getSelection().selectAllChildren(document.querySelector('#comment_7 strong'))
    clickText('7', 2)
    jest.runAllTimers()
    expect(controller.selection.size).toBe(0)
  })

  test('a subsequent checkbox click takes precedence over the pending toggle', () => {
    clickText('7', 1)
    document.querySelector('#comment_7 input').click()
    jest.runAllTimers()
    expect([...controller.selection]).toEqual(['7'])
  })

  test('removing a message before the timer runs discards the pending toggle', () => {
    clickText('7', 1)
    document.querySelector('#comment_7').remove()
    jest.runAllTimers()
    expect(controller.selection.size).toBe(0)
  })

  test('text selected before the timer runs prevents the toggle', () => {
    clickText('7', 1)
    window.getSelection().selectAllChildren(document.querySelector('#comment_7 strong'))
    jest.runAllTimers()
    expect(controller.selection.size).toBe(0)
  })
})
