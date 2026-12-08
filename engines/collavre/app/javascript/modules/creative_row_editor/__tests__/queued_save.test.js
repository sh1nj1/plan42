/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'

const apiQueue = { name: 'apiQueue' }
const queuedCreativePositionMock = jest.fn(() => ({ before_id: '', after_id: '7' }))
const updateQueuedCreativeRowMock = jest.fn()
const enqueueCreativeSnapshotMock = jest.fn()
const cachedSourceAppliers = []
const cacheSavedMarkdownSourceMock = jest.fn(() => {
  const apply = jest.fn()
  cachedSourceAppliers.push(apply)
  return apply
})
// The real completion is exercised by queued_creative_row's own tests; here it
// only has to hand back a `complete` callback that runs onComplete.
let completionResult = true
const queuedCreativeCompletionMock = jest.fn((tree, onComplete) => jest.fn(() => {
  if (completionResult) onComplete()
  return completionResult
}))
const refreshRowMock = jest.fn()
const refreshChildrenMock = jest.fn(() => Promise.resolve())

jest.unstable_mockModule('../../../lib/api/queue_manager', () => ({ default: apiQueue }))
jest.unstable_mockModule('../../recovered_creative_position', () => ({
  queuedCreativePosition: queuedCreativePositionMock,
}))
jest.unstable_mockModule('../../queued_creative_row', () => ({
  updateQueuedCreativeRow: updateQueuedCreativeRowMock,
  queuedCreativeCompletion: queuedCreativeCompletionMock,
  enqueueCreativeSnapshot: enqueueCreativeSnapshotMock,
  cacheSavedMarkdownSource: cacheSavedMarkdownSourceMock,
}))
jest.unstable_mockModule('../tree_refresh', () => ({
  refreshRow: refreshRowMock,
  refreshChildren: refreshChildrenMock,
}))
jest.unstable_mockModule('../../../lib/utils/markdown', () => ({
  renderMarkdown: (md) => `<p>${md}</p>`,
}))

const {
  requestSave, scheduleSave, captureBufferSnapshot, persistQueuedSave, queueSaveIfDirty,
} = await import('../queued_save')

function field(value = '') {
  const el = document.createElement('input')
  el.value = value
  return el
}

function statusEl() {
  const el = document.createElement('span')
  el.id = 'inline-save-status'
  el.dataset.labelPending = 'Pending'
  el.dataset.labelSaved = 'Saved'
  el.dataset.labelError = 'Error'
  document.body.appendChild(el)
  return el
}

function buildSession(overrides = {}) {
  const form = document.createElement('form')
  form.dataset.creativeId = '42'
  const tree = document.createElement('div')
  tree.className = 'creative-tree'
  const progressInput = document.createElement('input')
  progressInput.type = 'checkbox'
  const markdownTextarea = document.createElement('textarea')
  return {
    form,
    currentTree: tree,
    parentInput: field('3'),
    descriptionInput: field('<p>hello</p>'),
    contentTypeInput: field('html'),
    markdownSourceInput: field(''),
    markdownEditorInput: field(''),
    markdownTextarea,
    progressInput,
    originIdInput: field(''),
    historyAnchorInput: field(''),
    changeGroupTokenInput: field(''),
    markdownMode: false,
    originalProgress: 0,
    originalContent: '',
    isDirty: true,
    pendingSave: false,
    uploadsPending: false,
    uploadCompletionPromise: null,
    resolveUploadCompletion: null,
    completionCascadePending: false,
    editorRevision: 0,
    destroyedCreativeIds: new Set(),
    typeEditor: { value: undefined },
    lexicalEditor: { getDeletedAttachments: jest.fn(() => []) },
    saveQueue: {
      saving: false,
      schedule: jest.fn(),
      runImmediately: jest.fn(),
      cancelTimer: jest.fn(),
    },
    saveForm: jest.fn(() => Promise.resolve('form-saved')),
    ...overrides,
  }
}

