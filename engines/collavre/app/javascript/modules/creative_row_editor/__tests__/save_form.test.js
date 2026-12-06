/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'

const apiQueue = { name: 'apiQueue' }
const saveMock = jest.fn()
const retryFailedCreativeBeforeSaveMock = jest.fn(() => Promise.resolve())
const cachedSourceAppliers = []
const cacheSavedMarkdownSourceMock = jest.fn(() => {
  const apply = jest.fn()
  cachedSourceAppliers.push(apply)
  return apply
})
const trackNewRowSaveMock = jest.fn((tree, promise) => promise)
const releaseFailedRowsMock = jest.fn()
const refreshRowMock = jest.fn()
const refreshChildrenMock = jest.fn(() => Promise.resolve())
const adoptCreatedTreeMock = jest.fn()

jest.unstable_mockModule('../../../lib/api/queue_manager', () => ({ default: apiQueue }))
jest.unstable_mockModule('../../../lib/api/creatives', () => ({ default: { save: saveMock } }))
jest.unstable_mockModule('../../failed_creative_save', () => ({
  retryFailedCreativeBeforeSave: retryFailedCreativeBeforeSaveMock,
}))
jest.unstable_mockModule('../../queued_creative_row', () => ({
  cacheSavedMarkdownSource: cacheSavedMarkdownSourceMock,
}))
jest.unstable_mockModule('../../background_creative_create', () => ({
  trackNewRowSave: trackNewRowSaveMock,
  releaseFailedRows: releaseFailedRowsMock,
}))
jest.unstable_mockModule('../tree_refresh', () => ({
  refreshRow: refreshRowMock,
  refreshChildren: refreshChildrenMock,
}))
jest.unstable_mockModule('../row_creation', () => ({
  adoptCreatedTree: adoptCreatedTreeMock,
}))
jest.unstable_mockModule('../../../lib/utils/markdown', () => ({
  renderMarkdown: (md) => `<p>${md}</p>`,
}))

const { CreativeSaveQueue } = await import('../../creative_save_queue')
const { saveForm } = await import('../save_form')

function field(value = '') {
  const el = document.createElement('input')
  el.value = value
  return el
}

function statusEl() {
  const el = document.createElement('span')
  el.id = 'inline-save-status'
  el.dataset.labelPending = 'Pending'
  el.dataset.labelSaving = 'Saving'
  el.dataset.labelSaved = 'Saved'
  el.dataset.labelError = 'Error'
  document.body.appendChild(el)
  return el
}

function response(body, { ok = true } = {}) {
  return { ok, text: () => Promise.resolve(body) }
}

function buildSession(overrides = {}) {
  const form = document.createElement('form')
  form.setAttribute('action', '/creatives')
  const tree = document.createElement('div')
  const progressInput = document.createElement('input')
  progressInput.type = 'checkbox'
  const progressHiddenInput = document.createElement('input')
  progressHiddenInput.type = 'hidden'
  const session = {
    form,
    currentTree: tree,
    currentRowElement: document.createElement('creative-tree-row'),
    methodInput: field(''),
    parentInput: field('3'),
    descriptionInput: field('<p>hello</p>'),
    contentTypeInput: field('html'),
    markdownSourceInput: field(''),
    markdownEditorInput: field(''),
    markdownTextarea: document.createElement('textarea'),
    progressInput,
    progressHiddenInput,
    originIdInput: field(''),
    markdownMode: false,
    originalProgress: 0,
    originalContent: '',
    originalOriginId: '',
    isDirty: true,
    pendingSave: true,
    uploadsPending: false,
    completionCascadePending: false,
    saveQueue: new CreativeSaveQueue(),
    typeEditor: {
      value: undefined,
      selectedValue: undefined,
      acknowledgeSave: jest.fn((snapshot) => snapshot),
      failed: jest.fn((r) => r),
    },
    lexicalEditor: { getDeletedAttachments: jest.fn(() => []) },
    deleteAttachment: jest.fn(),
    applyDeferredAnchor: jest.fn(() => undefined),
    queueSaveIfDirty: jest.fn(),
    updateActionButtonStates: jest.fn(),
    ...overrides,
  }
  return session
}

beforeEach(() => {
  document.body.innerHTML = ''
  jest.clearAllMocks()
  cachedSourceAppliers.length = 0
})

