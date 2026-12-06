/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'

// Covers the entry module (../../creative_row_editor.js): session setup and
// teardown, the inline-editor callbacks it wires, the api queue start-up, the
// attachment deleter it hands the session, window.creativeRowEditor.flush, and
// normalizeStartSpec.

let editorOptions = null
let editorFactory = null
const save = jest.fn()

jest.unstable_mockModule('../../lazy_inline_editor', () => ({
  createInlineEditor: jest.fn((container, options) => editorFactory(container, options)),
}))
jest.unstable_mockModule('../../creative_row_editor_delegated_clicks', () => ({
  createDelegatedClickHandler: jest.fn(() => jest.fn()),
}))
jest.unstable_mockModule('../../../lib/utils/dialog', () => ({
  alertDialog: jest.fn(),
  confirmDialog: jest.fn(() => Promise.resolve(true)),
}))
jest.unstable_mockModule('../../../lib/api/creatives', () => ({
  default: {
    save,
    get: jest.fn(() => Promise.resolve({})),
    loadChildren: jest.fn(() => Promise.resolve({ creatives: [] })),
  },
}))
const queue = {
  initialize: jest.fn(), start: jest.fn(), enqueue: jest.fn(),
  waitFor: jest.fn(() => Promise.resolve()), failedItems: [], queue: [],
  unacknowledgedBody: jest.fn(), removeByDedupeKey: jest.fn(),
}
jest.unstable_mockModule('../../../lib/api/queue_manager', () => ({ default: queue }))

const { initializeCreativeRowEditor, normalizeStartSpec } = await import('../../creative_row_editor')
const {
  appendExistingRow, buildEditorDom, defineTreeRowStub, flush,
} = await import('../../__tests__/support/inline_editor_dom')

function fakeEditor() {
  return {
    destroy: jest.fn(),
    load: jest.fn(),
    focus: jest.fn(),
    reset: jest.fn(),
    getDeletedAttachments: jest.fn(() => []),
    selectionBoundary: jest.fn(() => ({ atStart: false, atEnd: false })),
  }
}

function mountTemplate() {
  const frame = document.getElementById('center-frame')
  frame.innerHTML = ''
  return buildEditorDom(frame, { saveFailedMessage: 'Save failed' })
}

function openRow(tree) {
  document.dispatchEvent(new CustomEvent('creative-edit-click', { detail: { treeElement: tree } }))
}

async function flushPromises() {
  for (let i = 0; i < 20; i += 1) await Promise.resolve()
}

let consoleError
const intervals = []

beforeAll(() => defineTreeRowStub())

beforeEach(() => {
  document.body.innerHTML = '<div id="creatives"></div><div id="center-frame"></div>'
  document.body.dataset.currentUserId = '7'
  editorOptions = null
  editorFactory = (_container, options) => {
    editorOptions = options
    return fakeEditor()
  }
  save.mockReset()
  queue.initialize.mockReset()
  queue.start.mockReset()
  consoleError = jest.spyOn(console, 'error').mockImplementation(() => {})
  const realSetInterval = globalThis.setInterval
  jest.spyOn(globalThis, 'setInterval').mockImplementation((...args) => {
    const id = realSetInterval(...args)
    intervals.push(id)
    return id
  })
})

afterEach(() => {
  // Tear the test's session down while the console spy is still installed, so
  // its teardown cannot leak into the next test's assertions.
  document.body.innerHTML = ''
  document.dispatchEvent(new Event('turbo:load'))
  intervals.splice(0).forEach((id) => clearInterval(id))
  jest.restoreAllMocks()
  delete global.fetch
})

describe('normalizeStartSpec', () => {
  test('defaults missing ids to empty strings', () => {
    const container = document.createElement('div')
    const insertBefore = document.createElement('span')
    expect(normalizeStartSpec({ parentId: '3', container, insertBefore })).toEqual({
      parentId: '3', container, insertBefore, beforeId: '', afterId: '', childId: '',
    })
  })

  test('treats explicitly undefined ids as missing', () => {
    expect(normalizeStartSpec({
      parentId: '', container: null, insertBefore: null,
      beforeId: undefined, afterId: undefined, childId: undefined,
    })).toEqual({ parentId: '', container: null, insertBefore: null, beforeId: '', afterId: '', childId: '' })
  })

  test('keeps provided ids, including null, and drops unknown keys', () => {
    const result = normalizeStartSpec({
      parentId: '1', container: null, insertBefore: null,
      beforeId: '4', afterId: null, childId: '9', extra: 'x',
    })
    expect(result).toEqual({ parentId: '1', container: null, insertBefore: null, beforeId: '4', afterId: null, childId: '9' })
    expect(result).not.toHaveProperty('extra')
  })
})