function lastEnqueue() {
  return enqueueCreativeSnapshotMock.mock.calls.at(-1)
}

beforeEach(() => {
  document.body.innerHTML = ''
  jest.clearAllMocks()
  cachedSourceAppliers.length = 0
  completionResult = true
})

describe('requestSave', () => {
  test('queues a PATCH for a persisted, untyped creative when no direct save is in flight', async () => {
    const session = buildSession()
    await requestSave(session)
    expect(enqueueCreativeSnapshotMock).toHaveBeenCalledTimes(1)
    expect(session.saveForm).not.toHaveBeenCalled()
  })

  test('falls back to the direct save for new rows, typed rows and while saving', async () => {
    const newRow = buildSession()
    newRow.form.dataset.creativeId = ''
    await expect(requestSave(newRow)).resolves.toBe('form-saved')
    expect(newRow.saveForm).toHaveBeenCalledWith(newRow.currentTree, '3')

    const typed = buildSession({ typeEditor: { value: 'task' } })
    const otherTree = document.createElement('div')
    requestSave(typed, otherTree, '9')
    expect(typed.saveForm).toHaveBeenCalledWith(otherTree, '9')

    const saving = buildSession()
    saving.saveQueue.saving = true
    requestSave(saving)
    expect(saving.saveForm).toHaveBeenCalledTimes(1)
    expect(enqueueCreativeSnapshotMock).not.toHaveBeenCalled()
  })
})

describe('scheduleSave', () => {
  test('skips a destroyed creative but still bumps the revision', () => {
    const session = buildSession()
    session.destroyedCreativeIds.add('42')
    scheduleSave(session)
    expect(session.editorRevision).toBe(1)
    expect(session.pendingSave).toBe(false)
    expect(session.saveQueue.schedule).not.toHaveBeenCalled()
  })

  test('debounces through the queue and labels the row pending', () => {
    const status = statusEl()
    const session = buildSession()
    session.form.dataset.creativeId = ''
    scheduleSave(session)
    expect(session.pendingSave).toBe(true)
    expect(status.textContent).toBe('Pending')
    expect(session.saveQueue.schedule).toHaveBeenCalledTimes(1)
    session.saveQueue.schedule.mock.calls[0][0]()
    expect(session.saveForm).toHaveBeenCalledWith(session.currentTree, '3')
  })

  test('immediate save runs only while still on the same row with something to save', () => {
    const status = statusEl()
    const session = buildSession({ isDirty: false })
    session.form.dataset.creativeId = ''
    scheduleSave(session, { immediate: true })
    expect(session.saveQueue.schedule).not.toHaveBeenCalled()
    const [run, onError] = session.saveQueue.runImmediately.mock.calls[0]

    expect(run()).toBe(false) // clean, untyped body: nothing to save
    session.isDirty = true
    run()
    expect(session.saveForm).toHaveBeenCalledTimes(1)

    session.isDirty = false
    session.typeEditor.value = 'task'
    run()
    expect(session.saveForm).toHaveBeenCalledTimes(2)

    onError()
    expect(status.dataset.state).toBe('error')

    session.currentTree = document.createElement('div')
    expect(run()).toBe(false)
    status.dataset.state = 'pending'
    onError()
    expect(status.dataset.state).toBe('pending')
  })
})

