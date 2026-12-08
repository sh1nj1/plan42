/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'

const apiQueue = { name: 'queue' }
const getMock = jest.fn()
const needsReconciliationMock = jest.fn(() => false)
const fetchReconciledMock = jest.fn()
const rememberPositionMock = jest.fn()
const recoverFailedMock = jest.fn((_queue, data) => data)
const needsRetryMock = jest.fn(() => false)
const queuedStatusMock = jest.fn(() => '')
const initializeEditorFormMock = jest.fn()
const takeFailedDraftMock = jest.fn(() => null)
const isMarkdownSourceDraftMock = jest.fn(() => false)
const fillFailedDraftFormMock = jest.fn()
const updateRowFromDataMock = jest.fn()
const inlinePayloadMock = jest.fn()

jest.unstable_mockModule('../../../lib/api/queue_manager', () => ({ default: apiQueue }))
jest.unstable_mockModule('../../../lib/api/creatives', () => ({ default: { get: getMock } }))
jest.unstable_mockModule('../../../lib/api/queue_reconciliation', () => ({
  needsCreativeReconciliation: needsReconciliationMock,
  fetchReconciledCreative: fetchReconciledMock,
}))
jest.unstable_mockModule('../../recovered_creative_position', () => ({ rememberAcknowledgedPosition: rememberPositionMock }))
jest.unstable_mockModule('../../failed_creative_save', () => ({
  recoverFailedCreative: recoverFailedMock,
  needsCreativeSaveRetry: needsRetryMock,
}))
jest.unstable_mockModule('../../queued_creative_row', () => ({ queuedCreativeStatus: queuedStatusMock }))
jest.unstable_mockModule('../../creative_inline_dataset', () => ({ initializeEditorForm: initializeEditorFormMock }))
jest.unstable_mockModule('../../background_creative_create', () => ({
  takeFailedDraft: takeFailedDraftMock,
  isMarkdownSourceDraft: isMarkdownSourceDraftMock,
  fillFailedDraftForm: fillFailedDraftFormMock,
}))
jest.unstable_mockModule('../../creative_inline_payload', () => ({
  updateRowFromData: updateRowFromDataMock,
  inlinePayloadFromTree: inlinePayloadMock,
}))

const { applyCreativeData, loadCreative, resetOriginTracking } = await import('../creative_data')

const el = (tag, props = {}) => Object.assign(document.createElement(tag), props)

function buildSession({ minimal = false } = {}) {
  const optional = (tag) => (minimal ? null : el(tag))
  return {
    form: el('form'),
    methodInput: el('input'),
    descriptionInput: el('input'),
    parentInput: el('input'),
    beforeInput: el('input', { value: 'b' }),
    afterInput: el('input', { value: 'a' }),
    childInput: minimal ? null : el('input', { value: 'c' }),
    originIdInput: optional('input'),
    linkBtn: optional('button'),
    unlinkBtn: optional('button'),
    unconvertBtn: optional('button'),
    progressInput: el('input', { type: 'checkbox' }),
    progressValue: el('span'),
    progressHiddenInput: el('input'),
    progressCompleteLabel: 'Done',
    progressIncompleteLabel: 'Todo',
    contentTypeInput: el('input'),
    markdownEditorInput: el('input'),
    markdownSourceInput: el('input'),
    markdownTextarea: el('textarea'),
    markdownWrapper: el('div'),
    markdownPreview: el('div'),
    editorContainer: el('div'),
    toggleMarkdownBtn: null,
    metadataPopup: null,
    metadataEditor: null,
    markdownMode: false,
    currentTree: null,
    currentRowElement: null,
    editorRevision: 0,
    typeEditor: { load: jest.fn() },
    lexicalEditor: { load: jest.fn(), focus: jest.fn() },
    updateActionButtonStates: jest.fn(),
  }
}

