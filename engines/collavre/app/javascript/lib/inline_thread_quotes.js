// What ties the inline threads of a message (see
// controllers/inline_threads_controller) to quotes: a passage selected in the
// message opens the thread of its block and travels with the next message
// posted there, and a message quoting a document (data-thread-host) carries
// one more thread, on the message as a whole, where its answer and the
// follow-ups go. Installed on the controller.

import { MESSAGE_KEY, resolveAnchor } from './inline_thread_blocks'
import { attach, attachToMessage, buildBadge, setPanelSelection } from './inline_thread_view'

class ThreadQuotes {
  get host() {
    return this.element.dataset.threadHost === 'true'
  }

  // A review in the thread of a document quote revises the document.
  reviewableAt(key) {
    return this.reviewable || (this.host && key === MESSAGE_KEY)
  }

  resolve(anchor) {
    return anchor === MESSAGE_KEY ? this.whole : resolveAnchor(anchor, this.blocks)
  }

  // The answer to one's own document quote opens its thread — that is where
  // the conversation goes on — unless the user has closed it.
  welcome(comment) {
    const own = this.element.dataset.userId === document.body.dataset.currentUserId
    if (own && this.host && !this.state.dismissed && this.blockOf(comment) === this.whole) this.openPanel(this.whole)
  }

  syncBadge(block, count, applied) {
    this.badges.get(block.key)?.remove()
    this.badges.delete(block.key)
    // A document quote always offers its thread, even before any answer.
    if (count === 0 && !(block.whole && this.host)) return

    const badge = buildBadge(this.i18n, count, applied)
    badge.addEventListener('click', () => this.togglePanel(block))
    if (block.whole) attachToMessage(this.content, badge)
    else attach(block.element, badge)
    this.badges.set(block.key, badge)
  }

  // ── Selection ──────────────────────────────────────────────────────

  // A passage selected in the message (see comment_controller): the thread
  // of its block opens, with the passage attached to the next message.
  // false when the selection is in no block, so the caller can fall back.
  quoteSelection({ node, text, ranges, type }) {
    const element = (node?.nodeType === 1 ? node : node?.parentElement)?.closest('[data-block-key]')
    const block = element && this.blocks?.find(candidate => candidate.element === element)
    if (!block) return false

    this.state.selections.set(block.key, { text, ranges })
    const panel = this.openPanel(block, type === 'question' ? 'ask' : 'review', { focus: true })
    this.showSelection(panel, block)
    return true
  }

  showSelection(panel, block) {
    setPanelSelection(panel, this.state.selections.get(block.key), this.i18n, () => {
      this.state.selections.delete(block.key)
      this.showSelection(panel, block)
    })
  }
}

export function installThreadQuotes(controller) {
  Object.getOwnPropertyNames(ThreadQuotes.prototype).filter(name => name !== 'constructor').forEach((name) => {
    Object.defineProperty(controller.prototype, name, Object.getOwnPropertyDescriptor(ThreadQuotes.prototype, name))
  })
  return controller
}
