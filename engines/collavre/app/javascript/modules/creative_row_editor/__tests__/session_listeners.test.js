/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'

const holdRenderForCreatesMock = jest.fn()
const warnBeforeUnloadMock = jest.fn()
const purgeOnUnloadMock = jest.fn()
const delegatedHandler = jest.fn()
const createDelegatedClickHandlerMock = jest.fn(() => delegatedHandler)
const confirmDialogMock = jest.fn()
const alertDialogMock = jest.fn()

jest.unstable_mockModule('../../background_creative_create', () => ({
  holdRenderForCreates: holdRenderForCreatesMock,
  warnBeforeUnload: warnBeforeUnloadMock,
  purgeOnUnload: purgeOnUnloadMock,
}))
jest.unstable_mockModule('../../creative_row_editor_delegated_clicks', () => ({
  createDelegatedClickHandler: createDelegatedClickHandlerMock,
}))
jest.unstable_mockModule('../../../lib/utils/dialog', () => ({
  confirmDialog: confirmDialogMock,
  alertDialog: alertDialogMock,
}))

const { createListenerRegistry } = await import('../../dom_listener_registry')
const { initializeEventListeners, bindQueueListeners, bindDraftGuards } = await import('../session_listeners')

function statusEl() {
  const el = document.createElement('span')
  el.id = 'inline-save-status'
  el.dataset.labelError = 'Error'
  document.body.appendChild(el)
  return el
}

function buildSession(overrides = {}) {
  const template = document.createElement('div')
  const form = document.createElement('form')
  const parentInput = document.createElement('input')
  parentInput.value = '3'
  const creatives = document.createElement('div')
  creatives.id = 'creatives'
  const tree = document.createElement('div')
  tree.className = 'creative-tree'
  creatives.appendChild(tree)
  document.body.append(template, creatives)
  return {
    listeners: createListenerRegistry(),
    template,
    form,
    parentInput,
    currentTree: tree,
    isDirty: false,
    pendingSave: false,
    keptUnsavedTree: null,
    editingPingInterval: null,
    typeEditor: { value: undefined },
    lexicalEditor: { getDeletedAttachments: jest.fn(() => ['sig-1', 'sig-2']) },
    deleteAttachment: jest.fn(),
    handleEditButtonClick: jest.fn(),
    closeByUser: jest.fn(),
    captureBufferSnapshot: jest.fn(() => ({ content: '<p>x</p>', emptyContent: '<p>x</p>', emptyContentType: 'html' })),
    saveForm: jest.fn(() => Promise.resolve()),
    updateActionButtonStates: jest.fn(),
    ...overrides,
  }
}

let sessions = []
function track(session) {
  sessions.push(session)
  return session
}

beforeEach(() => {
  document.body.innerHTML = ''
  jest.clearAllMocks()
})

afterEach(() => {
  sessions.forEach((session) => {
    session.listeners.releaseAll()
    clearInterval(session.editingPingInterval)
  })
  sessions = []
})

describe('initializeEventListeners', () => {
  test('creative-edit-click opens the event\'s tree, falling back to the button\'s tree', () => {
    const session = track(buildSession())
    initializeEventListeners(session, jest.fn())

    const event = new CustomEvent('creative-edit-click', { detail: { treeElement: session.currentTree }, cancelable: true })
    document.dispatchEvent(event)
    expect(event.defaultPrevented).toBe(true)
    expect(session.handleEditButtonClick).toHaveBeenCalledWith(session.currentTree)

    const button = document.createElement('button')
    session.currentTree.appendChild(button)
    document.dispatchEvent(new CustomEvent('creative-edit-click', { detail: { button } }))
    expect(session.handleEditButtonClick).toHaveBeenCalledTimes(2)
    expect(session.handleEditButtonClick.mock.calls[1][0]).toBe(session.currentTree)
  })

  test('creative-edit-click without a tree is ignored', () => {
    const session = track(buildSession())
    initializeEventListeners(session, jest.fn())
    const event = new CustomEvent('creative-edit-click', { cancelable: true })
    document.dispatchEvent(event)
    document.dispatchEvent(new CustomEvent('creative-edit-click', { detail: { button: document.createElement('button') } }))
    expect(event.defaultPrevented).toBe(false)
    expect(session.handleEditButtonClick).not.toHaveBeenCalled()
  })

  test('a page-level Enter clicks the add button', () => {
    const session = track(buildSession())
    initializeEventListeners(session, jest.fn())
    document.body.insertAdjacentHTML('beforeend', '<div class="creative-actions-row"><button class="add-creative-btn"></button></div>')
    const addButton = document.querySelector('.add-creative-btn')
    const onClick = jest.fn()
    addButton.addEventListener('click', onClick)
    document.body.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }))
    expect(onClick).toHaveBeenCalledTimes(1)
  })

  test('wires the delegated body click handler to the session', () => {
    const session = track(buildSession())
    const startNew = jest.fn()
    initializeEventListeners(session, startNew)
    const options = createDelegatedClickHandlerMock.mock.calls[0][0]
    expect(options.template).toBe(session.template)
    expect(options.startNew).toBe(startNew)
    expect(options.handleEditButtonClick).toBe(session.handleEditButtonClick)
    options.hideCurrent()
    expect(session.closeByUser).toHaveBeenCalledTimes(1)

    document.body.click()
    expect(delegatedHandler).toHaveBeenCalledTimes(1)
  })

  test('the listeners are released with the registry', () => {
    const session = buildSession()
    initializeEventListeners(session, jest.fn())
    session.listeners.releaseAll()
    document.dispatchEvent(new CustomEvent('creative-edit-click', { detail: { treeElement: session.currentTree } }))
    expect(session.handleEditButtonClick).not.toHaveBeenCalled()
  })
})

