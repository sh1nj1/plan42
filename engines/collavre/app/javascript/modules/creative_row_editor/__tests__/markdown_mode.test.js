/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'

const renderMarkdownMock = jest.fn((md) => `<p>${md}</p>`)
const commandRangeMock = jest.fn(() => null)
const openPickerMock = jest.fn(() => false)

jest.unstable_mockModule('../../../lib/utils/markdown', () => ({
  renderMarkdown: renderMarkdownMock,
}))
jest.unstable_mockModule('../../creative_link_picker', () => ({
  markdownCreativeCommandRange: commandRangeMock,
  openCreativeLinkPicker: openPickerMock,
}))

const {
  activateMarkdownMode, deactivateMarkdownMode, syncMarkdownToForm, markRichMarkdown,
  onLexicalChange, onMarkdownTextareaInput, bindMarkdownControls,
} = await import('../markdown_mode')

function input() {
  const el = document.createElement('input')
  document.body.appendChild(el)
  return el
}

function buildSession(overrides = {}) {
  const toggleMarkdownBtn = document.createElement('button')
  const markdownTextarea = document.createElement('textarea')
  document.body.append(toggleMarkdownBtn, markdownTextarea)
  return {
    markdownMode: false,
    markdownPreviewTimer: null,
    contentTypeInput: input(),
    markdownEditorInput: input(),
    markdownSourceInput: input(),
    descriptionInput: input(),
    markdownTextarea,
    markdownWrapper: document.createElement('div'),
    editorContainer: document.createElement('div'),
    markdownPreview: document.createElement('div'),
    toggleMarkdownBtn,
    originalContent: '',
    isDirty: false,
    scheduleSave: jest.fn(),
    closeByUser: jest.fn(),
    addNew: jest.fn(),
    confirmForCurrent: jest.fn(async () => true),
    editTickets: { take: jest.fn() },
    lexicalEditor: { load: jest.fn(), focus: jest.fn() },
    ...overrides,
  }
}

function bareSession(overrides = {}) {
  return {
    markdownMode: false,
    contentTypeInput: null,
    markdownEditorInput: null,
    markdownSourceInput: null,
    descriptionInput: null,
    markdownTextarea: null,
    markdownWrapper: null,
    editorContainer: null,
    markdownPreview: null,
    toggleMarkdownBtn: null,
    ...overrides,
  }
}

const flush = () => new Promise((resolve) => setTimeout(resolve, 0))

beforeEach(() => {
  document.body.innerHTML = ''
  jest.clearAllMocks()
})

describe('activateMarkdownMode', () => {
  test('shows the textarea surface seeded with the source and a preview', () => {
    const session = buildSession()
    session.toggleMarkdownBtn.dataset.labelRichtext = 'Rich'
    activateMarkdownMode(session, '# hi')

    expect(session.markdownMode).toBe(true)
    expect(session.contentTypeInput.value).toBe('markdown')
    expect(session.markdownEditorInput.value).toBe('source')
    expect(session.markdownTextarea.value).toBe('# hi')
    expect(session.markdownWrapper.style.display).toBe('')
    expect(session.editorContainer.style.display).toBe('none')
    expect(session.markdownPreview.innerHTML).toBe('<p># hi</p>')
    expect(session.toggleMarkdownBtn.textContent).toBe('Rich')
    expect(session.toggleMarkdownBtn.classList.contains('active')).toBe(true)
    expect(document.activeElement).toBe(session.markdownTextarea)
  })

  test('empty source clears textarea and preview and uses the default label', () => {
    const session = buildSession()
    session.markdownPreview.innerHTML = 'stale'
    activateMarkdownMode(session, undefined)
    expect(session.markdownTextarea.value).toBe('')
    expect(session.markdownPreview.innerHTML).toBe('')
    expect(session.toggleMarkdownBtn.textContent).toBe('Rich Text')
    expect(renderMarkdownMock).not.toHaveBeenCalled()
  })

  test('tolerates a session without any of the optional elements', () => {
    const session = bareSession()
    activateMarkdownMode(session, 'x')
    expect(session.markdownMode).toBe(true)
  })
})

