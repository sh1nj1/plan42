/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'

// The facade must keep the inline editor's synchronous API while the real
// React/Lexical module (a JSX chunk Jest cannot load) is fetched lazily. The
// chunk is mocked; `importMount` controls whether its import succeeds.

let importMount
let realEditor
let mountModule
let prefetchCodeHighlighter

function makeRealEditor() {
  return {
    load: jest.fn(),
    focus: jest.fn(),
    focusAtStart: jest.fn(),
    destroy: jest.fn(),
    getDeletedAttachments: jest.fn(() => [7]),
  }
}

async function loadFacade() {
  jest.resetModules()
  realEditor = makeRealEditor()
  mountModule = {
    createInlineEditor: jest.fn(() => realEditor),
    selectionBoundary: jest.fn(() => ({ atStart: true, atEnd: false })),
  }
  importMount = jest.fn(() => mountModule)
  prefetchCodeHighlighter = jest.fn()
  jest.unstable_mockModule('../lexical_inline_editor', () => importMount())
  jest.unstable_mockModule('../../lib/utils/markdown', () => ({ prefetchCodeHighlighter }))
  const facade = await import('../lazy_inline_editor')
  // Record every session so afterEach can tear down its document listeners.
  const createInlineEditor = (...args) => {
    const editor = facade.createInlineEditor(...args)
    sessions.push(editor)
    return editor
  }
  return { ...facade, createInlineEditor }
}

let sessions = []

const flush = () => new Promise((resolve) => setTimeout(resolve, 0))

function container() {
  const el = document.createElement('div')
  document.body.appendChild(el)
  return el
}

function hoverWritableRow() {
  const row = document.createElement('creative-tree-row')
  row.setAttribute('can-write', '')
  const child = document.createElement('span')
  row.appendChild(child)
  document.body.appendChild(row)
  child.dispatchEvent(new Event('pointerover', { bubbles: true }))
}

afterEach(() => {
  sessions.forEach((editor) => editor.destroy())
  sessions = []
  document.body.innerHTML = ''
  jest.restoreAllMocks()
})