describe('bindQueueListeners', () => {
  function failed(detail) {
    window.dispatchEvent(new CustomEvent('api-queue-request-failed', { detail }))
  }

  test('deletes attachments the queue reports as deleted', () => {
    const session = track(buildSession())
    bindQueueListeners(session)
    window.dispatchEvent(new CustomEvent('api-queue-attachments-deleted', { detail: { attachmentIds: ['a', 'b'] } }))
    expect(session.deleteAttachment.mock.calls.map((c) => c[0])).toEqual(['a', 'b'])
  })

  test('ignores attachment events without ids', () => {
    const session = track(buildSession())
    bindQueueListeners(session)
    window.dispatchEvent(new CustomEvent('api-queue-attachments-deleted', { detail: { attachmentIds: [] } }))
    window.dispatchEvent(new CustomEvent('api-queue-attachments-deleted'))
    expect(session.deleteAttachment).not.toHaveBeenCalled()
  })

  test('a failed request for the open creative alerts with the server message and re-arms the save', () => {
    jest.spyOn(console, 'error').mockImplementation(() => {})
    jest.spyOn(console, 'log').mockImplementation(() => {})
    const status = statusEl()
    const session = track(buildSession())
    session.form.dataset.creativeId = '23'
    session.currentTree.id = 'creative-23'
    bindQueueListeners(session)
    failed({ item: { path: '/creatives/23', method: 'PATCH' }, error: { errors: ['Not allowed'] } })

    expect(alertDialogMock).toHaveBeenCalledWith('Not allowed')
    expect(session.currentTree.dataset.saveState).toBe('error')
    expect(session.isDirty).toBe(true)
    expect(session.pendingSave).toBe(true)
    expect(status.dataset.state).toBe('error')
    expect(session.updateActionButtonStates).toHaveBeenCalled()
  })

  test('a failure for another creative with a similar id leaves the open row alone', () => {
    jest.spyOn(console, 'error').mockImplementation(() => {})
    const session = track(buildSession())
    session.form.dataset.creativeId = '23'
    const otherTree = document.createElement('div')
    otherTree.id = 'creative-123'
    document.body.appendChild(otherTree)
    bindQueueListeners(session)
    failed({ item: { path: '/creatives/123', method: 'POST' }, error: new Error('500') })

    expect(alertDialogMock).toHaveBeenCalledWith('Failed to save changes. Please check your connection and try again.')
    expect(otherTree.dataset.saveState).toBe('error')
    expect(session.isDirty).toBe(false)
    expect(session.updateActionButtonStates).not.toHaveBeenCalled()
  })

  test('a 404 on a PATCH (deleted creative) does not alert, by status or by message', () => {
    jest.spyOn(console, 'error').mockImplementation(() => {})
    const session = track(buildSession())
    bindQueueListeners(session)
    failed({ item: { path: '/creatives/5', method: 'PATCH' }, error: { status: 404 } })
    failed({ item: { path: '/creatives/5', method: 'PATCH' }, error: new Error('HTTP 404') })
    expect(alertDialogMock).not.toHaveBeenCalled()
  })

  test('a 404 on a non-PATCH, or an error-less failure, still alerts', () => {
    jest.spyOn(console, 'error').mockImplementation(() => {})
    const session = track(buildSession())
    bindQueueListeners(session)
    failed({ item: { path: '/creatives/5', method: 'POST' }, error: { status: 404 } })
    failed({ item: { path: '/other', method: 'PATCH' }, error: null })
    expect(alertDialogMock).toHaveBeenCalledTimes(2)
  })
})