// A <creative-tree-row> holding its .creative-tree, as the browser renders it.
function buildTree({ id = '7', parentId, rowData = {} } = {}) {
  const row = document.createElement('creative-tree-row')
  Object.assign(row.dataset, rowData)
  const tree = el('div', { className: 'creative-tree' })
  if (id) tree.dataset.id = id
  if (parentId !== undefined) tree.dataset.parentId = parentId
  row.appendChild(tree)
  document.body.appendChild(row)
  return { row, tree }
}

let logSpy, warnSpy
beforeEach(() => {
  document.body.innerHTML = '<span id="inline-save-status"></span>'
  jest.clearAllMocks()
  recoverFailedMock.mockImplementation((_queue, data) => data)
  needsRetryMock.mockReturnValue(false)
  needsReconciliationMock.mockReturnValue(false)
  queuedStatusMock.mockReturnValue('')
  takeFailedDraftMock.mockReturnValue(null)
  isMarkdownSourceDraftMock.mockReturnValue(false)
  logSpy = jest.spyOn(console, 'log').mockImplementation(() => {})
  warnSpy = jest.spyOn(console, 'warn').mockImplementation(() => {})
})
afterEach(() => {
  logSpy.mockRestore()
  warnSpy.mockRestore()
})

describe('applyCreativeData', () => {
  test('ignores data without an id', () => {
    const session = buildSession()
    applyCreativeData(session, null, null)
    applyCreativeData(session, {}, null)
    expect(initializeEditorFormMock).not.toHaveBeenCalled()
  })

  test('loads an HTML creative into the rich editor', () => {
    const session = buildSession()
    const { tree } = buildTree({ parentId: '3' })
    const data = { id: 7, description_raw_html: '<p>hi</p>', progress: 1, origin_id: '', parent_id: '2' }
    applyCreativeData(session, data, tree)

    expect(recoverFailedMock).toHaveBeenCalledWith(apiQueue, data, tree)
    expect(initializeEditorFormMock).toHaveBeenCalledWith(session.form, session.methodInput, data)
    expect(session.typeEditor.load).toHaveBeenCalledWith(data)
    expect(session.descriptionInput.value).toBe('<p>hi</p>')
    expect(session.markdownMode).toBe(false)
    expect(session.contentTypeInput.value).toBe('html')
    expect(session.lexicalEditor.load).toHaveBeenCalledWith('<p>hi</p>', expect.stringMatching(/^creative-7-\d+$/))
    expect(session.lexicalEditor.focus).toHaveBeenCalled()
    expect(session.originalContent).toBe('<p>hi</p>')
    expect(session.isDirty).toBe(false)
    expect(session.progressInput.checked).toBe(true)
    expect(session.progressValue.textContent).toBe('Done')
    expect(session.originalProgress).toBe(1)
    expect(session.parentInput.value).toBe('2')
    expect(session.beforeInput.value).toBe('')
    expect(session.afterInput.value).toBe('')
    expect(session.childInput.value).toBe('')
    expect(session.linkBtn.style.display).toBe('')
    expect(session.unlinkBtn.style.display).toBe('none')
    expect(session.unconvertBtn.style.display).toBe('')
    expect(session.updateActionButtonStates).toHaveBeenCalled()
  })

  test('source-authored Markdown opens in the textarea', () => {
    const session = buildSession()
    const { tree } = buildTree()
    applyCreativeData(session, { id: 7, content_type: 'markdown', markdown_source: '# Hi', description: '<h1>Hi</h1>' }, tree)
    expect(session.markdownMode).toBe(true)
    expect(session.markdownTextarea.value).toBe('# Hi')
    expect(session.originalContent).toBe('# Hi')
    expect(session.lexicalEditor.load).toHaveBeenCalledWith('<h1>Hi</h1>', expect.any(String))
    expect(session.lexicalEditor.focus).not.toHaveBeenCalled()
  })

  test('a slide layout never loads into Lexical or the textarea', () => {
    const session = buildSession()
    session.slideNotice = el('div')
    session.slideNotice.tabIndex = -1
    document.body.appendChild(session.slideNotice)
    const slide = '<div class="ppt-slide" data-ppt-format="{}"><div class="ppt-slide-layout"><p>t</p></div></div>'
    applyCreativeData(session, { id: 7, description_raw_html: slide, progress: 0.5 }, null)
    expect(session.slideLocked).toBe(true)
    expect(session.lexicalEditor.load).not.toHaveBeenCalled()
    expect(session.lexicalEditor.focus).not.toHaveBeenCalled()
    expect(session.markdownMode).toBe(false)
    expect(session.descriptionInput.value).toBe(slide)
    expect(session.contentTypeInput.value).toBe('html')
    expect(session.originalContent).toBe(slide)
    expect(session.editorContainer.style.display).toBe('none')
    expect(document.activeElement).toBe(session.slideNotice)
    expect(session.originalProgress).toBe(0.5)
  })

  test('opening a regular creative after a slide releases the lock', () => {
    const session = buildSession()
    session.slideNotice = el('div')
    applyCreativeData(session, { id: 7, description: '<div class="ppt-slide"></div>' }, null)
    applyCreativeData(session, { id: 8, description: '<p>text</p>' }, null)
    expect(session.slideLocked).toBe(false)
    expect(session.slideNotice.style.display).toBe('none')
    expect(session.editorContainer.style.display).toBe('')
    expect(session.lexicalEditor.load).toHaveBeenCalledWith('<p>text</p>', expect.any(String))
  })

  test('Markdown without a source opens an empty textarea', () => {
    const session = buildSession()
    applyCreativeData(session, { id: 7, content_type: 'markdown' }, null)
    expect(session.markdownTextarea.value).toBe('')
    expect(session.originalContent).toBe('')
    expect(session.descriptionInput.value).toBe('')
  })

  test('rich-authored Markdown reopens in Lexical with primed hidden fields', () => {
    const session = buildSession()
    applyCreativeData(session, { id: 7, content_type: 'markdown', markdown_editor: 'rich', markdown_source: '**b**', description: '<b>b</b>' }, null)
    expect(session.markdownMode).toBe(false)
    expect(session.contentTypeInput.value).toBe('markdown')
    expect(session.markdownSourceInput.value).toBe('**b**')
    expect(session.markdownEditorInput.value).toBe('rich')
    expect(session.originalContent).toBe('<b>b</b>')
    expect(session.lexicalEditor.focus).toHaveBeenCalled()
  })

  test('rich-authored Markdown without a source primes an empty source', () => {
    const session = buildSession()
    applyCreativeData(session, { id: 7, content_type: 'markdown', markdown_editor: 'rich' }, null)
    expect(session.markdownSourceInput.value).toBe('')
  })

  test('a creative needing a retry starts dirty and shows its queued status', () => {
    const session = buildSession()
    const { tree } = buildTree()
    needsRetryMock.mockReturnValue(true)
    queuedStatusMock.mockReturnValue('error')
    applyCreativeData(session, { id: 7, description: 'x' }, tree)
    expect(needsRetryMock).toHaveBeenCalledWith(apiQueue, 7, tree)
    expect(session.pendingSave).toBe(true)
    expect(session.isDirty).toBe(true)
    expect(document.getElementById('inline-save-status').dataset.state).toBe('error')
  })

  test.each([
    [undefined, 0],
    ['abc', 0],
    ['0.5', 0.5],
  ])('progress %p normalizes to %p', (progress, expected) => {
    const session = buildSession()
    applyCreativeData(session, { id: 7, progress }, null)
    expect(session.originalProgress).toBe(expected)
    expect(session.progressInput.checked).toBe(false)
  })

  test('falls back to the tree parent id when the data has none', () => {
    const session = buildSession()
    const { tree } = buildTree({ parentId: '3' })
    applyCreativeData(session, { id: 7 }, tree)
    expect(session.parentInput.value).toBe('3')
  })

  test('a root without a tree and a minimal toolbar still loads', () => {
    const session = buildSession({ minimal: true })
    applyCreativeData(session, { id: 7, origin_id: '42' }, null)
    expect(session.parentInput.value).toBe('')
    expect(session.originalOriginId).toBe('42')
  })

  test('a linked creative swaps link for unlink and hides unconvert at root', () => {
    const session = buildSession()
    applyCreativeData(session, { id: 7, origin_id: '42', parent_id: '' }, null)
    expect(session.originIdInput.value).toBe('42')
    expect(session.originalOriginId).toBe('42')
    expect(session.linkBtn.style.display).toBe('none')
    expect(session.unlinkBtn.style.display).toBe('')
    expect(session.unconvertBtn.style.display).toBe('none')
  })

  test('reloads an open metadata popup from the payload', () => {
    const session = buildSession()
    session.metadataPopup = el('div')
    session.metadataPopup.style.display = 'block'
    session.metadataEditor = el('textarea')
    applyCreativeData(session, { id: 7, data: { k: 'v' } }, null)
    expect(session.metadataPopup.dataset.creativeId).toBe('7')
    expect(session.metadataEditor.value).toBe('k: v\n')
  })
})

