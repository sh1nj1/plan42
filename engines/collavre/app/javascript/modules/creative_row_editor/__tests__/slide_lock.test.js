/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'
import { isSlideHtml, lockSlideDescription, releaseSlideLock, focusDescription, bindSlideNotice } from '../slide_lock'

const el = (tag) => document.createElement(tag)

function buildSession(overrides = {}) {
  return {
    descriptionInput: el('input'),
    contentTypeInput: el('input'),
    markdownSourceInput: el('input'),
    markdownEditorInput: el('input'),
    editorContainer: el('div'),
    markdownWrapper: el('div'),
    toggleMarkdownBtn: el('button'),
    slideNotice: el('div'),
    markdownMode: true,
    slideLocked: false,
    lexicalEditor: { focus: jest.fn(), focusAtStart: jest.fn() },
    closeByUser: jest.fn(),
    ...overrides,
  }
}

const SLIDE = '<div class="ppt-slide ppt-slide--wide" data-ppt-format="{}"><div class="ppt-slide-layout"></div></div>'

describe('isSlideHtml', () => {
  test('detects a .ppt-slide element', () => {
    expect(isSlideHtml(SLIDE)).toBe(true)
    expect(isSlideHtml(`<p>intro</p>${SLIDE}`)).toBe(true)
  })

  test('ignores empty content, plain text and lookalike classes', () => {
    expect(isSlideHtml('')).toBe(false)
    expect(isSlideHtml(undefined)).toBe(false)
    expect(isSlideHtml('<p>About ppt-slide markup</p>')).toBe(false)
    expect(isSlideHtml('<div class="ppt-slide-notes">n</div>')).toBe(false)
  })
})

describe('lockSlideDescription', () => {
  test('leaves regular content alone', () => {
    const session = buildSession()
    expect(lockSlideDescription(session, {}, '<p>x</p>')).toBe(false)
    expect(session.slideLocked).toBe(false)
    expect(session.markdownMode).toBe(true)
  })

  test('hides both editing surfaces and keeps the stored HTML for saves', () => {
    const session = buildSession()
    session.markdownSourceInput.value = 'stale'
    expect(lockSlideDescription(session, {}, SLIDE)).toBe(true)
    expect(session.slideLocked).toBe(true)
    expect(session.markdownMode).toBe(false)
    expect(session.descriptionInput.value).toBe(SLIDE)
    expect(session.contentTypeInput.value).toBe('html')
    expect(session.markdownSourceInput.value).toBe('')
    expect(session.markdownEditorInput.value).toBe('')
    expect(session.editorContainer.style.display).toBe('none')
    expect(session.markdownWrapper.style.display).toBe('none')
    expect(session.toggleMarkdownBtn.style.display).toBe('none')
    expect(session.slideNotice.style.display).toBe('')
  })

  test('keeps an agent-written slide Markdown-canonical', () => {
    const session = buildSession()
    lockSlideDescription(session, { content_type: 'markdown', markdown_source: SLIDE }, SLIDE)
    expect(session.contentTypeInput.value).toBe('markdown')
    expect(session.markdownSourceInput.value).toBe(SLIDE)
    expect(session.markdownEditorInput.value).toBe('source')

    lockSlideDescription(session, { content_type: 'markdown', markdown_editor: 'rich' }, SLIDE)
    expect(session.markdownSourceInput.value).toBe('')
    expect(session.markdownEditorInput.value).toBe('rich')
  })

  test('tolerates a form without the optional fields', () => {
    const session = buildSession({
      contentTypeInput: null, markdownSourceInput: null, markdownEditorInput: null,
      editorContainer: null, markdownWrapper: null, toggleMarkdownBtn: null, slideNotice: null,
    })
    expect(lockSlideDescription(session, {}, SLIDE)).toBe(true)
    releaseSlideLock(session)
    expect(session.slideLocked).toBe(false)
  })
})

describe('releaseSlideLock', () => {
  test('does nothing when no slide is locked', () => {
    const session = buildSession()
    session.slideNotice.style.display = 'block'
    releaseSlideLock(session)
    expect(session.slideNotice.style.display).toBe('block')
  })

  test('restores the rich editor and the toggle and hides the notice', () => {
    const session = buildSession()
    lockSlideDescription(session, {}, SLIDE)
    releaseSlideLock(session)
    expect(session.slideLocked).toBe(false)
    expect(session.editorContainer.style.display).toBe('')
    expect(session.toggleMarkdownBtn.style.display).toBe('')
    expect(session.slideNotice.style.display).toBe('none')
    // The textarea surface decides its own visibility when it activates.
    expect(session.markdownWrapper.style.display).toBe('none')
  })
})

describe('focusDescription', () => {
  test('focuses the notice instead of Lexical while locked', () => {
    const session = buildSession({ slideLocked: true })
    session.slideNotice.tabIndex = -1
    document.body.appendChild(session.slideNotice)
    focusDescription(session, 'focusAtStart')
    expect(document.activeElement).toBe(session.slideNotice)
    expect(session.lexicalEditor.focus).not.toHaveBeenCalled()
    expect(session.lexicalEditor.focusAtStart).not.toHaveBeenCalled()
  })

  test('tolerates a missing notice while locked', () => {
    expect(() => focusDescription(buildSession({ slideLocked: true, slideNotice: null }))).not.toThrow()
  })

  test('delegates to the requested Lexical focus method', () => {
    const session = buildSession()
    focusDescription(session)
    expect(session.lexicalEditor.focus).toHaveBeenCalledTimes(1)
    focusDescription(session, 'focusAtStart')
    expect(session.lexicalEditor.focusAtStart).toHaveBeenCalledTimes(1)
  })

  test('falls back to focus when the editor lacks the method', () => {
    const session = buildSession({ lexicalEditor: { focus: jest.fn() } })
    focusDescription(session, 'focusAtStart')
    expect(session.lexicalEditor.focus).toHaveBeenCalledTimes(1)
  })
})

describe('bindSlideNotice', () => {
  test('Escape on the notice closes the editor', () => {
    const session = buildSession()
    bindSlideNotice(session)
    const other = new KeyboardEvent('keydown', { key: 'a', cancelable: true })
    session.slideNotice.dispatchEvent(other)
    expect(session.closeByUser).not.toHaveBeenCalled()
    const escape = new KeyboardEvent('keydown', { key: 'Escape', cancelable: true })
    session.slideNotice.dispatchEvent(escape)
    expect(escape.defaultPrevented).toBe(true)
    expect(session.closeByUser).toHaveBeenCalledTimes(1)
  })

  test('tolerates a page without the notice', () => {
    expect(() => bindSlideNotice(buildSession({ slideNotice: null }))).not.toThrow()
  })
})