describe('deactivateMarkdownMode', () => {
  test('restores the rich surface and clears markdown fields', () => {
    const session = buildSession({ markdownMode: true })
    session.markdownEditorInput.value = 'source'
    session.markdownSourceInput.value = 'old'
    session.toggleMarkdownBtn.classList.add('active')
    session.toggleMarkdownBtn.dataset.labelMarkdown = 'Markdown'
    deactivateMarkdownMode(session)

    expect(session.markdownMode).toBe(false)
    expect(session.contentTypeInput.value).toBe('html')
    expect(session.markdownEditorInput.value).toBe('')
    expect(session.markdownSourceInput.value).toBe('')
    expect(session.markdownWrapper.style.display).toBe('none')
    expect(session.editorContainer.style.display).toBe('')
    expect(session.toggleMarkdownBtn.textContent).toBe('Markdown')
    expect(session.toggleMarkdownBtn.classList.contains('active')).toBe(false)
  })

  test('uses the default label and tolerates missing elements', () => {
    const session = buildSession()
    deactivateMarkdownMode(session)
    expect(session.toggleMarkdownBtn.textContent).toBe('MD')
    const bare = bareSession({ markdownMode: true })
    deactivateMarkdownMode(bare)
    expect(bare.markdownMode).toBe(false)
  })
})

describe('syncMarkdownToForm', () => {
  test('does nothing outside markdown mode', () => {
    const session = buildSession()
    session.markdownTextarea.value = 'x'
    syncMarkdownToForm(session)
    expect(session.markdownSourceInput.value).toBe('')
    expect(session.descriptionInput.value).toBe('')
  })

  test('copies the textarea into the source and rendered description fields', () => {
    const session = buildSession({ markdownMode: true })
    session.markdownTextarea.value = 'abc'
    syncMarkdownToForm(session)
    expect(session.markdownSourceInput.value).toBe('abc')
    expect(session.descriptionInput.value).toBe('<p>abc</p>')
  })

  test('treats a missing textarea as empty and skips missing fields', () => {
    const session = bareSession({ markdownMode: true })
    expect(() => syncMarkdownToForm(session)).not.toThrow()
    const withDescription = bareSession({ markdownMode: true, descriptionInput: input() })
    syncMarkdownToForm(withDescription)
    expect(renderMarkdownMock).toHaveBeenLastCalledWith('')
    expect(withDescription.descriptionInput.value).toBe('<p></p>')
  })
})

describe('markRichMarkdown', () => {
  test('primes fields for a rich-authored markdown save', () => {
    const session = buildSession()
    markRichMarkdown(session, '**b**')
    expect(session.contentTypeInput.value).toBe('markdown')
    expect(session.markdownSourceInput.value).toBe('**b**')
    expect(session.markdownEditorInput.value).toBe('rich')
  })

  test('tolerates missing fields', () => {
    expect(() => markRichMarkdown(bareSession(), 'x')).not.toThrow()
  })
})

describe('onLexicalChange', () => {
  test('is ignored while the textarea is active', () => {
    const session = buildSession({ markdownMode: true })
    onLexicalChange(session, { html: '<p>x</p>', markdown: 'x' })
    expect(session.descriptionInput.value).toBe('')
    expect(session.scheduleSave).not.toHaveBeenCalled()
  })

  test('stores the html/markdown projections and marks dirty when changed', () => {
    const session = buildSession({ originalContent: '<p>old</p>' })
    onLexicalChange(session, { html: '<p>new</p>', markdown: 'new' })
    expect(session.descriptionInput.value).toBe('<p>new</p>')
    expect(session.markdownSourceInput.value).toBe('new')
    expect(session.markdownEditorInput.value).toBe('rich')
    expect(session.isDirty).toBe(true)
    expect(session.scheduleSave).toHaveBeenCalledTimes(1)
  })

  test('a missing payload reads as empty, which is clean against empty original', () => {
    const session = buildSession({ isDirty: true })
    onLexicalChange(session, null)
    expect(session.descriptionInput.value).toBe('')
    expect(session.isDirty).toBe(false)
    onLexicalChange(session, {})
    expect(session.markdownSourceInput.value).toBe('')
  })
})

