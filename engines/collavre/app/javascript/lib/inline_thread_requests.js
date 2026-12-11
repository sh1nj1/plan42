// What an inline thread asks of the server (see
// controllers/inline_threads_controller): posting into a thread, deciding a
// proposed revision, deleting a thread comment. Installed on the controller
// so its actions (inline-threads#applyProposal …) resolve here.

import csrfFetch from './api/csrf_fetch'
import { alertDialog, confirmDialog } from './utils/dialog'

const MAX_BLOCK_TEXT = 2000

class ThreadRequests {
  async submit(panel, block) {
    const input = panel.querySelector('.inline-thread-input')
    const content = input.value.trim()
    if (!content || panel.dataset.sending === 'true') return

    panel.dataset.sending = 'true'
    this.setStatus(panel, '')
    try {
      const response = await csrfFetch(this.storeTarget.dataset.commentsUrl, { method: 'POST', body: this.payload(panel, block, content) })
      if (!response.ok) return this.setStatus(panel, await this.errorOf(response, this.i18n.send_failed))

      input.value = ''
      this.state.drafts.delete(block.key)
      this.adopt(await response.text())
    } catch {
      this.setStatus(panel, this.i18n.send_failed)
    } finally {
      delete panel.dataset.sending
    }
  }

  payload(panel, block, content) {
    const body = new FormData()
    body.append('comment[content]', content)
    body.append('comment[quoted_comment_id]', this.element.dataset.commentId)
    body.append('comment[inline_anchor]', block.key)
    // Name the thread being continued: after an edit of the message the
    // block's key is no longer the one the thread was started with.
    const thread = this.threadAt(block)
    if (thread) body.append('comment[inline_root_id]', thread)
    body.append('comment[quoted_text]', block.text.slice(0, MAX_BLOCK_TEXT))
    if (panel.dataset.mode !== 'review') body.append('comment[review_type]', 'question')
    return body
  }

  // Show the saved comment now unless its broadcast already did.
  adopt(html) {
    const comment = this.parse(html)
    if (comment && !document.getElementById(comment.id)) this.storeTarget.append(comment)
  }

  parse(html) {
    const template = document.createElement('template')
    template.innerHTML = html.trim()
    return template.content.firstElementChild
  }

  setStatus(panel, message) {
    panel.querySelector('.inline-thread-status').textContent = message || ''
  }

  async errorOf(response, fallback) {
    try {
      const json = await response.json()
      return json.error || json.errors?.join(', ') || fallback
    } catch {
      return fallback
    }
  }

  async applyProposal(event) {
    const { url, stale } = event.currentTarget.dataset
    let force = stale === 'true'
    if (force && !(await confirmDialog(this.i18n.stale_confirm))) return

    let response = await this.decide(url, force)
    if (response.status === 409 && !force) {
      if (!(await confirmDialog(await this.errorOf(response, this.i18n.stale_confirm)))) return
      force = true
      response = await this.decide(url, force)
    }
    await this.settle(response, this.i18n.applied)
  }

  async rejectProposal(event) {
    await this.settle(await this.decide(event.currentTarget.dataset.url, false), this.i18n.rejected)
  }

  decide(url, force) {
    const body = new FormData()
    if (force) body.append('force', 'true')
    return csrfFetch(url, { method: 'POST', body })
  }

  // The decision comes back as the message rendered anew, so the page is
  // right even when the live update of it is late or lost.
  async settle(response, message) {
    if (!response.ok) return alertDialog(await this.errorOf(response, this.i18n.action_failed))

    const fresh = this.parse(await response.text())
    if (fresh?.id === this.element.id) this.element.replaceWith(fresh)
    this.toast(message)
  }

  async deleteComment(event) {
    const { url, confirmMessage } = event.currentTarget.dataset
    const comment = event.currentTarget.closest('.inline-thread-comment')
    if (!(await confirmDialog(confirmMessage, { danger: true }))) return

    const response = await csrfFetch(url, { method: 'DELETE' })
    if (!response.ok) return alertDialog(await this.errorOf(response, this.i18n.action_failed))

    comment.remove()
  }

  toast(message) {
    const bar = document.querySelector('[data-controller~="notice-bar"]')
    const controller = bar && this.application.getControllerForElementAndIdentifier(bar, 'notice-bar')
    controller?.toasts?.show(message)
  }
}

export function installThreadRequests(controller) {
  Object.getOwnPropertyNames(ThreadRequests.prototype).filter(name => name !== 'constructor').forEach((name) => {
    Object.defineProperty(controller.prototype, name, Object.getOwnPropertyDescriptor(ThreadRequests.prototype, name))
  })
  return controller
}
