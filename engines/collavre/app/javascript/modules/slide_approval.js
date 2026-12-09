// The slide view's Approve toggle for PDD decks (docs/features/pdd.md). A
// slide's progress is its approval, so the toggle is an ordinary progress
// update; the deck's approval rate comes from Pdd::Approval and is reloaded
// whenever any viewer changes an approval (PddApprovalChannel).
import csrfFetch from '../lib/api/csrf_fetch'
import { createSubscription } from '../services/cable'

const fill = (template, values) => template.replace(/%\{(\w+)\}/g, (match, key) => String(values[key]))

export class SlideApproval {
  constructor(root, { doc = document, subscribe = createSubscription } = {}) {
    this.root = root
    this.doc = doc
    this.subscribe = subscribe
    this.button = root.querySelector('#slide-approve-toggle')
    this.rate = root.querySelector('#slide-approval-rate')
    this.state = null
    this.refreshGeneration = 0
    this.slideId = null
  }

  // The slide view announces a server-rendered first slide before this module
  // listens, so that slide is read from the deck's markup. A nonzero initial
  // index shows the deck root until the requested slide loads, so there is
  // nothing to approve until the slide view announces it (modules/slide_view).
  start() {
    const view = this.doc.getElementById('slide-view')
    if (Number(view.dataset.initialIndex) === 0) this.slideId = view.dataset.slideIds.split(',')[0]
    this.doc.addEventListener('slide-view:changed', event => this.showing(event.detail?.id))
    this.button.addEventListener('click', () => this.toggle())
    // Catch up on changes made between the page render and subscription,
    // including the first slides generated after starting PDD.
    this.subscribe({ channel: 'Collavre::PddApprovalChannel', deck_id: this.root.dataset.deckId }, {
      connected: () => this.changed(),
      received: () => this.changed()
    })
    return this.refresh()
  }

  // Approval changes are also announced when slides are added, moved or
  // removed, so the slide view refetches its slides too (modules/slide_view).
  changed() {
    this.doc.dispatchEvent(new CustomEvent('slide-view:slides-changed'))
    return this.refresh()
  }

  showing(id) {
    this.slideId = id === undefined || id === null ? null : String(id)
    this.render()
  }

  async refresh() {
    const generation = ++this.refreshGeneration
    try {
      const response = await fetch(this.root.dataset.url, { headers: { Accept: 'application/json' }, credentials: 'same-origin' })
      if (!response.ok) return
      const state = await response.json()
      if (generation !== this.refreshGeneration) return
      this.state = state
      this.render()
    } catch {
      // Keep the last known state; the next change or slide reloads it.
    }
  }

  approved() {
    return this.state?.slides?.[this.slideId] === true
  }

  render() {
    if (!this.state) return
    const { dataset } = this.root
    this.root.hidden = this.state.total === 0
    this.rate.textContent = fill(dataset.rateLabel, this.state)
    const approvable = this.state.can_approve && Object.hasOwn(this.state.slides, this.slideId)
    this.button.hidden = !approvable
    const approved = this.approved()
    this.button.setAttribute('aria-pressed', String(approved))
    this.button.textContent = approved ? dataset.approvedLabel : dataset.approveLabel
    this.button.title = approved ? dataset.reopenTitle : dataset.approveTitle
  }

  async toggle() {
    if (this.button.disabled || !this.slideId) return
    this.button.disabled = true
    const body = new URLSearchParams({ 'creative[progress]': this.approved() ? '0' : '1', slide_approval: '1' })
    try {
      const response = await csrfFetch(`/creatives/${this.slideId}.json`, {
        method: 'PATCH', body, headers: { Accept: 'application/json' }
      })
      if (!response.ok) throw new Error(String(response.status))
      await this.refresh()
    } catch {
      // The slide may have changed (e.g. gained sub-slides): reload, then say so.
      await this.refresh()
      this.rate.textContent = this.root.dataset.failedLabel
    } finally {
      this.button.disabled = false
    }
  }
}

document.addEventListener('DOMContentLoaded', () => {
  const root = document.getElementById('slide-approval')
  if (root) new SlideApproval(root).start()
})