describe('onMarkdownTextareaInput', () => {
  beforeEach(() => jest.useFakeTimers())
  afterEach(() => jest.useRealTimers())

  test('syncs, schedules a save and debounces the preview', () => {
    const session = buildSession({ markdownMode: true, originalContent: 'a' })
    session.markdownTextarea.value = 'ab'
    onMarkdownTextareaInput(session)
    expect(session.markdownSourceInput.value).toBe('ab')
    expect(session.isDirty).toBe(true)
    expect(session.scheduleSave).toHaveBeenCalled()
    expect(session.markdownPreview.innerHTML).toBe('')
    jest.advanceTimersByTime(300)
    expect(session.markdownPreview.innerHTML).toBe('<p>ab</p>')
    expect(session.editTickets.take).not.toHaveBeenCalled()
  })

  test('preview timer tolerates a missing preview element', () => {
    const session = buildSession({ markdownMode: true, markdownPreview: null })
    session.markdownTextarea.value = 'z'
    onMarkdownTextareaInput(session)
    expect(() => jest.advanceTimersByTime(300)).not.toThrow()
  })

  test('opening the inline creative picker takes an edit ticket', () => {
    const session = buildSession({ markdownMode: true })
    session.markdownTextarea.value = '[['
    commandRangeMock.mockReturnValueOnce({ start: 0, end: 2 })
    openPickerMock.mockReturnValueOnce(true)
    onMarkdownTextareaInput(session)
    expect(openPickerMock).toHaveBeenCalledWith(session.markdownTextarea, { triggerRange: { start: 0, end: 2 } })
    expect(session.editTickets.take).toHaveBeenCalledTimes(1)
  })

  test('a trigger range whose picker does not open takes no ticket', () => {
    const session = buildSession({ markdownMode: true })
    commandRangeMock.mockReturnValueOnce({ start: 0, end: 1 })
    openPickerMock.mockReturnValueOnce(false)
    onMarkdownTextareaInput(session)
    expect(session.editTickets.take).not.toHaveBeenCalled()
  })
})

describe('slide lock', () => {
  test('Lexical changes are ignored while a slide is locked', () => {
    const session = buildSession({ slideLocked: true })
    onLexicalChange(session, { html: '<p>x</p>', markdown: 'x' })
    expect(session.descriptionInput.value).toBe('')
    expect(session.scheduleSave).not.toHaveBeenCalled()
  })

  test('the toggle does nothing while a slide is locked', async () => {
    const session = buildSession({ slideLocked: true })
    bindMarkdownControls(session)
    session.toggleMarkdownBtn.click()
    await flush()
    expect(session.markdownMode).toBe(false)
    expect(session.scheduleSave).not.toHaveBeenCalled()
  })

  test('activating either surface releases the slide lock', () => {
    const slideNotice = document.createElement('div')
    const session = buildSession({ slideLocked: true, slideNotice })
    deactivateMarkdownMode(session)
    expect(session.slideLocked).toBe(false)
    expect(slideNotice.style.display).toBe('none')

    session.slideLocked = true
    activateMarkdownMode(session, '# md')
    expect(session.slideLocked).toBe(false)
    expect(session.markdownWrapper.style.display).toBe('')
    expect(session.editorContainer.style.display).toBe('none')
  })
})

