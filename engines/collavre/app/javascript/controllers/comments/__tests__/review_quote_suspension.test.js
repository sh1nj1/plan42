/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'
import ReviewQuotesStore from '../review_quotes_store'
import {
  installReviewQuoteSuspension,
  resumeReviewQuotes,
  suspendReviewQuotes,
  REVIEW_RESUMED_EVENT,
} from '../review_quote_suspension'

function buildForm({ cancel = true } = {}) {
  const element = document.createElement('form')
  const submitTarget = document.createElement('button')
  const cancelTarget = document.createElement('button')
  element.append(submitTarget, cancelTarget)
  const form = {
    element,
    submitTarget,
    cancelTarget,
    hasCancelTarget: cancel,
    editingId: null,
    textareaTarget: document.createElement('textarea'),
    _reviewStore: new ReviewQuotesStore(),
    _renderReviewQuoteChips: jest.fn(),
    _updateSubmitButton: jest.fn(),
    _drafts: { _stashedDraft: null },
    _stashedDraftBelongsToCurrentCreative() { return Boolean(this._drafts._stashedDraft) },
    calls: [],
  }
  form.startEditing = function ({ id, content }) {
    this.calls.push(['edit', this._reviewStore.isEmpty])
    this.editingId = id
    this.textareaTarget.value = content
  }
  form.handleSend = function (event) {
    this.calls.push(['send', this._reviewStore.isEmpty, event?.commandSubmissionId || null])
  }.bind(form)
  form.handleCancel = function () {
    this.calls.push(['cancel'])
    this.editingId = null
    this.textareaTarget.value = ''
  }.bind(form)
  // As connect() does: listen with the bound handlers.
  submitTarget.addEventListener('click', form.handleSend)
  cancelTarget.addEventListener('click', form.handleCancel)
  return form
}

function quote(form, feedback = '') {
  form._reviewStore.add(null, 'Slide two', { type: 'review', creativeId: 11 })
  form.textareaTarget.value = feedback
}

const settle = form => form.element.dispatchEvent(new CustomEvent('comments--form:submit-settled'))

