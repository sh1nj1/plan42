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

const installed = new WeakSet()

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
  if (!form.textareaTarget.value) form.textareaTarget.value = text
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
    if (event?.commandSubmissionId) suspendReviewQuotes(this)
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
