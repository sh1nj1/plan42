import { Controller } from '@hotwired/stimulus'
import { renderCommentMarkdown } from '../lib/utils/markdown'
import { installThreadRequests } from '../lib/inline_thread_requests'
import { installThreadReveal } from '../lib/inline_thread_reveal'
import { installThreadQuotes } from '../lib/inline_thread_quotes'
import { MESSAGE_KEY, UI_CLASS, byAge, collectBlocks, messageBlock, threadAnchors, threadOf } from '../lib/inline_thread_blocks'
import {
  attach, buildDetached, buildPanel, buildToolbar, hostOf, modesFor, placePanel, setPanelCount, setPanelMode,
} from '../lib/inline_thread_view'

const DOTS = '<span class="streaming-dots"><span>.</span><span>.</span><span>.</span></span>'

// Open panels, drafts and pending selections per message. A live update replaces the whole
// message element, and with it this controller; the thread the user is in
// must come back the way they left it.
const STATES = new Map()

function stateFor(id) {
  if (!STATES.has(id)) STATES.set(id, { open: new Set(), drafts: new Map(), modes: new Map(), selections: new Map() })
  return STATES.get(id)
}

export function resetInlineThreadStates() {
  STATES.clear()
}

// Inline threads of one chat message (data-controller="inline-threads" on the
// .comment-item). Each block of the rendered message offers "ask" / "review",
// as does a passage selected in it; a thread opens right under its block, and
// its comments — rendered by the server into the hidden store, live ones
// appended there by Turbo — are filed under the block their anchor resolves
// to. A message quoting a document (data-thread-host) also carries one thread
// on the message as a whole, where its answer and the follow-ups go.
class InlineThreadsController extends Controller {
  static targets = ['store', 'comment']

  initialize() {
    this.blocks = null
    this.panels = new Map()
    this.badges = new Map()
    this.known = new WeakSet()
  }

  connect() {
    this.content = Array.from(this.element.children).find(child => child.classList.contains('comment-content'))
    if (!this.content || !this.hasStoreTarget) return

    this.i18n = JSON.parse(this.storeTarget.dataset.i18n || '{}')
    this.state = stateFor(this.element.dataset.commentId)
    this.observer = new MutationObserver(records => this.rerendered(records))
    this.onHover = this.onHover.bind(this)
    this.onLeave = this.onLeave.bind(this)
    this.content.addEventListener('mouseover', this.onHover)
    this.content.addEventListener('mouseleave', this.onLeave)
    this.content.addEventListener('click', this.onHover) // touch screens have no hover
    this.observe()
    this.scheduleDecorate()
  }

  disconnect() {
    this.observer?.disconnect()
    this.content?.removeEventListener('mouseover', this.onHover)
    this.content?.removeEventListener('mouseleave', this.onLeave)
    this.content?.removeEventListener('click', this.onHover)
    if (this.frame) cancelAnimationFrame(this.frame)
    this.frame = null
  }

  get reviewable() {
    return this.element.dataset.aiUser === 'true'
  }

  observe() {
    this.observer.observe(this.content, { childList: true })
  }

  // Our own DOM writes must not read as "the message was re-rendered" — and
  // must not swallow a re-render that is still waiting to be reported.
  mutate(change) {
    const pending = this.observer.takeRecords()
    if (pending.length > 0) this.rerendered(pending)
    this.observer.disconnect()
    try {
      change()
    } finally {
      this.observe()
    }
  }

  // A re-render of the message throws away the panels inside it: the thread
  // comments they were showing go back to the store, then everything is
  // rebuilt against the new blocks. Until then (`stale`) a comment is not
  // filed: the panels known so far are no longer in the message.
  rerendered(records) {
    this.stale = true
    records.forEach(record => record.removedNodes.forEach((node) => {
      if (node.nodeType !== 1) return
      node.querySelectorAll('.inline-thread-comment').forEach(comment => this.storeTarget.append(comment))
    }))
    this.scheduleDecorate()
  }

  scheduleDecorate() {
    if (this.frame || !this.content) return
    this.frame = requestAnimationFrame(() => {
      this.frame = null
      this.decorate()
    })
  }

  // ── Thread comments ────────────────────────────────────────────────

  commentTargetConnected(comment) {
    if (this.known.has(comment)) return
    this.known.add(comment)
    this.unwrap(comment)
    this.prepare(comment)
    this.anchors = null
    if (!this.blocks || this.stale) return this.scheduleDecorate()

    this.welcome(comment)
    this.mutate(() => this.file(comment))
    this.refreshCounts()
  }

