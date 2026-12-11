/** @jest-environment jsdom */
import { jest } from '@jest/globals'
import CommentController from '../comment_controller'

// A passage selected in a chat message goes to the inline thread of its block
// (inline_threads_controller#quoteSelection); the chat input only takes it
// for a message that carries no threads.

let threads
let form
let controller

function mount({ threadable = true, taken = true } = {}) {
  document.body.innerHTML = `<div id="comments-popup"><div class="comment-item" data-comment-id="7">
      <div class="comment-content"><p>Alpha beta gamma</p></div>
      <button class="review-comment-btn" data-hint-text="Select first"></button>
    </div></div>`
  const element = document.querySelector('.comment-item')
  threads = { quoteSelection: jest.fn(() => taken) }
  form = { appendReviewQuote: jest.fn(), textareaTarget: document.createElement('textarea') }
  form.textareaTarget.scrollIntoView = jest.fn()
  controller = Object.create(CommentController.prototype)
  Object.defineProperties(controller, {
    element: { value: element },
    application: {
      value: {
        getControllerForElementAndIdentifier: (target, identifier) => {
          if (identifier === 'inline-threads') return threadable && target === element ? threads : null
          return identifier === 'comments--form' ? form : null
        },
      },
    },
  })
  return element
}

function select(element, start, end) {
  const text = element.querySelector('p').firstChild
  const range = document.createRange()
  range.setStart(text, start)
  range.setEnd(text, end)
  const selection = window.getSelection()
  selection.removeAllRanges()
  selection.addRange(range)
  return text
}

beforeEach(() => {
  jest.spyOn(window, 'requestAnimationFrame').mockImplementation((callback) => { callback(0); return 1 })
  Range.prototype.getBoundingClientRect = () => ({ left: 0, right: 10, top: 0, bottom: 10, width: 10, height: 10 })
})

afterEach(() => {
  controller._quotePopup?.destroy()
  document.body.innerHTML = ''
  delete Range.prototype.getBoundingClientRect
  jest.restoreAllMocks()
})

describe('picking an action for a selected passage', () => {
  test('opens the thread of the block it is in', () => {
    const text = select(mount(), 6, 10)
    controller.handleMouseUp()

    controller.pickQuoteAction('question')

    expect(threads.quoteSelection).toHaveBeenCalledWith({
      type: 'question', text: 'beta', ranges: [{ id: 7, start: 6, end: 10, text: 'beta' }], node: text,
    })
    expect(form.appendReviewQuote).not.toHaveBeenCalled()
    expect(window.getSelection().rangeCount).toBe(0)
  })

  test.each([
    ['the message carries no threads', { threadable: false }],
    ['the selection is in no block', { taken: false }],
  ])('goes to the chat input when %s', (_name, options) => {
    select(mount(options), 6, 10)
    controller.handleMouseUp()

    controller.pickQuoteAction('review')

    expect(form.appendReviewQuote).toHaveBeenCalledWith('7', 'beta', {
      type: 'review', ranges: [{ id: 7, start: 6, end: 10, text: 'beta' }],
    })
  })
})

describe('the review button of a message', () => {
  const press = () => controller.reviewClick({
    preventDefault: jest.fn(), currentTarget: document.querySelector('.review-comment-btn'),
  })

  test('asks for a revision in the thread of the selected block', () => {
    const text = select(mount(), 0, 5)

    press()

    expect(threads.quoteSelection).toHaveBeenCalledWith({
      type: 'review', text: 'Alpha', ranges: [{ id: 7, start: 0, end: 5, text: 'Alpha' }], node: text,
    })
    expect(form.appendReviewQuote).not.toHaveBeenCalled()
    expect(form.textareaTarget.scrollIntoView).not.toHaveBeenCalled()
  })

  test('falls back to the chat input for a message without threads', () => {
    select(mount({ threadable: false }), 0, 5)

    press()

    expect(form.appendReviewQuote).toHaveBeenCalledWith('7', 'Alpha', { ranges: [{ id: 7, start: 0, end: 5, text: 'Alpha' }] })
    expect(form.textareaTarget.scrollIntoView).toHaveBeenCalled()
  })
})