describe('bindDraftGuards', () => {
  function renderGuardArgs() {
    return holdRenderForCreatesMock.mock.calls.at(-1)
  }

  test('turbo:before-cache stops the editing ping', () => {
    const session = track(buildSession())
    session.editingPingInterval = setInterval(() => {}, 1000)
    bindDraftGuards(session)
    document.dispatchEvent(new Event('turbo:before-cache'))
    expect(session.editingPingInterval).toBeNull()
  })

  test('both render events go through holdRenderForCreates with the open-row guard', () => {
    const session = track(buildSession())
    bindDraftGuards(session)
    const frameEvent = new Event('turbo:before-frame-render')
    document.dispatchEvent(frameEvent)
    document.dispatchEvent(new Event('turbo:before-render'))
    expect(holdRenderForCreatesMock).toHaveBeenCalledTimes(2)
    const [event, confirm, openRow, deleteAttachment] = holdRenderForCreatesMock.mock.calls[0]
    expect(event).toBe(frameEvent)
    expect(typeof confirm).toBe('function')
    expect(Object.keys(openRow).sort()).toEqual(['flush', 'keep', 'keptUnsaved', 'release'])
    expect(deleteAttachment).toBe(session.deleteAttachment)
  })

  test('agreeing to discard a failed draft purges the open new row\'s removed uploads', async () => {
    const session = track(buildSession())
    session.form.dataset.discardFailedDraftMessage = 'Discard?'
    bindDraftGuards(session)
    const creatives = document.getElementById('creatives')
    creatives.dispatchEvent(new Event('turbo:before-render', { bubbles: true }))
    confirmDialogMock.mockResolvedValueOnce(true)
    await expect(renderGuardArgs()[1]()).resolves.toBe(true)
    expect(confirmDialogMock).toHaveBeenCalledWith('Discard?', { danger: true })
    expect(session.deleteAttachment.mock.calls.map((c) => c[0])).toEqual(['sig-1', 'sig-2'])
  })

  test('declining keeps the uploads', async () => {
    const session = track(buildSession())
    bindDraftGuards(session)
    document.getElementById('creatives').dispatchEvent(new Event('turbo:before-render', { bubbles: true }))
    confirmDialogMock.mockResolvedValueOnce(false)
    await expect(renderGuardArgs()[1]()).resolves.toBe(false)
    expect(session.deleteAttachment).not.toHaveBeenCalled()
  })

  describe('open-row guard', () => {
    function guard(session) {
      bindDraftGuards(session)
      document.dispatchEvent(new Event('turbo:before-render'))
      return renderGuardArgs()[2]
    }

    test('flush saves an unsaved open row inside the render target', async () => {
      const session = track(buildSession({ isDirty: true }))
      const openRow = guard(session)
      const creatives = document.getElementById('creatives')
      await expect(openRow.flush(creatives)).resolves.toBe(false)
      expect(session.saveForm).toHaveBeenCalledWith(session.currentTree, '3')
      expect(session.keptUnsavedTree).toBeNull()
    })

    test('a failed flush (HTTP error or rejection) keeps the row as unsaved', async () => {
      const session = track(buildSession({ pendingSave: true }))
      const openRow = guard(session)
      const creatives = document.getElementById('creatives')
      session.saveForm.mockResolvedValueOnce({ ok: false })
      await expect(openRow.flush(creatives)).resolves.toBe(true)
      expect(session.keptUnsavedTree).toBe(session.currentTree)

      session.keptUnsavedTree = null
      session.saveForm.mockRejectedValueOnce(new Error('offline'))
      await expect(openRow.flush(creatives)).resolves.toBe(true)
      expect(session.keptUnsavedTree).toBe(session.currentTree)
    })

    test('flush is a no-op for a clean row, a row outside the target, or an empty buffer', () => {
      const session = track(buildSession())
      const openRow = guard(session)
      const creatives = document.getElementById('creatives')
      expect(openRow.flush(creatives)).toBeNull()

      session.isDirty = true
      expect(openRow.flush(document.createElement('div'))).toBeNull()

      session.captureBufferSnapshot.mockReturnValueOnce({ content: '', emptyContent: '', emptyContentType: 'html' })
      expect(openRow.flush(creatives)).toBeNull()
      expect(session.saveForm).not.toHaveBeenCalled()
    })

    test('a chosen type alone is worth flushing', () => {
      const session = track(buildSession({ isDirty: true, typeEditor: { value: 'task' } }))
      const openRow = guard(session)
      session.captureBufferSnapshot.mockReturnValueOnce({ content: '', emptyContent: '', emptyContentType: 'html' })
      openRow.flush(document.getElementById('creatives'))
      expect(session.saveForm).toHaveBeenCalledTimes(1)
    })

    test('keptUnsaved holds only while the kept row is still open, unsaved, and inside the target', () => {
      const session = track(buildSession({ isDirty: true }))
      const openRow = guard(session)
      const creatives = document.getElementById('creatives')
      expect(openRow.keptUnsaved(creatives)).toBe(false)
      session.keptUnsavedTree = session.currentTree
      expect(openRow.keptUnsaved(creatives)).toBe(true)
      expect(openRow.keptUnsaved(document.createElement('div'))).toBe(false)
      session.isDirty = false
      expect(openRow.keptUnsaved(creatives)).toBe(false)
      session.isDirty = true
      session.keptUnsavedTree = document.createElement('div')
      expect(openRow.keptUnsaved(creatives)).toBe(false)
    })

    test('keep restarts editing presence for the open row only when no ping is running', () => {
      const session = track(buildSession())
      session.form.dataset.creativeId = '12'
      const openRow = guard(session)
      const onStart = jest.fn()
      document.addEventListener('creative-editing:start', onStart)
      openRow.keep()
      expect(onStart).toHaveBeenCalledTimes(1)
      expect(onStart.mock.calls[0][0].detail).toEqual({ creativeId: 12 })
      expect(session.editingPingInterval).not.toBeNull()

      expect(openRow.keep()).toBe(false)
      expect(onStart).toHaveBeenCalledTimes(1)

      clearInterval(session.editingPingInterval)
      session.editingPingInterval = null
      session.currentTree = null
      expect(openRow.keep()).toBeNull()
      document.removeEventListener('creative-editing:start', onStart)
    })

    test('release purges a new row\'s removed uploads, but never a saved row\'s', () => {
      const session = track(buildSession())
      const openRow = guard(session)
      const creatives = document.getElementById('creatives')
      openRow.release(creatives)
      expect(session.deleteAttachment).toHaveBeenCalledTimes(2)

      session.deleteAttachment.mockClear()
      openRow.release(document.createElement('div'))
      session.form.dataset.creativeId = '5'
      expect(openRow.release(creatives)).toBe(false)
      expect(session.deleteAttachment).not.toHaveBeenCalled()
    })

    test('release tolerates an editor that cannot report removed uploads', () => {
      const session = track(buildSession({ lexicalEditor: {} }))
      const openRow = guard(session)
      expect(openRow.release(document.getElementById('creatives'))).toBeUndefined()
    })
  })

  test('beforeunload warns through the open-row guard', () => {
    const session = track(buildSession())
    bindDraftGuards(session)
    const event = new Event('beforeunload')
    window.dispatchEvent(event)
    expect(warnBeforeUnloadMock).toHaveBeenCalledWith(event, expect.objectContaining({ flush: expect.any(Function) }))
  })

  test('pagehide purges the open draft with keepalive deletes', () => {
    const session = track(buildSession())
    bindDraftGuards(session)
    const event = new Event('pagehide')
    window.dispatchEvent(event)
    const [received, purge, deleteOnUnload] = purgeOnUnloadMock.mock.calls[0]
    expect(received).toBe(event)

    deleteOnUnload('sig-x')
    expect(session.deleteAttachment).toHaveBeenLastCalledWith('sig-x', { keepalive: true })

    session.deleteAttachment.mockClear()
    purge()
    expect(session.deleteAttachment.mock.calls).toEqual([
      ['sig-1', { keepalive: true }],
      ['sig-2', { keepalive: true }],
    ])
  })
})