  commentTargetDisconnected(comment) {
    if (comment.isConnected) return
    this.known.delete(comment)
    this.anchors = null
    if (this.blocks) this.refreshCounts()
  }

  // A Turbo "update" puts the fresh render inside the element it updates;
  // a client-side insert can race the broadcast of the same comment.
  unwrap(comment) {
    const outer = comment.parentElement?.closest('.inline-thread-comment')
    if (outer && outer.id === comment.id) outer.replaceWith(comment)
    this.commentTargets.forEach((other) => {
      if (other !== comment && other.id === comment.id) other.remove()
    })
  }

  prepare(comment) {
    const body = comment.querySelector('.inline-thread-content')
    if (body && body.dataset.rendered !== 'true') {
      const text = body.textContent || ''
      const waiting = comment.dataset.aiUser === 'true' && text.trim() === '...'
      body.innerHTML = waiting ? DOTS : renderCommentMarkdown(text)
      body.dataset.rendered = 'true'
    }
    const own = comment.dataset.userId && comment.dataset.userId === document.body.dataset.currentUserId
    const remove = comment.querySelector('.inline-thread-delete')
    if (remove && own) remove.hidden = false
  }

  // Move a comment waiting in the store into its thread, if that is open.
  file(comment) {
    if (this.stale || comment.parentElement !== this.storeTarget) return

    const block = this.blockOf(comment)
    const target = block ? this.panels.get(block.key) : this.detached
    target?.querySelector('.inline-thread-panel-body').append(comment)
  }

  blockFor(anchor) {
    if (!this.resolved.has(anchor)) this.resolved.set(anchor, this.resolve(anchor))
    return this.resolved.get(anchor)
  }

  // A thread sits where its newest comment is anchored (see threadAnchors).
  blockOf(comment) {
    this.anchors ||= threadAnchors(this.commentTargets)
    return this.blockFor(this.anchors.get(threadOf(comment)))
  }

  commentsOf(block) {
    return byAge(this.commentTargets.filter(comment => this.blockOf(comment) === block))
  }

  // The thread a new comment on this block continues: the one last active
  // there. undefined starts a thread.
  threadAt(block) {
    const last = this.commentsOf(block).pop()
    return last && threadOf(last)
  }

  // ── Decoration ─────────────────────────────────────────────────────

  // Rebuild every piece of thread UI against the message as rendered now.
  decorate() {
    if (!this.ready()) return

    this.mutate(() => {
      this.clear()
      this.stale = false
      this.blocks = collectBlocks(this.content)
      this.whole = messageBlock(this.content)
      this.resolved = new Map()
      this.anchors = null
      this.blocks.forEach((block) => {
        block.element.dataset.blockKey = block.key
        hostOf(block.element).classList.add('inline-thread-host')
      })
      this.restorePanels()
      this.renderDetached()
    })
    this.refreshCounts()
    this.restoreHover()
    this.revealLinked()
  }

  // The toolbar was rebuilt away under a pointer that has not moved.
  restoreHover() {
    const element = Array.from(this.element.querySelectorAll('[data-block-key]:hover')).pop()
    this.hovered = null
    if (element) this.showToolbar(element)
  }

  ready() {
    return this.content.isConnected && this.content.dataset.rendered === 'true' &&
      !this.content.classList.contains('streaming')
  }

  clear() {
    this.commentTargets.forEach(comment => this.storeTarget.append(comment))
    this.element.querySelectorAll(`.${UI_CLASS}`).forEach(element => element.remove())
    this.panels.clear()
    this.badges.clear()
    this.toolbar = null
    this.detached = null
  }

  // Panels are remembered by the key their block had; after an edit that key
  // resolves like any other anchor.
  restorePanels() {
    Array.from(this.state.open).forEach((key) => {
      const block = this.resolve(key)
      this.state.open.delete(key)
      if (!block) return

      this.carry(key, block.key)
      this.openPanel(block)
    })
  }

  carry(from, to) {
    if (from === to) return
    for (const map of [this.state.drafts, this.state.modes, this.state.selections]) {
      if (map.has(from) && !map.has(to)) map.set(to, map.get(from))
      map.delete(from)
    }
  }

  renderDetached() {
    const orphans = byAge(this.commentTargets.filter(comment => !this.blockOf(comment)))
    if (orphans.length === 0) return

    this.detached = buildDetached(this.i18n)
    this.content.before(this.detached)
    orphans.forEach(comment => this.file(comment))
  }

