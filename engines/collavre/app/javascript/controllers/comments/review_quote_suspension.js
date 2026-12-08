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

export function suspendReviewQuotes(form, textareaValue = null) {
  if (form._reviewStore.suspend(textareaValue)) render(form)
}

export function resumeReviewQuotes(form) {
  const text = form._reviewStore.resume()
  if (text === null) return
  // The textarea belongs to the review again: put back its saved feedback even
  // if cancelling an edit restored the ordinary draft first. That draft stays
  // in storage (drafts are not saved while quotes exist) and returns when the
  // review is sent.
  form.textareaTarget.value = text
  render(form)
  form.element.dispatchEvent(new CustomEvent(REVIEW_RESUMED_EVENT))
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

export function installReviewQuoteSuspension(form) {
  if (installed.has(form)) return
  installed.add(form)

  wrap(form, 'startEditing', original => function (...args) {
    suspendReviewQuotes(this, this.textareaTarget.value)
    return original.apply(this, args)
  })
  wrap(form, 'handleSend', original => function (event) {
    if (isCommandSubmission(this, event)) suspendReviewQuotes(this)
    return original.call(this, event)
  }, form.submitTarget)
  wrap(form, 'handleCancel', original => function (event) {
    original.call(this, event)
    resumeReviewQuotes(this)
  }, form.hasCancelTarget ? form.cancelTarget : null)
  // An edit or a command has gone out (or failed); a new edit keeps them aside.
  form.element.addEventListener(SUBMIT_SETTLED_EVENT, () => {
    if (!form.editingId) resumeReviewQuotes(form)
  })
}