describe('captureBufferSnapshot', () => {
  test('captures the html buffer with progress and origin', () => {
    const session = buildSession({ originalProgress: 0 })
    session.progressInput.checked = true
    session.originIdInput.value = '5'
    const snapshot = captureBufferSnapshot(session)
    expect(snapshot).toMatchObject({
      content: '<p>hello</p>', contentType: 'html', markdownSource: '',
      progress: 1, persistProgress: true, originId: '5',
    })
  })

  test('syncs the textarea first in markdown mode and honours an explicit content type', () => {
    const session = buildSession({ markdownMode: true })
    session.markdownTextarea.value = '# md'
    session.markdownEditorInput.value = 'source'
    const snapshot = captureBufferSnapshot(session, 'markdown')
    expect(session.markdownSourceInput.value).toBe('# md')
    expect(snapshot).toMatchObject({ content: '<p># md</p>', contentType: 'markdown', markdownSource: '# md', markdownEditor: 'source' })
  })

  test('tolerates missing optional inputs', () => {
    const session = buildSession({
      contentTypeInput: null, markdownSourceInput: null, markdownEditorInput: null, originIdInput: null, progressInput: null,
    })
    const snapshot = captureBufferSnapshot(session)
    expect(snapshot).toMatchObject({ contentType: 'html', markdownEditor: '', originId: '', progress: 0, persistProgress: false })
  })
})