describe('session setup', () => {
  test('starts the api queue scoped to the current user', () => {
    mountTemplate()
    initializeCreativeRowEditor()

    expect(queue.initialize).toHaveBeenCalledWith('7')
    expect(queue.start).toHaveBeenCalledTimes(1)
  })

  test('logs and carries on when the api queue throws while starting', () => {
    queue.initialize.mockImplementation(() => { throw new Error('boom') })
    mountTemplate()

    expect(() => initializeCreativeRowEditor()).not.toThrow()

    expect(consoleError).toHaveBeenCalledWith('CreativeRowEditor: Error initializing apiQueue:', expect.any(Error))
    expect(queue.start).not.toHaveBeenCalled()
    // The rest of the session is still wired up.
    expect(window.creativeRowEditor.isUploadPending()).toBe(false)
  })

  test('logs and keeps the session usable when the inline editor fails to mount', () => {
    editorFactory = () => { throw new Error('no lexical') }
    mountTemplate()

    initializeCreativeRowEditor()

    expect(consoleError).toHaveBeenCalledWith('CreativeRowEditor: Failed to create inline editor', expect.any(Error))
    expect(typeof window.creativeRowEditor.flush).toBe('function')
    // With no editor to destroy, a later swap tears down without errors.
    consoleError.mockClear()
    editorFactory = () => fakeEditor()
    mountTemplate()
    initializeCreativeRowEditor()
    expect(consoleError).not.toHaveBeenCalled()
  })

  test('binds the toolbar when the optional add and level buttons are not rendered', async () => {
    mountTemplate()
    ;['inline-add', 'inline-level-down', 'inline-level-up'].forEach((id) => document.getElementById(id).remove())

    expect(() => initializeCreativeRowEditor()).not.toThrow()

    const { tree } = appendExistingRow('81')
    openRow(tree)
    await flushPromises()
    document.getElementById('inline-close').click()
    await flushPromises()
    expect(document.getElementById('inline-edit-form').style.display).toBe('none')
  })

  test('skips mounting the inline editor when the template has no editor root', () => {
    const template = mountTemplate()
    template.querySelector('[data-lexical-editor-root]').remove()
    const factory = jest.fn()
    editorFactory = factory

    initializeCreativeRowEditor()

    expect(factory).not.toHaveBeenCalled()
    expect(window.creativeRowEditor.isUploadPending()).toBe(false)
  })
})

describe('inline editor callbacks', () => {
  test('onUploadStateChange marks the session as uploading', () => {
    const template = mountTemplate()
    initializeCreativeRowEditor()

    editorOptions.onUploadStateChange(true)

    expect(template.dataset.uploading).toBe('true')
    expect(document.getElementById('inline-close').disabled).toBe(true)
    expect(window.creativeRowEditor.isUploadPending()).toBe(true)

    editorOptions.onUploadStateChange(false)

    expect(template.dataset.uploading).toBeUndefined()
    expect(window.creativeRowEditor.isUploadPending()).toBe(false)
  })

  test('onEnterKey is handled and does nothing while no row is open', () => {
    mountTemplate()
    initializeCreativeRowEditor()

    expect(editorOptions.onEnterKey()).toBe(true)
    expect(document.querySelectorAll('creative-tree-row')).toHaveLength(0)
  })

  test('onEnterKey on an open row adds a new sibling row after it', async () => {
    mountTemplate()
    initializeCreativeRowEditor()
    const { tree } = appendExistingRow('11')
    openRow(tree)
    await flushPromises()

    expect(editorOptions.onEnterKey()).toBe(true)
    await flushPromises()
    await flush()

    const rows = document.querySelectorAll('#creatives > creative-tree-row')
    expect(rows).toHaveLength(2)
    expect(rows[1].getAttribute('creative-id')).toBeNull()
    expect(document.getElementById('inline-after-id').value).toBe('11')
  })
})