describe('bindMarkdownControls', () => {
  test('toggle switches rich → markdown, seeding from the source field (confirmed)', async () => {
    const session = buildSession()
    session.descriptionInput.value = '<p>content</p>'
    session.markdownSourceInput.value = 'content'
    session.toggleMarkdownBtn.dataset.confirmToMarkdown = 'Sure?'
    bindMarkdownControls(session)
    session.toggleMarkdownBtn.click()
    await flush()
    expect(session.confirmForCurrent).toHaveBeenCalledWith('Sure?')
    expect(session.markdownMode).toBe(true)
    expect(session.markdownTextarea.value).toBe('content')
    expect(session.isDirty).toBe(true)
    expect(session.scheduleSave).toHaveBeenCalled()
  })

  test('declining the rich → markdown confirm keeps the rich surface', async () => {
    const session = buildSession({ confirmForCurrent: jest.fn(async () => false) })
    session.descriptionInput.value = '<p>content</p>'
    session.toggleMarkdownBtn.dataset.confirmToMarkdown = 'Sure?'
    bindMarkdownControls(session)
    session.toggleMarkdownBtn.click()
    await flush()
    expect(session.markdownMode).toBe(false)
    expect(session.scheduleSave).not.toHaveBeenCalled()
  })

  test('empty rich content switches to markdown without confirming', async () => {
    const session = buildSession({ markdownSourceInput: null })
    session.toggleMarkdownBtn.dataset.confirmToMarkdown = 'Sure?'
    bindMarkdownControls(session)
    session.toggleMarkdownBtn.click()
    await flush()
    expect(session.confirmForCurrent).not.toHaveBeenCalled()
    expect(session.markdownMode).toBe(true)
    expect(session.markdownTextarea.value).toBe('')
  })

  test('non-empty content without a confirm message switches directly', async () => {
    const session = buildSession()
    session.descriptionInput.value = '<p>x</p>'
    bindMarkdownControls(session)
    session.toggleMarkdownBtn.click()
    await flush()
    expect(session.confirmForCurrent).not.toHaveBeenCalled()
    expect(session.markdownMode).toBe(true)
  })

  test('toggle switches markdown → rich, rendering the source into Lexical', async () => {
    const session = buildSession({ markdownMode: true })
    session.markdownTextarea.value = 'hello'
    session.toggleMarkdownBtn.dataset.confirmToRichtext = 'Convert?'
    bindMarkdownControls(session)
    session.toggleMarkdownBtn.click()
    await flush()
    expect(session.markdownMode).toBe(false)
    expect(session.descriptionInput.value).toBe('<p>hello</p>')
    expect(session.markdownSourceInput.value).toBe('hello')
    expect(session.markdownEditorInput.value).toBe('rich')
    expect(session.lexicalEditor.load).toHaveBeenCalledWith('<p>hello</p>', expect.stringMatching(/^creative-switch-/))
    expect(session.lexicalEditor.focus).toHaveBeenCalled()
    expect(session.isDirty).toBe(true)
    expect(session.scheduleSave).toHaveBeenCalled()
  })

  test('markdown → rich with empty source loads empty html and leaves fields unmarked', async () => {
    const session = buildSession({ markdownMode: true })
    bindMarkdownControls(session)
    session.toggleMarkdownBtn.click()
    await flush()
    expect(session.descriptionInput.value).toBe('')
    expect(session.markdownEditorInput.value).toBe('')
    expect(session.lexicalEditor.load).toHaveBeenCalledWith('', expect.any(String))
  })

  test('markdown → rich without a textarea reads as empty', async () => {
    const session = buildSession({ markdownMode: true })
    session.markdownTextarea = null
    bindMarkdownControls(session)
    session.toggleMarkdownBtn.click()
    await flush()
    expect(session.markdownMode).toBe(false)
    expect(session.descriptionInput.value).toBe('')
  })

  test('declining the markdown → rich confirm keeps the textarea', async () => {
    const session = buildSession({ markdownMode: true, confirmForCurrent: jest.fn(async () => false) })
    session.toggleMarkdownBtn.dataset.confirmToRichtext = 'Convert?'
    bindMarkdownControls(session)
    session.toggleMarkdownBtn.click()
    await flush()
    expect(session.markdownMode).toBe(true)
    expect(session.lexicalEditor.load).not.toHaveBeenCalled()
  })

  test('textarea input event runs the input handler', () => {
    const session = buildSession({ markdownMode: true })
    bindMarkdownControls(session)
    session.markdownTextarea.value = 'typed'
    session.markdownTextarea.dispatchEvent(new Event('input'))
    expect(session.markdownSourceInput.value).toBe('typed')
    expect(session.scheduleSave).toHaveBeenCalled()
  })

  test('Escape in the textarea closes the editor', () => {
    const session = buildSession()
    bindMarkdownControls(session)
    const event = new KeyboardEvent('keydown', { key: 'Escape', cancelable: true })
    session.markdownTextarea.dispatchEvent(event)
    expect(event.defaultPrevented).toBe(true)
    expect(session.closeByUser).toHaveBeenCalled()
    expect(session.addNew).not.toHaveBeenCalled()
  })

  test('Shift+Enter in the textarea adds a sibling; bare Enter is left alone', () => {
    const session = buildSession()
    bindMarkdownControls(session)
    const shiftEnter = new KeyboardEvent('keydown', { key: 'Enter', shiftKey: true, cancelable: true })
    session.markdownTextarea.dispatchEvent(shiftEnter)
    expect(shiftEnter.defaultPrevented).toBe(true)
    expect(session.addNew).toHaveBeenCalledTimes(1)

    const enter = new KeyboardEvent('keydown', { key: 'Enter', cancelable: true })
    session.markdownTextarea.dispatchEvent(enter)
    expect(enter.defaultPrevented).toBe(false)
    expect(session.addNew).toHaveBeenCalledTimes(1)
    expect(session.closeByUser).not.toHaveBeenCalled()
  })

  test('binds nothing when the controls are absent', () => {
    expect(() => bindMarkdownControls(bareSession())).not.toThrow()
  })
})
