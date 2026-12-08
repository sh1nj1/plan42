/** @jest-environment jsdom */
import { jest } from '@jest/globals'
import ListController from '../list_controller'

let controller

beforeEach(() => {
  document.body.innerHTML = '<div id="messages"></div>'
  const list = document.querySelector('#messages')
  for (const id of ['7', '9', '11', '13']) {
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
  document.body.onmousedown = event => controller.handleTextSelectionStart(event)
  document.body.onmouseup = event => controller.handleTextSelectionEnd(event)
})

afterEach(() => {
  document.body.onmousedown = null
  document.body.onmouseup = null
  window.getSelection().removeAllRanges()
  document.body.innerHTML = ''
})

function clickMessageText(message, detail = 1) {
  message.querySelector('strong').dispatchEvent(new MouseEvent('click', { bubbles: true, detail }))
}

test('pointer clicks toggle immediately and stay in sync with checkboxes', () => {
  const first = document.querySelector('#comment_7')
  const second = document.querySelector('#comment_9')
  clickMessageText(first)
  expect([...controller.selection]).toEqual(['7'])
  clickMessageText(second)
  expect([...controller.selection]).toEqual(['7', '9'])

  expect(first.querySelector('input').checked).toBe(true)
  expect(first.classList.contains('selected-for-move')).toBe(true)
  expect(first.draggable).toBe(true)

  clickMessageText(first, 2)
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

test('clicking a source quote leaves message selection alone', () => {
  const message = document.querySelector('#comment_7')
  message.classList.add('comment-has-quote-source')
  message.querySelector('.comment-content').insertAdjacentHTML('beforeend', '<blockquote>Quoted text</blockquote>')

  message.querySelector('blockquote').click()

  expect(message.querySelector('input').checked).toBe(false)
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

function mouse(target, type, options = {}) {
  target.dispatchEvent(new MouseEvent(type, { bubbles: true, ...options }))
}

test.each([false, true])('selects each message in the range and preserves the text (backward: %s)', backward => {
  const first = document.querySelector('#comment_7 strong')
  const last = document.querySelector('#comment_11 strong')
  const start = backward ? last.firstChild : first.firstChild
  const end = backward ? first.firstChild : last.firstChild
  const textSelection = window.getSelection()

  document.querySelector('#comment_9 input').click()
  controller.updateSelectionActionBar.mockClear()
  mouse(start.parentElement, 'mousedown')
  textSelection.setBaseAndExtent(start, 3, end, 3)
  const selectedText = textSelection.toString()
  mouse(end.parentElement, 'mouseup')
  clickMessageText(first.closest('.comment-item'))

  expect([...controller.selection].sort()).toEqual(['11', '7', '9'])
  expect(document.querySelector('#comment_13 input').checked).toBe(false)
  expect(controller.updateSelectionActionBar).toHaveBeenCalledTimes(1)
  expect(textSelection.toString()).toBe(selectedText)
  expect(textSelection.anchorNode).toBe(start)
  expect(textSelection.focusNode).toBe(end)
})

test('adds a single message when the text drag ends outside the list', () => {
  const text = document.querySelector('strong')
  mouse(text, 'mousedown')
  window.getSelection().selectAllChildren(text)
  mouse(document.body, 'mouseup')

  expect([...controller.selection]).toEqual(['7'])
  expect(window.getSelection().toString()).toBe('Message')
})

test('only uses primary single-click gestures starting in the list outside editors', () => {
  const text = document.querySelector('strong')
  const editor = document.querySelector('[contenteditable]')
  window.getSelection().selectAllChildren(text)

  mouse(document.body, 'mousedown')
  mouse(text, 'mouseup')
  mouse(editor, 'mousedown')
  mouse(text, 'mouseup')
  mouse(text, 'mousedown', { detail: 2 })
  mouse(text, 'mouseup')
  mouse(text, 'mousedown', { button: 2 })
  mouse(text, 'mouseup', { button: 2 })
  expect(controller.selection.size).toBe(0)

  window.getSelection().collapse(text, 0)
  mouse(text, 'mousedown')
  mouse(text, 'mouseup')
  expect(controller.selection.size).toBe(0)
})

test('ignores whitespace, text outside the message bodies, and already selected rows', () => {
  const text = document.querySelector('strong')
  const textSelection = window.getSelection()
  text.textContent = '  Message'
  mouse(text, 'mousedown')
  textSelection.setBaseAndExtent(text.firstChild, 0, text.firstChild, 2)
  mouse(text, 'mouseup')
  expect(controller.selection.size).toBe(0)

  const outside = document.body.appendChild(document.createElement('p'))
  outside.textContent = 'Outside the message list'
  mouse(text, 'mousedown')
  textSelection.selectAllChildren(outside)
  mouse(outside, 'mouseup')
  expect(controller.selection.size).toBe(0)

  document.querySelector('#comment_7 input').click()
  controller.updateSelectionActionBar.mockClear()
  mouse(text, 'mousedown')
  textSelection.selectAllChildren(text)
  mouse(text, 'mouseup')
  expect([...controller.selection]).toEqual(['7'])
  expect(controller.updateSelectionActionBar).not.toHaveBeenCalled()
})

test('checkbox selection synchronizes even if the row is absent', () => {
  const checkbox = document.querySelector('input')
  controller.listTarget.append(checkbox)
  checkbox.click()
  expect([...controller.selection]).toEqual(['7'])
})