describe('session actions bound by the entry module', () => {
  test('onKeyDown Escape closes the open row through closeByUser', async () => {
    mountTemplate()
    initializeCreativeRowEditor()
    const { tree, row } = appendExistingRow('51')
    openRow(tree)
    await flushPromises()
    const template = document.getElementById('inline-edit-form')
    expect(template.style.display).toBe('block')

    const event = new KeyboardEvent('keydown', { key: 'Escape', cancelable: true })
    editorOptions.onKeyDown(event, {})
    await flushPromises()

    expect(event.defaultPrevented).toBe(true)
    expect(template.style.display).toBe('none')
    expect(row.style.display).toBe('')
  })

  test('the toolbar move buttons step the editor between rows', async () => {
    mountTemplate()
    initializeCreativeRowEditor()
    const first = appendExistingRow('71')
    const second = appendExistingRow('72')
    openRow(first.tree)
    await flushPromises()
    const template = document.getElementById('inline-edit-form')

    document.getElementById('inline-move-down').click()
    await flushPromises()
    expect(second.tree.contains(template)).toBe(true)

    document.getElementById('inline-move-up').click()
    await flushPromises()
    expect(first.tree.contains(template)).toBe(true)
  })

  test('a confirmed toolbar action asks through confirmForCurrent', async () => {
    const { confirmDialog } = await import('../../../lib/utils/dialog')
    confirmDialog.mockClear()
    confirmDialog.mockResolvedValueOnce(false)
    mountTemplate()
    initializeCreativeRowEditor()
    const { tree } = appendExistingRow('61')
    openRow(tree)
    await flushPromises()
    const deleteBtn = document.getElementById('inline-delete')
    deleteBtn.dataset.confirm = 'Delete it?'

    deleteBtn.click()
    await flushPromises()

    expect(confirmDialog).toHaveBeenCalledWith('Delete it?', { danger: true })
    expect(queue.removeByDedupeKey).not.toHaveBeenCalled()
  })
})

describe('teardown on a template swap', () => {
  test('logs when stopping the editing ping throws, and still destroys the editor', async () => {
    mountTemplate()
    const editors = []
    editorFactory = (_container, options) => {
      editorOptions = options
      const editor = fakeEditor()
      editors.push(editor)
      return editor
    }
    initializeCreativeRowEditor()
    const { tree } = appendExistingRow('21')
    openRow(tree)
    await flushPromises()
    // The open row is pinging; reading the form's creative id now throws.
    const form = document.getElementById('inline-edit-form-element')
    Object.defineProperty(form, 'dataset', { get() { throw new Error('detached') } })
    expect(intervals).toHaveLength(1)

    // The frame swap takes the old template (now attached inside the row) away.
    document.getElementById('inline-edit-form').remove()
    mountTemplate()
    initializeCreativeRowEditor()

    expect(consoleError).toHaveBeenCalledWith('CreativeRowEditor: Failed to stop editing ping', expect.any(Error))
    expect(editors[0].destroy).toHaveBeenCalledTimes(1)
    expect(editors).toHaveLength(2)
  })

  test('logs when destroying the inline editor throws, and still builds the new session', () => {
    mountTemplate()
    editorFactory = (_container, options) => {
      editorOptions = options
      return { ...fakeEditor(), destroy: jest.fn(() => { throw new Error('destroy failed') }) }
    }
    initializeCreativeRowEditor()
    const firstOptions = editorOptions

    const newTemplate = mountTemplate()
    initializeCreativeRowEditor()

    expect(consoleError).toHaveBeenCalledWith('CreativeRowEditor: Failed to destroy inline editor', expect.any(Error))
    expect(editorOptions).not.toBe(firstOptions)
    editorOptions.onUploadStateChange(true)
    expect(newTemplate.dataset.uploading).toBe('true')
  })

  test('tolerates an inline editor without destroy()', () => {
    mountTemplate()
    editorFactory = (_container, options) => {
      editorOptions = options
      const { destroy: _destroy, ...rest } = fakeEditor()
      return rest
    }
    initializeCreativeRowEditor()

    mountTemplate()
    initializeCreativeRowEditor()

    expect(consoleError).not.toHaveBeenCalled()
  })
})