  refreshCounts() {
    this.mutate(() => {
      [...this.blocks, this.whole].forEach((block) => {
        const comments = this.commentsOf(block)
        const count = comments.length
        this.syncBadge(block, count, comments.some(comment => comment.querySelector('[data-proposal-state="applied"]')))
        const panel = this.panels.get(block.key)
        if (panel) setPanelCount(panel, count, this.i18n)
      })
    })
  }

  // ── Hover toolbar ──────────────────────────────────────────────────

  onHover(event) {
    if (!this.blocks || event.target.closest(`.${UI_CLASS}`)) return

    this.showToolbar(event.target.closest('[data-block-key]'))
  }

  showToolbar(element) {
    const block = element && this.blocks.find(candidate => candidate.element === element)
    if (!block || this.hovered === block) return

    this.hovered = block
    this.mutate(() => {
      this.toolbar ||= this.buildToolbar()
      attach(block.element, this.toolbar)
    })
  }

  onLeave() {
    this.hovered = null
    this.mutate(() => this.toolbar?.remove())
  }

  buildToolbar() {
    const toolbar = buildToolbar(this.i18n, this.reviewable)
    toolbar.addEventListener('click', (event) => {
      const mode = event.target.closest('[data-mode]')?.dataset.mode
      if (mode && this.hovered) this.openPanel(this.hovered, mode, { focus: true })
    })
    return toolbar
  }

  // ── Panel ──────────────────────────────────────────────────────────

  togglePanel(block) {
    if (this.panels.has(block.key)) return this.closePanel(block.key)

    this.openPanel(block, undefined, { focus: true })
  }

  openPanel(block, mode, { focus = false } = {}) {
    let panel = this.panels.get(block.key)
    if (!panel) {
      panel = this.buildPanel(block)
      this.mutate(() => {
        placePanel(panel, block.element, this.content)
        this.commentsOf(block).forEach(comment => panel.querySelector('.inline-thread-panel-body').append(comment))
      })
      this.panels.set(block.key, panel)
      this.state.open.add(block.key)
      setPanelCount(panel, this.commentsOf(block).length, this.i18n)
    }
    this.setMode(panel, mode || this.state.modes.get(block.key) || 'ask')
    if (focus) panel.querySelector('.inline-thread-input').focus()
    return panel
  }

  closePanel(key) {
    const panel = this.panels.get(key)
    if (!panel) return

    this.mutate(() => {
      panel.querySelectorAll('.inline-thread-comment').forEach(comment => this.storeTarget.append(comment))
      panel.remove()
    })
    this.panels.delete(key)
    this.state.open.delete(key)
    if (key === MESSAGE_KEY) this.state.dismissed = true
  }

  setMode(panel, mode) {
    const allowed = modesFor(this.reviewableAt(panel.dataset.blockKey)).includes(mode) ? mode : 'ask'
    this.state.modes.set(panel.dataset.blockKey, allowed)
    setPanelMode(panel, allowed, this.i18n)
  }

  buildPanel(block) {
    const panel = buildPanel(this.i18n, block.key, this.reviewableAt(block.key))
    const input = panel.querySelector('.inline-thread-input')
    input.value = this.state.drafts.get(block.key) || ''
    input.addEventListener('input', () => this.state.drafts.set(block.key, input.value))
    input.addEventListener('keydown', event => this.onKeydown(event, panel, block))
    panel.querySelector('.inline-thread-close').addEventListener('click', () => this.closePanel(block.key))
    panel.querySelector('.inline-thread-modes').addEventListener('click', (event) => {
      const mode = event.target.closest('[data-mode]')?.dataset.mode
      if (mode) this.setMode(panel, mode)
    })
    panel.querySelector('form').addEventListener('submit', (event) => {
      event.preventDefault()
      this.submit(panel, block)
    })
    // Keep the chat's own handlers (message selection, quote popup) out of the thread.
    for (const type of ['click', 'mouseup']) panel.addEventListener(type, event => event.stopPropagation())
    this.showSelection(panel, block)
    return panel
  }

  onKeydown(event, panel, block) {
    if (event.key === 'Escape') {
      event.preventDefault()
      return this.closePanel(block.key)
    }
    if (event.key !== 'Enter' || event.shiftKey || event.isComposing) return

    event.preventDefault()
    this.submit(panel, block)
  }
}

export default installThreadRequests(installThreadReveal(installThreadQuotes(InlineThreadsController)))