describe('loadCreative', () => {
  test('does nothing without a tree', () => {
    const session = buildSession()
    loadCreative(session, null)
    expect(inlinePayloadMock).not.toHaveBeenCalled()
  })

  test('uses complete cached row data without calling the API', () => {
    const session = buildSession()
    const { tree, row } = buildTree({ rowData: { descriptionRawHtml: '<p>c</p>', progressValue: '0' } })
    inlinePayloadMock.mockReturnValue({ id: 7, description_raw_html: '<p>c</p>', progress: 0 })
    loadCreative(session, tree)
    expect(session.editorRevision).toBe(1)
    expect(session.descriptionInput.value).toBe('<p>c</p>')
    expect(needsReconciliationMock).toHaveBeenCalledWith(apiQueue, '7', row)
    expect(fetchReconciledMock).not.toHaveBeenCalled()
  })

  test('descriptionHtml also counts as a cached description', () => {
    const session = buildSession()
    const { tree } = buildTree({ rowData: { descriptionHtml: '<p>c</p>', progressValue: '1' } })
    inlinePayloadMock.mockReturnValue({ id: 7, progress: 1 })
    loadCreative(session, tree)
    expect(fetchReconciledMock).not.toHaveBeenCalled()
  })

  test.each([
    ['progress is missing', { descriptionRawHtml: '<p>c</p>' }, false],
    ['description is missing', { progressValue: '0' }, false],
    ['the queue needs reconciling', { descriptionRawHtml: '<p>c</p>', progressValue: '0' }, true],
  ])('fetches from the server when %s', (_label, rowData, reconcile) => {
    const session = buildSession()
    const { tree, row } = buildTree({ rowData })
    needsReconciliationMock.mockReturnValue(reconcile)
    inlinePayloadMock.mockReturnValue({ id: 7 })
    loadCreative(session, tree)
    expect(fetchReconciledMock).toHaveBeenCalledWith(apiQueue, '7', row, expect.objectContaining({
      fetch: expect.any(Function), apply: expect.any(Function),
    }))
  })

  test('fetches when the cached payload has no id', () => {
    const session = buildSession()
    const { tree } = buildTree({ rowData: { descriptionRawHtml: 'x', progressValue: '0' } })
    inlinePayloadMock.mockReturnValue(null)
    loadCreative(session, tree)
    expect(fetchReconciledMock).toHaveBeenCalled()
  })

  test('the fetched creative is applied only while the editor is still on that revision', () => {
    const session = buildSession()
    const { tree, row } = buildTree()
    inlinePayloadMock.mockReturnValue({ id: 7 })
    session.currentTree = tree
    loadCreative(session, tree)
    const { fetch, apply } = fetchReconciledMock.mock.calls[0][3]

    getMock.mockReturnValue('request')
    expect(fetch('7')).toBe('request')
    expect(getMock).toHaveBeenCalledWith('7')

    const fresh = { id: 7, description_raw_html: '<p>server</p>' }
    expect(apply(fresh)).toBe(true)
    expect(rememberPositionMock).toHaveBeenCalledWith(tree, fresh)
    expect(updateRowFromDataMock).toHaveBeenCalledWith(row, fresh)
    expect(session.descriptionInput.value).toBe('<p>server</p>')

    session.editorRevision += 1
    expect(apply({ id: 7, description_raw_html: 'stale' })).toBe(false)
    session.editorRevision -= 1
    session.currentTree = null
    expect(apply({ id: 7, description_raw_html: 'stale' })).toBe(false)
    expect(session.descriptionInput.value).toBe('<p>server</p>')
  })

  describe('a row without an id (failed background create)', () => {
    test('does nothing when there is no failed draft', () => {
      const session = buildSession()
      const { tree } = buildTree({ id: '' })
      loadCreative(session, tree)
      expect(takeFailedDraftMock).toHaveBeenCalledWith(tree)
      expect(session.typeEditor.load).not.toHaveBeenCalled()
    })

    test('a tree without a dataset is treated the same way', () => {
      const session = buildSession()
      loadCreative(session, {})
      expect(takeFailedDraftMock).toHaveBeenCalled()
    })

    test('restores a rich draft as an unsaved new creative', () => {
      const session = buildSession()
      session.originIdInput.value = '9'
      const { tree } = buildTree({ id: '' })
      const draft = { snapshot: { content: '<p>draft</p>', progress: 1 } }
      takeFailedDraftMock.mockReturnValue(draft)
      loadCreative(session, tree)
      expect(session.typeEditor.load).toHaveBeenCalledWith()
      expect(session.originIdInput.value).toBe('')
      expect(session.markdownMode).toBe(false)
      expect(fillFailedDraftFormMock).toHaveBeenCalledWith(session.form, tree, draft, session)
      expect(session.lexicalEditor.load).toHaveBeenCalledWith('<p>draft</p>', expect.stringMatching(/^new-\d+$/))
      expect(session.progressInput.checked).toBe(true)
      expect(session.originalProgress).toBe(0)
      expect(session.isDirty).toBe(true)
      expect(session.pendingSave).toBe(true)
      expect(document.getElementById('inline-save-status').dataset.state).toBe('pending')
      expect(session.updateActionButtonStates).toHaveBeenCalled()
    })

    test('restores a Markdown-source draft into the textarea', () => {
      const session = buildSession()
      const { tree } = buildTree({ id: '' })
      takeFailedDraftMock.mockReturnValue({ snapshot: { content: '', markdownSource: '- item', progress: 0 } })
      isMarkdownSourceDraftMock.mockReturnValue(true)
      loadCreative(session, tree)
      expect(session.markdownMode).toBe(true)
      expect(session.markdownTextarea.value).toBe('- item')
    })
  })
})

describe('resetOriginTracking', () => {
  test('clears the origin and shows link instead of unlink', () => {
    const session = buildSession()
    session.originIdInput.value = '5'
    session.originalOriginId = '5'
    session.linkBtn.style.display = 'none'
    resetOriginTracking(session)
    expect(session.originIdInput.value).toBe('')
    expect(session.originalOriginId).toBe('')
    expect(session.linkBtn.style.display).toBe('')
    expect(session.unlinkBtn.style.display).toBe('none')
  })

  test('works without the optional elements', () => {
    const session = buildSession({ minimal: true })
    session.originalOriginId = '5'
    resetOriginTracking(session)
    expect(session.originalOriginId).toBe('')
  })
})