describe('saveForm', () => {
  test('labels the bound row pending before waiting, then saving, then saved (POST)', async () => {
    const status = statusEl()
    const session = buildSession()
    const tree = session.currentTree
    let statusDuringRequest
    saveMock.mockImplementationOnce(() => {
      statusDuringRequest = status.textContent
      return Promise.resolve(response('{"id": 5}'))
    })
    const pending = saveForm(session, tree, '3')
    expect(status.textContent).toBe('Pending')
    await pending

    expect(statusDuringRequest).toBe('Saving')
    expect(saveMock).toHaveBeenCalledWith('http://localhost/creatives', 'POST', session.form)
    expect(session.form.getAttribute('action')).toBe('/creatives/5')
    expect(session.methodInput.value).toBe('patch')
    expect(session.form.dataset.creativeId).toBe('5')
    expect(adoptCreatedTreeMock).toHaveBeenCalledWith(session, tree, { id: 5 }, { parentId: '3', fallbackRow: session.currentRowElement })
    expect(refreshRowMock).not.toHaveBeenCalled()
    expect(session.updateActionButtonStates).toHaveBeenCalled()
    expect(session.isDirty).toBe(false)
    expect(session.pendingSave).toBe(false)
    expect(session.originalContent).toBe('<p>hello</p>')
    expect(status.textContent).toBe('Saved')
    expect(trackNewRowSaveMock).toHaveBeenCalledWith(tree, expect.any(Promise))
    expect(releaseFailedRowsMock).toHaveBeenCalledWith(tree)
    expect(retryFailedCreativeBeforeSaveMock).toHaveBeenCalledWith(apiQueue, undefined, expect.any(Function), tree)
  })

  test('the retry hook flushes queued saves for the same tree', async () => {
    const session = buildSession()
    retryFailedCreativeBeforeSaveMock.mockImplementationOnce((queue, id, flush) => Promise.resolve(flush()))
    saveMock.mockResolvedValueOnce(response(''))
    await saveForm(session, session.currentTree, '3')
    expect(session.queueSaveIfDirty).toHaveBeenCalledWith(session.currentTree)
  })

  test('a PATCH refreshes the row and does not re-adopt it', async () => {
    const session = buildSession()
    session.methodInput.value = 'patch'
    session.form.dataset.creativeId = '42'
    saveMock.mockResolvedValueOnce(response('{"id": 42}'))
    await saveForm(session, session.currentTree, '3')
    expect(saveMock.mock.calls[0][1]).toBe('PATCH')
    expect(refreshRowMock).toHaveBeenCalledWith(session.currentTree)
    expect(adoptCreatedTreeMock).not.toHaveBeenCalled()
  })

  test('a POST response without an id (empty or invalid body) adopts nothing', async () => {
    const session = buildSession()
    saveMock.mockResolvedValueOnce(response(''))
    await saveForm(session, session.currentTree, '3')
    saveMock.mockResolvedValueOnce(response('not json'))
    session.pendingSave = true
    await saveForm(session, session.currentTree, '3')
    expect(adoptCreatedTreeMock).not.toHaveBeenCalled()
    expect(session.form.dataset.creativeId).toBeUndefined()
  })

  test('a cascading progress save refreshes the children and clears the flag', async () => {
    const session = buildSession({ completionCascadePending: true })
    session.methodInput.value = 'patch'
    saveMock.mockResolvedValueOnce(response('{}'))
    await saveForm(session, session.currentTree, '3')
    expect(refreshChildrenMock).toHaveBeenCalledWith(session.currentTree)
    expect(session.completionCascadePending).toBe(false)
  })

  test('a cascade with no tree skips the children refresh', async () => {
    const session = buildSession({ completionCascadePending: true })
    saveMock.mockResolvedValueOnce(response('{}'))
    await saveForm(session, undefined, '3')
    expect(refreshChildrenMock).not.toHaveBeenCalled()
    expect(session.completionCascadePending).toBe(true)
  })

  test('deletes attachments removed from the editor after a successful save', async () => {
    const session = buildSession({ lexicalEditor: { getDeletedAttachments: () => ['sig-a', 'sig-b'] } })
    saveMock.mockResolvedValueOnce(response('{}'))
    await saveForm(session, session.currentTree, '3')
    expect(session.deleteAttachment.mock.calls.map((c) => c[0])).toEqual(['sig-a', 'sig-b'])
  })

  test('deletes nothing when there are no removed attachments or no editor', async () => {
    for (const lexicalEditor of [{ getDeletedAttachments: () => [] }, { getDeletedAttachments: () => null }, null]) {
      const session = buildSession({ lexicalEditor })
      saveMock.mockResolvedValueOnce(response('{}'))
      await saveForm(session, session.currentTree, '3')
      expect(session.deleteAttachment).not.toHaveBeenCalled()
    }
  })

  test('edits made during the save leave the label pending', async () => {
    const status = statusEl()
    const session = buildSession()
    saveMock.mockImplementationOnce(() => {
      session.descriptionInput.value = '<p>hello again</p>'
      return Promise.resolve(response('{}'))
    })
    await saveForm(session, session.currentTree, '3')
    expect(session.isDirty).toBe(true)
    expect(status.textContent).toBe('Pending')
  })

  test('a re-armed pendingSave during the save leaves the label pending', async () => {
    const status = statusEl()
    const session = buildSession({ isDirty: false })
    saveMock.mockImplementationOnce(() => {
      session.pendingSave = true
      return Promise.resolve(response('{}'))
    })
    await saveForm(session, session.currentTree, '3')
    expect(status.textContent).toBe('Pending')
  })

  test('an HTTP error marks the status failed and returns the type editor\'s verdict', async () => {
    const status = statusEl()
    const session = buildSession()
    const failedResponse = { ok: false }
    session.typeEditor.failed.mockReturnValueOnce('handled')
    saveMock.mockResolvedValueOnce(failedResponse)
    await expect(saveForm(session, session.currentTree, '3')).resolves.toBe('handled')
    expect(session.typeEditor.failed).toHaveBeenCalledWith(failedResponse)
    expect(status.dataset.state).toBe('error')
  })

  test('a rejected request marks the status failed and propagates the error', async () => {
    const status = statusEl()
    const session = buildSession()
    saveMock.mockRejectedValueOnce(new Error('offline'))
    await expect(saveForm(session, session.currentTree, '3')).rejects.toThrow('offline')
    expect(status.dataset.state).toBe('error')
    expect(releaseFailedRowsMock).toHaveBeenCalled()
  })

  test('progress inputs are disabled during a save that does not persist progress, then restored', async () => {
    const session = buildSession()
    let disabledDuringRequest
    saveMock.mockImplementationOnce(() => {
      disabledDuringRequest = [session.progressInput.disabled, session.progressHiddenInput.disabled]
      return Promise.resolve(response('{}'))
    })
    await saveForm(session, session.currentTree, '3')
    expect(disabledDuringRequest).toEqual([true, true])
    expect(session.progressInput.disabled).toBe(false)
    expect(session.progressHiddenInput.disabled).toBe(false)
  })

  test('a changed checkbox is submitted and becomes the new baseline', async () => {
    const session = buildSession()
    session.progressInput.checked = true
    let disabledDuringRequest
    saveMock.mockImplementationOnce(() => {
      disabledDuringRequest = session.progressInput.disabled
      return Promise.resolve(response('{}'))
    })
    await saveForm(session, session.currentTree, '3')
    expect(disabledDuringRequest).toBe(false)
    expect(session.originalProgress).toBe(1)
  })

  test('an empty buffer is not sent and clears the bound row\'s label', async () => {
    const status = statusEl()
    const session = buildSession()
    session.descriptionInput.value = ''
    await expect(saveForm(session, session.currentTree, '3')).resolves.toBeUndefined()
    expect(saveMock).not.toHaveBeenCalled()
    expect(session.pendingSave).toBe(false)
    expect(status.dataset.state).toBe('')
  })

  test('an empty buffer for a row the editor left leaves the label alone', async () => {
    const status = statusEl()
    const session = buildSession({ isDirty: false, pendingSave: false })
    session.descriptionInput.value = ''
    status.dataset.state = 'saved'
    await saveForm(session, document.createElement('div'), '3')
    expect(status.dataset.state).toBe('saved')
  })

  test('a form without an action sends nothing', async () => {
    const session = buildSession()
    session.form = { action: '', dataset: {} }
    await saveForm(session, session.currentTree, '3')
    expect(saveMock).not.toHaveBeenCalled()
    expect(session.pendingSave).toBe(false)
  })

  test('a save for a row the editor has left does not touch the label', async () => {
    const status = statusEl()
    const session = buildSession()
    status.textContent = 'untouched'
    saveMock.mockResolvedValueOnce(response('{}'))
    await saveForm(session, document.createElement('div'), '3')
    expect(status.textContent).toBe('untouched')
  })

  test('no pending label when nothing is dirty or saving', async () => {
    const status = statusEl()
    const session = buildSession({ isDirty: false, pendingSave: false })
    status.textContent = 'untouched'
    saveMock.mockImplementationOnce(() => {
      expect(status.textContent).toBe('Saving')
      return Promise.resolve(response('{}'))
    })
    const pending = saveForm(session, session.currentTree, '3')
    expect(status.textContent).toBe('untouched')
    await pending
  })

  test('waits for the deferred anchor before sending', async () => {
    const session = buildSession()
    let releaseAnchor
    session.applyDeferredAnchor.mockReturnValueOnce(new Promise((resolve) => { releaseAnchor = resolve }))
    saveMock.mockResolvedValueOnce(response('{}'))
    const pending = saveForm(session, session.currentTree, '3')
    await new Promise((resolve) => setTimeout(resolve, 0))
    expect(saveMock).not.toHaveBeenCalled()
    expect(session.saveQueue.saving).toBe(true)
    releaseAnchor()
    await pending
    expect(saveMock).toHaveBeenCalledTimes(1)
  })

  test('waits for pending uploads before sending', async () => {
    const session = buildSession({ uploadsPending: true })
    saveMock.mockResolvedValueOnce(response('{}'))
    const pending = saveForm(session, session.currentTree, '3')
    await new Promise((resolve) => setTimeout(resolve, 0))
    expect(saveMock).not.toHaveBeenCalled()
    session.resolveUploadCompletion()
    await pending
    expect(saveMock).toHaveBeenCalledTimes(1)
  })

  test('markdown mode syncs the textarea and applies the server\'s rewritten source', async () => {
    const session = buildSession({ markdownMode: true })
    session.contentTypeInput.value = 'markdown'
    session.markdownTextarea.value = '![](data:image/png;base64,AA)'
    saveMock.mockResolvedValueOnce(response(JSON.stringify({ markdown_source: '![](/blob/1)' })))
    await saveForm(session, session.currentTree, '3')
    expect(session.markdownTextarea.value).toBe('![](/blob/1)')
    expect(session.markdownSourceInput.value).toBe('![](/blob/1)')
    expect(cachedSourceAppliers[0]).toHaveBeenCalledWith('![](/blob/1)', '![](data:image/png;base64,AA)')
    expect(session.typeEditor.acknowledgeSave).toHaveBeenCalledWith(
      expect.objectContaining({ markdownSource: '![](/blob/1)' }), { markdown_source: '![](/blob/1)' }, session.currentTree, session.currentTree)
    expect(session.originalContent).toBe('![](/blob/1)')
    expect(session.isDirty).toBe(false)
  })

  test('markdown mode with a missing textarea saves as empty content', async () => {
    const session = buildSession({ markdownMode: true, markdownTextarea: null, typeEditor: {
      value: 'task', selectedValue: 'task', acknowledgeSave: jest.fn((s) => s), failed: jest.fn(),
    } })
    session.contentTypeInput.value = 'markdown'
    saveMock.mockResolvedValueOnce(response('{}'))
    await saveForm(session, session.currentTree, '3')
    expect(saveMock).toHaveBeenCalledTimes(1)
    expect(session.originalContent).toBe('')
  })

  test('tolerates missing optional inputs', async () => {
    const session = buildSession({
      contentTypeInput: null, markdownSourceInput: null, markdownEditorInput: null, originIdInput: null,
      progressInput: null, progressHiddenInput: null,
    })
    saveMock.mockResolvedValueOnce(response('{}'))
    await saveForm(session, session.currentTree, '3')
    expect(saveMock).toHaveBeenCalledTimes(1)
    expect(session.originalOriginId).toBe('')
  })
})
