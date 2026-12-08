// Slide chat quotes the slide on screen automatically (./slide_quote), so a
// review quote is nearly always active in its form. Editing an existing message
// or running a slash command must not pick that quote up: the edit would be
// committed as the quote's feedback, and a command would go out behind
// "> slide text" where it is no longer recognised. While either is in flight
// the quotes are set aside (ReviewQuotesStore#suspend) and brought back after.
//
// Installed on a form the first time a slide is quoted, by wrapping the form's
// own entry points, so forms outside the slide chat are untouched.
export const REVIEW_RESUMED_EVENT = 'comments--form:review-resumed'
const SUBMIT_SETTLED_EVENT = 'comments--form:submit-settled'

// Matches the server's command patterns (Comments::*Command: /\A\/name\b/), so
// a command typed straight into the textarea is recognised as well as one sent
// from the command menu's argument form.
const TYPED_COMMAND = /^\s*\/[a-z][\w-]*(?![\w-])/i

const installed = new WeakSet()

function isCommandSubmission(form, event) {
  return Boolean(event?.commandSubmissionId) || TYPED_COMMAND.test(form.textareaTarget.value)
}

function render(form) {
  form._renderReviewQuoteChips()
  form._updateSubmitButton()
}

// The command menu's argument form stashes what the textarea held (the active
// quote's feedback, or the overall comment) before putting the command there.
// It belongs to the review being set aside, not to the ordinary draft, so take
// it over: otherwise restoring the stash after the send would be overwritten
// by the review's older feedback on resume.
function takeStashedFeedback(form) {
  if (form._reviewStore.isEmpty || !form._stashedDraftBelongsToCurrentCreative()) return null
  const { draft } = form._drafts._stashedDraft
  form._drafts._stashedDraft = null
  return draft
}

export function suspendReviewQuotes(form, textareaValue = null) {
  if (form._reviewStore.suspend(textareaValue)) render(form)
}

// Text typed while a command is in flight. Draft saving is off while quotes
// are set aside, and settling the command resets the textarea, so it is kept
// here and handed to the review when the quotes come back.
const typedDuringCommand = new WeakMap()

// A typed command that failed stays in the textarea for a retry, the quotes
// still set aside: neither the draft (not saved while they are) nor the
// review's feedback would keep it. Clearing it, or sending something that is
// not a command, brings the review back.
const awaitingRetry = new WeakSet()

// A reset by the edit or command itself (cancelling the edit, or the reset
// handleSend makes after a successful send, flagged afterSubmission) keeps the
// set-aside review for resume. Any other reset drops it, even while a send is
// in flight (comment permission revoked, chat closed or switched, draft
// discarded): otherwise the slide could never be quoted again, drafts would
// stay unsaved, and the send's settling would bring the dropped review back.
const resettingOwnSubmission = new WeakSet()

function keepsReviewThroughReset(form, options) {
  return resettingOwnSubmission.has(form) || options?.afterSubmission === true
}

function discardSuspendedReview(form) {
  form._reviewStore.discardSuspended()
  typedDuringCommand.delete(form)
  awaitingRetry.delete(form)
}

function joinFeedback(feedback, typed) {
  return feedback ? `${feedback}\n${typed}` : typed
}

export function resumeReviewQuotes(form, typed = null) {
  awaitingRetry.delete(form)
  const saved = form._reviewStore.resume()
  if (saved === null) return
  // The textarea belongs to the review again: put back its saved feedback even
  // if cancelling an edit restored the ordinary draft first. That draft stays
  // in storage (drafts are not saved while quotes exist) and returns when the
  // review is sent.
  const text = typed === null ? saved : joinFeedback(saved, typed)
  form.textareaTarget.value = text
  if (typed !== null) form._reviewStore.saveTextarea(text)
  render(form)
  form.element.dispatchEvent(new CustomEvent(REVIEW_RESUMED_EVENT))
}

function keepFailedCommand(form, pending, event) {
  const failed = pending && event.detail?.failed && form._reviewStore.isSuspended
  if (!failed || !TYPED_COMMAND.test(form.textareaTarget.value)) return false
  awaitingRetry.add(form)
  return true
}

function resumeWithTextarea(form) {
  const text = form.textareaTarget.value
  resumeReviewQuotes(form, text.trim() ? text : null)
}

// Wrap one of the form's handlers. connect() binds handleSend / handleCancel
// and listens with the bound copy, so that listener is swapped for the wrapper.
function wrap(form, name, wrapper, button = null) {
  const original = form[name]
  const wrapped = wrapper(original).bind(form)
  form[name] = wrapped
  if (!button) return
  button.removeEventListener('click', original)
  button.addEventListener('click', wrapped)
}

// Cancelling an edit resets the form and brings the review back; any other
// reset drops a set-aside review (see keepsReviewThroughReset).
function wrapResets(form) {
  wrap(form, 'handleCancel', original => function (event) {
    resettingOwnSubmission.add(this)
    try {
      original.call(this, event)
    } finally {
      resettingOwnSubmission.delete(this)
    }
    resumeReviewQuotes(this)
  }, form.hasCancelTarget ? form.cancelTarget : null)
  wrap(form, 'resetForm', original => function (...args) {
    if (!keepsReviewThroughReset(this, args[0])) discardSuspendedReview(this)
    return original.apply(this, args)
  })
}

export function installReviewQuoteSuspension(form) {
  if (installed.has(form)) return
  installed.add(form)

  wrap(form, 'startEditing', original => function (...args) {
    suspendReviewQuotes(this, this.textareaTarget.value)
    return original.apply(this, args)
  })
  wrap(form, 'handleSend', original => function (event) {
    // A send already in flight turns this one away: leave the review as it is.
    if (this.sending) return original.call(this, event)
    if (isCommandSubmission(this, event)) {
      suspendReviewQuotes(this, takeStashedFeedback(this))
      if (this._reviewStore.isSuspended) {
        typedDuringCommand.set(this, { sent: this.textareaTarget.value, typed: null })
      }
    } else if (awaitingRetry.has(this)) {
      // The failed command was replaced with feedback: it goes to the review.
      resumeWithTextarea(this)
    }
    return original.call(this, event)
  }, form.submitTarget)
  form.textareaTarget.addEventListener('input', () => {
    const pending = typedDuringCommand.get(form)
    if (pending) pending.typed = form.textareaTarget.value
    // The failed command was cleared: the review takes the textarea back.
    else if (awaitingRetry.has(form) && !form.textareaTarget.value.trim()) resumeWithTextarea(form)
  })
  // An Ask question goes out through its own request, not handleSend's, so
  // announce it the same way: the slide on screen is then quoted again.
  wrap(form, '_sendQuestionQuote', original => function (...args) {
    const sent = original.apply(this, args)
    sent?.finally(() => {
      this.element.dispatchEvent(new CustomEvent(SUBMIT_SETTLED_EVENT, { detail: { submissionId: null } }))
    })
    return sent
  })
  wrapResets(form)
  // An edit or a command has gone out (or failed); a new edit keeps them aside.
  form.element.addEventListener(SUBMIT_SETTLED_EVENT, (event) => {
    if (form.editingId) return
    const pending = typedDuringCommand.get(form)
    typedDuringCommand.delete(form)
    if (keepFailedCommand(form, pending, event)) return
    const typed = pending?.typed?.trim() && pending.typed !== pending.sent ? pending.typed : null
    resumeReviewQuotes(form, typed)
  })
}