describe('lazy inline editor facade', () => {
  test('requires a container', async () => {
    const { createInlineEditor } = await loadFacade()
    expect(() => createInlineEditor(null)).toThrow('Lexical editor container not found')
  })

  test('does not load the editor chunk until editing starts', async () => {
    const { createInlineEditor } = await loadFacade()
    const el = container()
    const editor = createInlineEditor(el, { onChange: jest.fn() })
    await flush()

    expect(el.dataset.editorReady).toBe('false')
    expect(importMount).not.toHaveBeenCalled()
    expect(editor.getDeletedAttachments()).toEqual([])
    expect(editor.selectionBoundary({})).toEqual({ atStart: false, atEnd: false })
  })

  test('mounts with the latest queued content and delegates the queued focus', async () => {
    const { createInlineEditor } = await loadFacade()
    const el = container()
    const onChange = jest.fn()
    const editor = createInlineEditor(el, { onChange })

    editor.load('<p>old</p>', 'k1')
    editor.focus()
    editor.reset('k2')
    editor.load(null, 'k3')
    editor.focusAtStart()
    await flush()

    expect(mountModule.createInlineEditor).toHaveBeenCalledTimes(1)
    expect(mountModule.createInlineEditor).toHaveBeenCalledWith(el, {
      onChange,
      initialContent: { html: '', key: 'k3' },
    })
    expect(realEditor.focusAtStart).toHaveBeenCalledTimes(1)
    expect(realEditor.focus).not.toHaveBeenCalled()
    expect(realEditor.load).not.toHaveBeenCalled()
    expect(prefetchCodeHighlighter).toHaveBeenCalledTimes(1)
  })

  test('mounts empty when focus comes first', async () => {
    const { createInlineEditor } = await loadFacade()
    const el = container()
    createInlineEditor(el).focus()
    await flush()

    expect(mountModule.createInlineEditor).toHaveBeenCalledWith(el, { initialContent: null })
    expect(realEditor.focus).toHaveBeenCalledTimes(1)
  })

  test('forwards calls straight to the mounted editor', async () => {
    const { createInlineEditor } = await loadFacade()
    const editor = createInlineEditor(container())
    editor.load('<p>a</p>', 'a')
    await flush()

    editor.load('<p>b</p>', 'b')
    editor.reset('c')
    editor.focus()
    editor.focusAtStart()

    expect(realEditor.load).toHaveBeenNthCalledWith(1, '<p>b</p>', 'b')
    expect(realEditor.load).toHaveBeenNthCalledWith(2, '', 'c')
    expect(realEditor.focus).toHaveBeenCalledTimes(1)
    expect(realEditor.focusAtStart).toHaveBeenCalledTimes(1)
    expect(editor.getDeletedAttachments()).toEqual([7])
    expect(editor.selectionBoundary('editor')).toEqual({ atStart: true, atEnd: false })
    expect(mountModule.selectionBoundary).toHaveBeenCalledWith('editor')
    expect(mountModule.createInlineEditor).toHaveBeenCalledTimes(1)
  })

  test('destroy before the chunk arrives cancels the mount', async () => {
    const { createInlineEditor } = await loadFacade()
    const el = container()
    const editor = createInlineEditor(el)
    editor.load('<p>x</p>', 'x')
    editor.destroy()
    await flush()

    expect(mountModule.createInlineEditor).not.toHaveBeenCalled()
    expect(el.dataset.editorReady).toBeUndefined()

    editor.load('<p>y</p>', 'y')
    await flush()
    expect(mountModule.createInlineEditor).not.toHaveBeenCalled()
  })

  test('destroy unmounts a mounted editor once', async () => {
    const { createInlineEditor } = await loadFacade()
    const editor = createInlineEditor(container())
    editor.focus()
    await flush()

    editor.destroy()
    editor.destroy()
    editor.focus()
    await flush()

    expect(realEditor.destroy).toHaveBeenCalledTimes(1)
    expect(realEditor.focus).toHaveBeenCalledTimes(1)
    expect(mountModule.createInlineEditor).toHaveBeenCalledTimes(1)
  })

  test('separate sessions share one chunk download', async () => {
    const { createInlineEditor } = await loadFacade()
    const first = createInlineEditor(container())
    first.focus()
    await flush()
    first.destroy()

    createInlineEditor(container()).focus()
    await flush()

    expect(importMount).toHaveBeenCalledTimes(1)
    expect(mountModule.createInlineEditor).toHaveBeenCalledTimes(2)
  })

  test('prefetches the chunk when the pointer enters a writable row', async () => {
    const { createInlineEditor } = await loadFacade()
    createInlineEditor(container())

    document.body.appendChild(document.createElement('p')).dispatchEvent(new Event('pointerover', { bubbles: true }))
    await flush()
    expect(importMount).not.toHaveBeenCalled()

    hoverWritableRow()
    await flush()
    expect(importMount).toHaveBeenCalledTimes(1)
    expect(mountModule.createInlineEditor).not.toHaveBeenCalled()
  })

  test('stops listening for intent once destroyed', async () => {
    const { createInlineEditor } = await loadFacade()
    createInlineEditor(container()).destroy()

    hoverWritableRow()
    await flush()
    expect(importMount).not.toHaveBeenCalled()
  })

  test('logs a failed import, keeps the page working, and retries on the next edit', async () => {
    const { createInlineEditor, loadInlineEditorModule } = await loadFacade()
    const error = jest.spyOn(console, 'error').mockImplementation(() => {})
    importMount.mockImplementationOnce(() => { throw new Error('chunk failed') })
    const el = container()
    const editor = createInlineEditor(el)

    editor.load('<p>x</p>', 'x')
    await flush()

    expect(error).toHaveBeenCalledWith('Inline editor failed to load', expect.any(Error))
    expect(el.dataset.editorReady).toBe('false')
    expect(editor.getDeletedAttachments()).toEqual([])

    jest.resetModules()
    jest.unstable_mockModule('../lexical_inline_editor', () => importMount())
    editor.focus()
    await flush()
    await loadInlineEditorModule()

    expect(mountModule.createInlineEditor).toHaveBeenCalledWith(el, { initialContent: { html: '<p>x</p>', key: 'x' } })
    expect(realEditor.focus).toHaveBeenCalledTimes(1)
  })

  test('logs a failed intent prefetch', async () => {
    const { createInlineEditor } = await loadFacade()
    const error = jest.spyOn(console, 'error').mockImplementation(() => {})
    importMount.mockImplementationOnce(() => { throw new Error('chunk failed') })
    createInlineEditor(container())

    hoverWritableRow()
    await flush()

    expect(error).toHaveBeenCalledWith('Inline editor failed to load', expect.any(Error))
  })
})