describe('deleteAttachment', () => {
  function emitDeleted(ids) {
    window.dispatchEvent(new CustomEvent('api-queue-attachments-deleted', { detail: { attachmentIds: ids } }))
  }

  test('sends a CSRF-protected DELETE per attachment id', async () => {
    document.head.innerHTML = '<meta name="csrf-token" content="tok">'
    global.fetch = jest.fn(() => Promise.resolve({ ok: true }))
    mountTemplate()
    initializeCreativeRowEditor()

    emitDeleted(['abc'])
    await flushPromises()

    expect(global.fetch).toHaveBeenCalledWith('/attachments/abc', {
      method: 'DELETE', headers: { 'X-CSRF-Token': 'tok' }, keepalive: false,
    })
    expect(consoleError).not.toHaveBeenCalled()
  })

  test('logs a failed DELETE instead of rejecting unhandled', async () => {
    document.head.innerHTML = ''
    const error = new Error('offline')
    global.fetch = jest.fn(() => Promise.reject(error))
    mountTemplate()
    initializeCreativeRowEditor()

    emitDeleted(['xyz'])
    await flushPromises()

    expect(global.fetch).toHaveBeenCalledWith('/attachments/xyz', expect.objectContaining({
      headers: { 'X-CSRF-Token': undefined },
    }))
    expect(consoleError).toHaveBeenCalledWith('Error deleting attachment:', error)
  })

  test('ignores an empty signed id', async () => {
    global.fetch = jest.fn(() => Promise.resolve({ ok: true }))
    mountTemplate()
    initializeCreativeRowEditor()

    emitDeleted([''])
    await flushPromises()

    expect(global.fetch).not.toHaveBeenCalled()
  })
})

describe('window.creativeRowEditor.flush', () => {
  test('resolves true when there is no open row to flush', async () => {
    mountTemplate()
    initializeCreativeRowEditor()

    await expect(window.creativeRowEditor.flush()).resolves.toBe(true)
  })

  test('resolves true once the open row is saved on the server', async () => {
    save.mockResolvedValue({ ok: true, text: () => Promise.resolve('{}') })
    mountTemplate()
    initializeCreativeRowEditor()
    const { tree } = appendExistingRow('31')
    openRow(tree)
    await flushPromises()
    editorOptions.onChange({ html: '<p>edited</p>', markdown: 'edited' })

    await expect(window.creativeRowEditor.flush()).resolves.toBe(true)

    expect(save).toHaveBeenCalledWith(expect.stringContaining('/creatives/31'), 'PATCH', expect.any(HTMLFormElement))
    expect(document.getElementById('inline-edit-form').style.display).toBe('none')
  })

  test('resolves false and keeps the draft open when the save fails', async () => {
    save.mockResolvedValue({ ok: false, clone: () => ({ json: () => Promise.resolve({}) }) })
    mountTemplate()
    initializeCreativeRowEditor()
    const { tree } = appendExistingRow('41')
    openRow(tree)
    await flushPromises()
    editorOptions.onChange({ html: '<p>rejected</p>', markdown: 'rejected' })

    await expect(window.creativeRowEditor.flush()).resolves.toBe(false)

    const template = document.getElementById('inline-edit-form')
    expect(template.style.display).toBe('block')
    expect(tree.contains(template)).toBe(true)
    expect(document.getElementById('inline-creative-description').value).toBe('<p>rejected</p>')
  })
})

describe('without an api queue', () => {
  test('logs that the queue is missing and still builds the session', async () => {
    jest.resetModules()
    // Re-evaluating the module graph re-runs customElements.define() calls.
    const define = customElements.define.bind(customElements)
    jest.spyOn(customElements, 'define').mockImplementation((name, ctor) => customElements.get(name) || define(name, ctor))
    jest.unstable_mockModule('../../../lib/api/queue_manager', () => ({ default: undefined }))
    const fresh = await import('../../creative_row_editor')
    mountTemplate()

    fresh.initializeCreativeRowEditor()

    expect(consoleError).toHaveBeenCalledWith('CreativeRowEditor: apiQueue is undefined')
    expect(window.creativeRowEditor.isUploadPending()).toBe(false)
  })
})