describe('review quote suspension', () => {
  test('suspend and resume do nothing without quotes', () => {
    const form = buildForm()
    suspendReviewQuotes(form)
    resumeReviewQuotes(form)
    expect(form._renderReviewQuoteChips).not.toHaveBeenCalled()
  })

  test('an edit sets the quotes aside until it goes out', () => {
    const form = buildForm()
    const resumed = jest.fn()
    form.element.addEventListener(REVIEW_RESUMED_EVENT, resumed)
    installReviewQuoteSuspension(form)
    installReviewQuoteSuspension(form)
    quote(form, 'Shorten it')

    form.startEditing({ id: 7, content: 'Old message' })
    expect(form.calls).toEqual([['edit', true]])
    expect(form.textareaTarget.value).toBe('Old message')

    settle(form)
    expect(form._reviewStore.isSuspended).toBe(true)

    form.editingId = null
    form.textareaTarget.value = ''
    settle(form)
    expect(form._reviewStore.quotes).toHaveLength(1)
    expect(form.textareaTarget.value).toBe('Shorten it')
    expect(resumed).toHaveBeenCalledTimes(1)
  })

  test('cancelling an edit brings the quotes back', () => {
    const form = buildForm()
    installReviewQuoteSuspension(form)
    quote(form)
    form.startEditing({ id: 7, content: 'Old message' })

    form.cancelTarget.click()

    expect(form.calls.map(call => call[0])).toEqual(['edit', 'cancel'])
    expect(form._reviewStore.quotes).toHaveLength(1)
  })

  test('a command clicked through the submit button goes out without the quotes', () => {
    const form = buildForm()
    installReviewQuoteSuspension(form)
    quote(form, 'Shorten it')
    form.textareaTarget.value = '/tool_name arg'
    const mark = event => { event.commandSubmissionId = 'cmd-1' }
    form.submitTarget.addEventListener('click', mark, { capture: true, once: true })

    form.submitTarget.click()

    expect(form.calls).toEqual([['send', true, 'cmd-1']])
    form.textareaTarget.value = 'restored draft'
    settle(form)
    expect(form._reviewStore.quotes).toHaveLength(1)
    // The review owns the textarea again; the ordinary draft stays in storage.
    expect(form.textareaTarget.value).toBe('')
  })

  test('cancelling an edit puts the feedback back over a restored ordinary draft', () => {
    const form = buildForm()
    form.handleCancel = function () {
      this.calls.push(['cancel'])
      this.editingId = null
      this.textareaTarget.value = 'ordinary draft' // handleCancel -> _restoreDraft()
    }.bind(form)
    installReviewQuoteSuspension(form)
    quote(form, 'Shorten it')
    form.startEditing({ id: 7, content: 'Old message' })

    form.handleCancel(new Event('click'))

    expect(form.textareaTarget.value).toBe('Shorten it')
    expect(form._reviewStore.activeQuote.feedback).toBe('Shorten it')
  })

  test.each(['/compress', '  /topic "Plan"', '/cal tomorrow 3pm', '/tool-name'])(
    'a typed command %p goes out without the quotes',
    (command) => {
      const form = buildForm({ cancel: false })
      installReviewQuoteSuspension(form)
      quote(form)
      form.textareaTarget.value = command

      form.handleSend(new KeyboardEvent('keydown', { key: 'Enter' }))

      expect(form.calls).toEqual([['send', true, null]])
    },
  )

  test.each(['Fix /path here', '/ not a command', '//comment', '/1st'])(
    'text %p that is not a command keeps the quotes',
    (text) => {
      const form = buildForm({ cancel: false })
      installReviewQuoteSuspension(form)
      quote(form)
      form.textareaTarget.value = text

      form.handleSend(new Event('click'))

      expect(form.calls).toEqual([['send', false, null]])
    },
  )

  test('a plain send keeps the quotes', () => {
    const form = buildForm({ cancel: false })
    installReviewQuoteSuspension(form)
    quote(form)

    form.handleSend(new Event('click'))

    expect(form.calls).toEqual([['send', false, null]])
  })

  describe('text typed while a command is in flight', () => {
    const type = (form, text) => {
      form.textareaTarget.value = text
      form.textareaTarget.dispatchEvent(new Event('input'))
    }

    test.each([
      ['', 'New thought', 'New thought'],
      ['Shorten it', 'New thought', 'Shorten it\nNew thought'],
    ])('feedback %p plus typed %p resumes as %p', (feedback, typed, expected) => {
      const form = buildForm()
      installReviewQuoteSuspension(form)
      quote(form, feedback)
      form._reviewStore.saveTextarea(feedback)
      form.textareaTarget.value = '/compress'
      form.submitTarget.click()
      type(form, typed)
      form.textareaTarget.value = '' // the send resets the form

      settle(form)

      expect(form.textareaTarget.value).toBe(expected)
      expect(form._reviewStore.activeQuote.feedback).toBe(expected)
    })

    test.each([
      ['untouched', null],
      ['left as the command', '/compress'],
      ['blank', '   '],
    ])('is ignored when %s', (_label, typed) => {
      const form = buildForm()
      installReviewQuoteSuspension(form)
      quote(form, 'Shorten it')
      form._reviewStore.saveTextarea('Shorten it')
      form.textareaTarget.value = '/compress'
      form.submitTarget.click()
      if (typed !== null) type(form, typed)

      settle(form)

      expect(form.textareaTarget.value).toBe('Shorten it')
    })

    test('typing outside a command is not tracked', () => {
      const form = buildForm()
      installReviewQuoteSuspension(form)
      quote(form, 'Shorten it')
      type(form, 'Shorten it more')
      form.startEditing({ id: 7, content: 'Old message' })
      form.editingId = null

      settle(form)

      expect(form.textareaTarget.value).toBe('Shorten it more')
    })

    test('a command with no quotes to set aside is not tracked', () => {
      const form = buildForm()
      installReviewQuoteSuspension(form)
      form.textareaTarget.value = '/compress'
      form.submitTarget.click()
      type(form, 'Hello')

      settle(form)

      expect(form.textareaTarget.value).toBe('Hello')
      expect(form._reviewStore.isEmpty).toBe(true)
    })
  })
})
