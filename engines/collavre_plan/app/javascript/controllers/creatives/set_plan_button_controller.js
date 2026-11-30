import { Controller } from '@hotwired/stimulus'

// Opens the set-plan modal from the creative toolbar button. The button lives
// outside the modal controller's scope, so it signals via a document event
// instead of an inline onclick (blocked by the CSP script-src policy).
export default class extends Controller {
  open(event) {
    event.preventDefault()
    document.dispatchEvent(new CustomEvent('plan:open-modal'))
  }
}
