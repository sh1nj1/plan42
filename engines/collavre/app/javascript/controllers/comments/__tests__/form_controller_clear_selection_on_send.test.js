/**
 * @jest-environment jsdom
 */

import { jest } from '@jest/globals'
import { Application } from '@hotwired/stimulus'
import FormController from '../form_controller'

// A plain click selects a chat message, so messages get selected by accident.
// Sending a message must drop that selection (and its action bar).
describe('FormController - clears message selection on send', () => {
  let application
  let container
  let controller
  let listController
  // The duplicate-send guard is module-scoped and keyed by creative, and these
  // sends never settle, so each test needs a creative of its own.
  let creativeSeq = 0

  const FIXTURE = `
    <div id="comments-popup"
         data-controller="comments--form"
         data-review-feedback-placeholder="Write feedback for this quote..."
         data-review-summary-placeholder="Overall comment (optional)..."
         data-review-add-quote="+ Add"
         data-review-send="Send review"
         data-review-send-question="Send question"
         data-review-type-review="💬"
         data-review-type-question="❓"
         data-review-type-review-label="Review"
         data-review-type-question-label="Question">
      <form data-comments--form-target="form">
        <input type="hidden" name="comment[quoted_comment_id]" data-comments--form-target="quotedCommentId" value="" />
        <input type="hidden" name="comment[quoted_text]" data-comments--form-target="quotedText" value="" />
        <div data-comments--form-target="quoteIndicator" style="display:none;">
          <span data-comments--form-target="quoteIndicatorText"></span>
        </div>
        <div class="review-quotes-container" data-comments--form-target="reviewQuotesContainer" style="display:none;"></div>
        <textarea data-comments--form-target="textarea" rows="2"></textarea>
        <input type="checkbox" data-comments--form-target="privateCheckbox" />
        <button type="submit" data-comments--form-target="submit">Send</button>
        <button data-comments--form-target="cancel" style="display:none;">Cancel</button>
        <button data-comments--form-target="moveButton" style="display:none;">Move</button>
        <button data-comments--form-target="searchButton" style="display:none;">Search</button>
        <button data-comments--form-target="voiceButton" style="display:none;">Voice</button>
        <input type="file" data-comments--form-target="imageInput" style="display:none;" />
        <button data-comments--form-target="imageButton" style="display:none;">Image</button>
        <div data-comments--form-target="attachmentList"></div>
      </form>
    </div>`

  beforeEach(async () => {
    const meta = document.createElement('meta')
    meta.name = 'csrf-token'
    meta.content = 'test-token'
    document.head.appendChild(meta)

    if (!global.DataTransfer) {
      global.DataTransfer = class {
        constructor() {
          this.files = []
          this.items = { add: (file) => this.files.push(file) }
        }
      }
    }

    container = document.createElement('div')
    container.innerHTML = FIXTURE
    document.body.appendChild(container)

    application = Application.start()
    application.register('comments--form', FormController)
    await new Promise((r) => setTimeout(r, 50))
    controller = application.getControllerForElementAndIdentifier(
      container.querySelector('#comments-popup'),
      'comments--form',
    )
    controller.creativeId = `clear-selection-${++creativeSeq}`
    controller.currentTopicId = '10073'

    listController = { selection: new Set(), clearSelection: jest.fn() }
    Object.defineProperty(controller, 'listController', { get: () => listController, configurable: true })
    global.fetch = jest.fn(() => new Promise(() => {}))
  })

  afterEach(() => {
    application.stop()
    document.body.removeChild(container)
    document.querySelectorAll('meta[name="csrf-token"]').forEach((meta) => meta.remove())
  })

  const send = () => controller.handleSend(new Event('click', { cancelable: true }))

  test('sending a message clears the selected messages', () => {
    listController.selection.add('1')
    controller.textareaTarget.value = 'hello'

    send()

    expect(global.fetch).toHaveBeenCalledTimes(1)
    expect(listController.clearSelection).toHaveBeenCalledTimes(1)
  })

  test('sending with nothing selected leaves the list untouched', () => {
    controller.textareaTarget.value = 'hello'

    send()

    expect(global.fetch).toHaveBeenCalledTimes(1)
    expect(listController.clearSelection).not.toHaveBeenCalled()
  })

  test('an empty send that is rejected keeps the selection', () => {
    listController.selection.add('1')
    controller.textareaTarget.value = '   '

    send()

    expect(global.fetch).not.toHaveBeenCalled()
    expect(listController.clearSelection).not.toHaveBeenCalled()
  })

  test('sending without a list controller does not throw', () => {
    listController = null
    controller.textareaTarget.value = 'hello'

    expect(send).not.toThrow()
    expect(global.fetch).toHaveBeenCalledTimes(1)
  })

  test('sending a question quote clears the selected messages', () => {
    listController.selection.add('1')
    controller.appendReviewQuote('55', 'quoted text', { type: 'question' })
    controller.textareaTarget.value = 'why?'

    send()

    expect(global.fetch).toHaveBeenCalledTimes(1)
    expect(listController.clearSelection).toHaveBeenCalledTimes(1)
  })
})
