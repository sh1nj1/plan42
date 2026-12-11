// DOM of the inline-thread UI a message carries (see
// controllers/inline_threads_controller): the hover toolbar, the per-block
// badge, the thread panel and the detached-threads area. Everything built
// here carries UI_CLASS so block text and quote offsets ignore it.

import { MESSAGE_KEY, UI_CLASS } from './inline_thread_blocks'

export const MODES = ['ask', 'review']

export function h(tag, className, text) {
  const element = document.createElement(tag)
  element.className = className
  if (text !== undefined) element.textContent = text
  return element
}

function button(className, text, title) {
  const element = h('button', className, text)
  element.type = 'button'
  if (title) element.title = title
  return element
}

export function interpolate(template, values) {
  return String(template || '').replace(/%\{(\w+)\}/g, (_, key) => values[key] ?? '')
}

// Where UI goes inside a block: a table row cannot hold it, its last cell can.
export function hostOf(block) {
  return block.tagName === 'TR' ? block.lastElementChild || block : block
}

// Put a badge or the toolbar in a block: with a list item's own text, ahead of
// its nested lists and its open thread.
export function attach(block, element) {
  const host = hostOf(block)
  const after = Array.from(host.children).find(child => child.matches('ul, ol, .inline-thread-panel'))
  return after ? after.before(element) : host.append(element)
}

// The badge of the thread on the whole message: at the message's end, ahead
// of that thread when it is open.
export function attachToMessage(content, badge) {
  const panel = Array.from(content.children)
    .find(child => child.matches('.inline-thread-panel') && child.dataset.blockKey === MESSAGE_KEY)
  badge.classList.add('inline-thread-badge--message')
  return panel ? panel.before(badge) : content.append(badge)
}

export function modesFor(reviewable) {
  return reviewable ? MODES : ['ask']
}

export function buildToolbar(i18n, reviewable) {
  const toolbar = h('span', `${UI_CLASS} inline-thread-toolbar`)
  modesFor(reviewable).forEach((mode) => {
    const icon = mode === 'ask' ? '💬' : '✏️'
    const item = button('inline-thread-toolbar-btn', `${icon} ${i18n[mode]}`, i18n[`${mode}_hint`])
    item.dataset.mode = mode
    toolbar.append(item)
  })
  return toolbar
}

// applied: a revision from this thread is now part of the message. A thread
// nobody has written in yet (count 0) is offered by name.
export function buildBadge(i18n, count, applied = false) {
  const label = count === 0 ? i18n.start_thread : count
  const badge = button(`${UI_CLASS} inline-thread-badge`, applied ? `💬 ${label} · ✓ ${i18n.applied_mark}` : `💬 ${label}`)
  badge.classList.toggle('inline-thread-badge--applied', applied)
  badge.setAttribute('aria-label', interpolate(i18n.open_thread, { count }))
  return badge
}

function buildModes(i18n, reviewable) {
  const modes = h('div', 'inline-thread-modes')
  modesFor(reviewable).forEach((mode) => {
    const item = button('inline-thread-mode-btn', i18n[mode], i18n[`${mode}_hint`])
    item.dataset.mode = mode
    modes.append(item)
  })
  return modes
}

function buildForm(i18n, reviewable) {
  const form = h('form', 'inline-thread-form')
  const textarea = h('textarea', 'inline-thread-input')
  textarea.rows = 1
  const send = h('button', 'inline-thread-send', i18n.send)
  send.type = 'submit'
  form.append(buildModes(i18n, reviewable), textarea, send)
  return form
}

export function buildPanel(i18n, key, reviewable) {
  const panel = h('div', `${UI_CLASS} inline-thread-panel`)
  panel.dataset.blockKey = key
  const head = h('div', 'inline-thread-panel-head')
  const close = button('inline-thread-close', '✕', i18n.close)
  close.setAttribute('aria-label', i18n.close)
  head.append(h('span', 'inline-thread-panel-title'), close)
  const status = h('p', 'inline-thread-status')
  status.setAttribute('aria-live', 'polite')
  panel.append(head, h('div', 'inline-thread-panel-body'), buildForm(i18n, reviewable), status)
  return panel
}

export function setPanelMode(panel, mode, i18n) {
  panel.dataset.mode = mode
  panel.querySelectorAll('.inline-thread-mode-btn').forEach((item) => {
    const active = item.dataset.mode === mode
    item.classList.toggle('active', active)
    item.setAttribute('aria-pressed', String(active))
  })
  const scope = panel.dataset.blockKey === MESSAGE_KEY ? '_message' : ''
  panel.querySelector('.inline-thread-input').placeholder = i18n[`${mode}${scope}_placeholder`] || ''
}

// The passage selected in the block, sent with the next message of the thread.
export function setPanelSelection(panel, selection, i18n, onRemove) {
  panel.querySelector('.inline-thread-selection')?.remove()
  if (!selection) return

  const chip = h('div', 'inline-thread-selection')
  const text = h('span', 'inline-thread-selection-text', selection.text)
  text.title = i18n.selection_label
  const remove = button('inline-thread-selection-remove', '✕', i18n.remove_selection)
  remove.setAttribute('aria-label', i18n.remove_selection)
  remove.addEventListener('click', onRemove)
  chip.append(text, remove)
  panel.querySelector('form').before(chip)
}

export function setPanelCount(panel, count, i18n) {
  panel.querySelector('.inline-thread-panel-title').textContent = interpolate(i18n.thread_label, { count })
}

// A list item takes its panel before its nested lists, a table row after its
// table, a single-line message at its end, and any other block right after it.
export function placePanel(panel, block, content) {
  if (block === content) return content.append(panel)
  if (block.tagName === 'TR') return topLevelOf(block, content).after(panel)
  if (block.tagName !== 'LI') return block.after(panel)

  const nested = Array.from(block.children).find(child => child.matches('ul, ol'))
  return nested ? nested.before(panel) : block.append(panel)
}

function topLevelOf(element, content) {
  let current = element
  while (current.parentElement && current.parentElement !== content) current = current.parentElement
  return current
}

export function buildDetached(i18n) {
  const area = h('div', `${UI_CLASS} inline-thread-detached`)
  area.append(h('strong', 'inline-thread-detached-title', i18n.detached_title),
    h('p', 'inline-thread-detached-hint', i18n.detached_hint),
    h('div', 'inline-thread-panel-body'))
  return area
}