describe('queueSaveIfDirty', () => {
  test('does nothing for a clean buffer or a new row', async () => {
    const clean = buildSession({ isDirty: false, pendingSave: false })
    await queueSaveIfDirty(clean)
    const fresh = buildSession()
    fresh.form.dataset.creativeId = ''
    await queueSaveIfDirty(fresh)
    expect(enqueueCreativeSnapshotMock).not.toHaveBeenCalled()
  })

  test('drops the save of a destroyed creative and clears its dirty state', async () => {
    const session = buildSession({ pendingSave: true })
    session.destroyedCreativeIds.add('42')
    await queueSaveIfDirty(session)
    expect(session.isDirty).toBe(false)
    expect(session.pendingSave).toBeNull()
    expect(enqueueCreativeSnapshotMock).not.toHaveBeenCalled()
  })

  test('an empty buffer clears pendingSave without queueing', async () => {
    const session = buildSession({ pendingSave: true })
    session.descriptionInput.value = '<p></p>'
    await queueSaveIfDirty(session)
    expect(session.pendingSave).toBe(false)
    expect(enqueueCreativeSnapshotMock).not.toHaveBeenCalled()
  })

  test('queues an html PATCH with position, origin and resets dirty state', async () => {
    const status = statusEl()
    const session = buildSession()
    session.originIdInput.value = '8'
    session.progressInput.checked = true
    const tree = session.currentTree
    await queueSaveIfDirty(session)

    expect(queuedCreativePositionMock).toHaveBeenCalledWith(tree)
    expect(updateQueuedCreativeRowMock).toHaveBeenCalledWith(tree, expect.objectContaining({ content: '<p>hello</p>' }))
    const [queue, request, complete, enqueuedTree] = lastEnqueue()
    expect(queue).toBe(apiQueue)
    expect(enqueuedTree).toBe(tree)
    expect(request).toMatchObject({ path: '/creatives/42', method: 'PATCH', dedupeKey: 'creative_42', deletedAttachmentIds: null })
    expect(request.body).toEqual({
      'creative[description]': '<p>hello</p>',
      'creative[content_type_input]': 'html',
      'creative[progress]': 1,
      before_id: '',
      after_id: '7',
      'creative[origin_id]': '8',
    })
    expect(typeof complete).toBe('function')
    expect(queuedCreativeCompletionMock.mock.calls.at(-1)[3]).toMatchObject({ persistProgress: true, progress: 1 })
    expect(status.textContent).toBe('Pending')
    expect(session.originalContent).toBe('<p>hello</p>')
    expect(session.originalProgress).toBe(1)
    expect(session.isDirty).toBe(false)
    expect(session.pendingSave).toBe(false)
    expect(session.saveQueue.cancelTimer).toHaveBeenCalled()
  })

  test('includes markdown fields, history anchor and change group token when present', async () => {
    const session = buildSession({ originalProgress: 0 })
    session.contentTypeInput.value = 'markdown'
    session.markdownSourceInput.value = '**x**'
    session.markdownEditorInput.value = 'rich'
    session.historyAnchorInput.value = '11'
    session.changeGroupTokenInput.value = 'tok'
    await queueSaveIfDirty(session)
    const body = lastEnqueue()[1].body
    expect(body).toMatchObject({
      'creative[content_type_input]': 'markdown',
      'creative[markdown_source]': '**x**',
      'creative[markdown_editor]': 'rich',
      history_anchor_id: '11',
      change_group_token: 'tok',
    })
    expect(body).not.toHaveProperty('creative[progress]')
    expect(session.originalProgress).toBe(0)
  })

  test('omits the markdown editor key when none is recorded, and tolerates missing anchor inputs', async () => {
    const session = buildSession({ historyAnchorInput: null, changeGroupTokenInput: null })
    session.contentTypeInput.value = 'markdown'
    session.markdownSourceInput.value = 'plain'
    await queueSaveIfDirty(session)
    const body = lastEnqueue()[1].body
    expect(body['creative[markdown_source]']).toBe('plain')
    expect(body).not.toHaveProperty('creative[markdown_editor]')
    expect(body).not.toHaveProperty('history_anchor_id')
    expect(body).not.toHaveProperty('change_group_token')
  })

  test('markdown mode remembers the markdown source as the original content', async () => {
    const session = buildSession({ markdownMode: true })
    session.contentTypeInput.value = 'markdown'
    session.markdownTextarea.value = 'src'
    await queueSaveIfDirty(session)
    expect(session.originalContent).toBe('src')
  })

  test('carries deleted attachment ids, null when the editor has none or cannot say', async () => {
    const session = buildSession({ lexicalEditor: { getDeletedAttachments: () => ['sig-1'] } })
    await queueSaveIfDirty(session)
    expect(lastEnqueue()[1].deletedAttachmentIds).toEqual(['sig-1'])

    await queueSaveIfDirty(buildSession({ lexicalEditor: { getDeletedAttachments: () => null } }))
    expect(lastEnqueue()[1].deletedAttachmentIds).toBeNull()

    await queueSaveIfDirty(buildSession({ lexicalEditor: null }))
    expect(lastEnqueue()[1].deletedAttachmentIds).toBeNull()
  })

  test('waits for uploads and re-captures the buffer when still on the same creative', async () => {
    const session = buildSession({ uploadsPending: true })
    const pending = queueSaveIfDirty(session)
    await Promise.resolve()
    expect(enqueueCreativeSnapshotMock).not.toHaveBeenCalled()
    session.descriptionInput.value = '<p>with signed id</p>'
    session.resolveUploadCompletion()
    await pending
    expect(lastEnqueue()[1].body['creative[description]']).toBe('<p>with signed id</p>')
  })

  test('keeps the pre-wait snapshot when the editor moved to another creative', async () => {
    const session = buildSession({ uploadsPending: true })
    const pending = queueSaveIfDirty(session)
    await Promise.resolve()
    session.form.dataset.creativeId = '99'
    session.descriptionInput.value = '<p>other row</p>'
    session.resolveUploadCompletion()
    await pending
    const request = lastEnqueue()[1]
    expect(request.path).toBe('/creatives/42')
    expect(request.body['creative[description]']).toBe('<p>hello</p>')
  })

  test('completion refreshes children for a cascade and labels the current row', async () => {
    const status = statusEl()
    const session = buildSession({ completionCascadePending: true })
    const tree = session.currentTree
    await queueSaveIfDirty(session)
    expect(session.completionCascadePending).toBe(false)
    const onComplete = queuedCreativeCompletionMock.mock.calls.at(-1)[1]
    expect(queuedCreativeCompletionMock.mock.calls.at(-1)[2]).toBe(refreshRowMock)

    onComplete()
    expect(refreshChildrenMock).toHaveBeenCalledWith(tree)
    expect(status.textContent).toBe('Saved')

    session.isDirty = true
    onComplete()
    expect(status.textContent).toBe('Pending')

    session.isDirty = false
    session.pendingSave = true
    onComplete()
    expect(status.textContent).toBe('Pending')
  })

  test('completion for a row the editor has left does not touch the status label', async () => {
    const status = statusEl()
    const session = buildSession()
    await queueSaveIfDirty(session)
    const onComplete = queuedCreativeCompletionMock.mock.calls.at(-1)[1]
    session.form.dataset.creativeId = '99'
    status.textContent = 'untouched'
    onComplete()
    expect(status.textContent).toBe('untouched')
    expect(refreshChildrenMock).not.toHaveBeenCalled()
  })

  test('a save queued after the editor left the row does not label it pending', async () => {
    const status = statusEl()
    const session = buildSession({ uploadsPending: true })
    const pending = queueSaveIfDirty(session)
    await Promise.resolve()
    session.form.dataset.creativeId = '99'
    status.textContent = 'untouched'
    session.resolveUploadCompletion()
    await pending
    expect(status.textContent).toBe('untouched')
  })

  describe('onSuccess', () => {
    test('stops when the completion rejects the response, and for non-markdown saves', async () => {
      const session = buildSession()
      await queueSaveIfDirty(session)
      const { onSuccess } = lastEnqueue()[1]
      completionResult = false
      onSuccess({ markdown_source: 'x' })
      completionResult = true
      onSuccess({ markdown_source: 'x' })
      expect(cacheSavedMarkdownSourceMock).not.toHaveBeenCalled()
    })

    test('applies a server-rewritten source to the open markdown textarea', async () => {
      const session = buildSession({ markdownMode: true })
      session.contentTypeInput.value = 'markdown'
      session.markdownTextarea.value = '![](data:image/png;base64,AA)'
      await queueSaveIfDirty(session)
      const { onSuccess } = lastEnqueue()[1]
      onSuccess({ markdown_source: '![](/blob/1)' })
      expect(session.markdownTextarea.value).toBe('![](/blob/1)')
      expect(session.markdownSourceInput.value).toBe('![](/blob/1)')
      // The textarea surface dirty-checks against the Markdown source.
      expect(session.originalContent).toBe('![](/blob/1)')
      expect(cachedSourceAppliers.at(-1)).toHaveBeenCalledWith('![](/blob/1)', '![](data:image/png;base64,AA)')
    })

    test('only caches the rewritten source when the editor is on another row', async () => {
      const session = buildSession({ markdownMode: true })
      session.contentTypeInput.value = 'markdown'
      session.markdownTextarea.value = 'old'
      await queueSaveIfDirty(session)
      const originalContent = session.originalContent
      session.form.dataset.creativeId = '99'
      lastEnqueue()[1].onSuccess({ markdown_source: 'new' })
      expect(session.markdownTextarea.value).toBe('old')
      expect(session.originalContent).toBe(originalContent)
      expect(cachedSourceAppliers.at(-1)).toHaveBeenCalledWith('new', 'old')
    })

    test('a rich-surface markdown save never touches the textarea', async () => {
      const session = buildSession()
      session.contentTypeInput.value = 'markdown'
      session.markdownSourceInput.value = 'rich md'
      await queueSaveIfDirty(session)
      lastEnqueue()[1].onSuccess({ markdown_source: 'rich md 2' })
      expect(session.markdownTextarea.value).toBe('')
      expect(cachedSourceAppliers.at(-1)).toHaveBeenCalledWith('rich md 2', 'rich md')
    })
  })
})

describe('persistQueuedSave', () => {
  test('resolves with the queued save result', async () => {
    const session = buildSession({ isDirty: false })
    await expect(persistQueuedSave(session)).resolves.toBeUndefined()
  })

  test('marks the row and the status as failed when queueing throws', async () => {
    const status = statusEl()
    const session = buildSession()
    const tree = session.currentTree
    queuedCreativePositionMock.mockImplementationOnce(() => { throw new Error('boom') })
    await expect(persistQueuedSave(session)).resolves.toEqual({ ok: false })
    expect(tree.dataset.saveState).toBe('error')
    expect(status.dataset.state).toBe('error')
  })
})
