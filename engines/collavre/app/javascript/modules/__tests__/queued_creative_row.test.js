/** @jest-environment jsdom */
import { jest } from '@jest/globals'
const applyRowProperties = jest.fn()
jest.unstable_mockModule('../../creatives/tree_renderer', () => ({ applyRowProperties }))
const refreshProgressAbove = jest.fn()
const branchShownElsewhere = jest.fn(() => false)
const shownElsewhere = jest.fn(() => false)
jest.unstable_mockModule('../../creatives/row_progress', () => ({ branchShownElsewhere, refreshProgressAbove, shownElsewhere }))
const { applyPendingCreativeSyncData } = await import('../pending_creative_sync')
const { queuedCreativeCompletion, updateQueuedCreativeRow, queuedCreativeStatus, revealCreativeRow, releaseCreatedRow } = await import('../queued_creative_row')
const { waitForQueuedRequests, mergeQueueCallbacks } = await import('../../lib/api/queue_completion')

beforeEach(() => {
  document.body.innerHTML = ''
  jest.clearAllMocks()
})

test('applies deferred sync data, removes consumed data, and tolerates invalid payloads', async () => {
  document.body.innerHTML = '<creative-tree-row data-pending-sync-data=\'{"id":42}\'></creative-tree-row><creative-tree-row data-pending-sync-data="invalid"></creative-tree-row>'
  const warn = jest.spyOn(console, 'warn').mockImplementation(() => {})
  await applyPendingCreativeSyncData(document.body)
  expect(applyRowProperties).toHaveBeenCalledWith(document.body.firstElementChild, { id: 42 })
  expect(document.querySelectorAll('[data-pending-sync-data]')).toHaveLength(0)
  expect(warn).toHaveBeenCalledTimes(1)
  warn.mockRestore()
})

test('handles a detached row, HTML caches, and an absent status', () => {
  const tree = document.createElement('div')
  expect(queuedCreativeStatus()).toBe('')
  updateQueuedCreativeRow(tree, { content: 'no row' })
  expect(queuedCreativeCompletion(tree, jest.fn())()).toBe(true)
  document.body.innerHTML = '<creative-tree-row><div class="creative-tree"></div></creative-tree-row>'
  const attached = document.querySelector('.creative-tree')
  updateQueuedCreativeRow(attached, { content: '<p>html</p>', contentType: 'html' })
  expect(document.querySelector('creative-tree-row').dataset.markdownSource).toBe('')
  expect(document.querySelector('creative-tree-row').dataset.markdownEditor).toBe('')
})

test('completion refreshes a row that missed a broadcast once and releases without requesting a refetch', () => {
  document.body.innerHTML = '<creative-tree-row data-missed-sync="true" data-pending-sync-data="{}"><div class="creative-tree"></div></creative-tree-row>'
  const tree = document.querySelector('.creative-tree')
  const row = document.querySelector('creative-tree-row')
  const refetch = jest.fn()
  const release = jest.fn()
  document.addEventListener('creative-sync:refetch', refetch)
  document.addEventListener('creative-sync:release', release)
  const refreshMissed = jest.fn()

  expect(queuedCreativeCompletion(tree, jest.fn(), refreshMissed)()).toBe(true)
  expect(queuedCreativeCompletion(tree, jest.fn(), refreshMissed)()).toBe(true)
  document.removeEventListener('creative-sync:refetch', refetch)
  document.removeEventListener('creative-sync:release', release)

  expect(refreshMissed).toHaveBeenCalledTimes(1)
  expect(refreshMissed).toHaveBeenCalledWith(tree)
  expect(row.dataset.missedSync).toBeUndefined()
  expect(row.dataset.pendingSyncData).toBeUndefined()
  expect(release).toHaveBeenCalledTimes(2)
  expect(refetch).not.toHaveBeenCalled()
})

test('reveals a hidden row painted from a non-empty buffer snapshot only', () => {
  document.body.innerHTML = '<creative-tree-row><div class="creative-tree"><div class="creative-row" style="display: none"></div></div></creative-tree-row>'
  const tree = document.querySelector('.creative-tree')
  const row = tree.querySelector('.creative-row')
  revealCreativeRow(tree, { content: '', emptyContent: '', emptyContentType: 'html' })
  expect(row.style.display).toBe('none')
  revealCreativeRow(tree, { content: '<p>typed</p>', emptyContent: '<p>typed</p>', emptyContentType: 'html', contentType: 'html' })
  expect(row.style.display).toBe('')
  expect(document.querySelector('creative-tree-row').dataset.descriptionHtml).toBe('<p>typed</p>')
  expect(() => revealCreativeRow(document.createElement('div'), { content: 'x' })).not.toThrow()
})

test('a dependent operation ignores failures and completions for other creatives', async () => {
  const manager = { queue: [{ dedupeKey: 'creative_42' }] }
  const settled = jest.fn()
  const promise = waitForQueuedRequests(manager, 'creative_42').then(settled)
  window.dispatchEvent(new CustomEvent('api-queue-request-failed', { detail: { item: { dedupeKey: 'creative_43' } } }))
  window.dispatchEvent(new CustomEvent('api-queue-request-completed'))
  await Promise.resolve()
  expect(settled).not.toHaveBeenCalled()
  manager.queue = []
  window.dispatchEvent(new CustomEvent('api-queue-request-completed'))
  await promise
  expect(settled).toHaveBeenCalledTimes(1)
})


test('a failed callback cannot prevent later callbacks from acknowledging the save', () => {
  const error = jest.spyOn(console, 'error').mockImplementation(() => {})
  const next = jest.fn()
  mergeQueueCallbacks([() => { throw new Error('callback failure') }], next)({ id: 42 })
  expect(next).toHaveBeenCalledWith({ id: 42 })
  expect(error).toHaveBeenCalledTimes(1)
  error.mockRestore()
})

// Progress rolls up through rows this one cannot paint, and the saving user
// gets no broadcast for them, so that save still ends in a list refetch.
test('only the latest completion of a save that wrote progress requests a refetch', () => {
  document.body.innerHTML = '<creative-tree-row><div class="creative-tree"></div></creative-tree-row>'
  const tree = document.querySelector('.creative-tree')
  const refetch = jest.fn()
  const release = jest.fn()
  document.addEventListener('creative-sync:refetch', refetch)
  document.addEventListener('creative-sync:release', release)
  const superseded = queuedCreativeCompletion(tree, jest.fn(), jest.fn(), { persistProgress: true })
  const latest = queuedCreativeCompletion(tree, jest.fn(), jest.fn(), { persistProgress: true })

  expect(superseded()).toBe(false)
  expect(refetch).not.toHaveBeenCalled()
  expect(latest()).toBe(true)
  document.removeEventListener('creative-sync:refetch', refetch)
  document.removeEventListener('creative-sync:release', release)

  expect(refetch).toHaveBeenCalledTimes(1)
  expect(release).not.toHaveBeenCalled()
})

// Editing an approved PDD slide sends it back to review on the server; the
// saving tab gets no broadcast for that, so the save ends in a refetch.
test.each([
  [1, { progress: 0 }, 'refetch'],
  [0, { progress: 0.5 }, 'release'],
  [1, { progress: 1 }, 'release'],
  [1, {}, 'release'],
  [undefined, { progress: 0 }, 'release']
])('a text save sent with progress %s answered %o dispatches %s', (sent, data, event) => {
  document.body.innerHTML = '<creative-tree-row creative-id="37"><div class="creative-tree"></div></creative-tree-row>'
  const tree = document.querySelector('.creative-tree')
  const refetch = jest.fn()
  const release = jest.fn()
  document.addEventListener('creative-sync:refetch', refetch)
  document.addEventListener('creative-sync:release', release)

  expect(queuedCreativeCompletion(tree, jest.fn(), jest.fn(), { progress: sent })(data)).toBe(true)
  document.removeEventListener('creative-sync:refetch', refetch)
  document.removeEventListener('creative-sync:release', release)

  expect(refetch).toHaveBeenCalledTimes(event === 'refetch' ? 1 : 0)
  expect(release).toHaveBeenCalledTimes(event === 'release' ? 1 : 0)
  // The list refetch leaves the page's own creative (a deck header) as it was.
  if (event === 'refetch') expect(refreshProgressAbove).toHaveBeenCalledWith('37')
  expect(refreshProgressAbove).toHaveBeenCalledTimes(event === 'refetch' ? 1 : 0)
})

test.each([
  [false, 'release'],
  [true, 'refetch']
])('a settled create with repeated branch %s dispatches %s', (repeated, event) => {
  branchShownElsewhere.mockReturnValueOnce(repeated)
  const tree = document.createElement('div')
  tree.dataset.parentId = '7'
  const release = jest.fn()
  const refetch = jest.fn()
  document.addEventListener('creative-sync:release', release)
  document.addEventListener('creative-sync:refetch', refetch)

  releaseCreatedRow(tree)
  document.removeEventListener('creative-sync:release', release)
  document.removeEventListener('creative-sync:refetch', refetch)

  expect(branchShownElsewhere).toHaveBeenCalledWith('7')
  if (!repeated) expect(refreshProgressAbove).toHaveBeenCalledWith('7')
  expect(refreshProgressAbove).toHaveBeenCalledTimes(repeated ? 0 : 1)
  expect(release).toHaveBeenCalledTimes(event === 'release' ? 1 : 0)
  expect(refetch).toHaveBeenCalledTimes(event === 'refetch' ? 1 : 0)
})

function settle(tree, progressChanged = false) {
  const refetch = jest.fn()
  const release = jest.fn()
  document.addEventListener('creative-sync:refetch', refetch)
  document.addEventListener('creative-sync:release', release)
  const complete = queuedCreativeCompletion(tree, jest.fn(), jest.fn(), { persistProgress: progressChanged })
  const settled = complete()
  document.removeEventListener('creative-sync:refetch', refetch)
  document.removeEventListener('creative-sync:release', release)
  return { settled, refetch, release }
}

// The text-only snapshot supersedes the progress one in the revision gate, but
// the queue still sends the progress write.
test('a text save that supersedes a progress save still ends in one refetch', () => {
  document.body.innerHTML = '<creative-tree-row creative-id="1"><div class="creative-tree"></div></creative-tree-row>'
  const tree = document.querySelector('.creative-tree')
  const superseded = queuedCreativeCompletion(tree, jest.fn(), jest.fn(), { persistProgress: true })

  const first = settle(tree)
  expect(superseded()).toBe(false)
  expect(first.refetch).toHaveBeenCalledTimes(1)
  expect(first.release).not.toHaveBeenCalled()

  const next = settle(tree)
  expect(next.refetch).not.toHaveBeenCalled()
  expect(next.release).toHaveBeenCalledTimes(1)
})

test('a text save of a creative drawn in another row too refetches the list', () => {
  document.body.innerHTML = '<creative-tree-row creative-id="1"><div class="creative-tree"></div></creative-tree-row>'
  shownElsewhere.mockReturnValueOnce(true)
  const { settled, refetch, release } = settle(document.querySelector('.creative-tree'))

  expect(settled).toBe(true)
  expect(shownElsewhere).toHaveBeenCalledWith(document.querySelector('creative-tree-row'))
  expect(refetch).toHaveBeenCalledTimes(1)
  expect(release).not.toHaveBeenCalled()
})

test('a text save of a creative drawn once only releases', () => {
  document.body.innerHTML = '<creative-tree-row creative-id="1"><div class="creative-tree"></div></creative-tree-row>'
  const { refetch, release } = settle(document.querySelector('.creative-tree'))

  expect(refetch).not.toHaveBeenCalled()
  expect(release).toHaveBeenCalledTimes(1)
})

test('only the latest save updates the display HTML and leaves editable HTML intact', () => {
  document.body.innerHTML = '<creative-tree-row creative-id="1"><div class="creative-tree"></div></creative-tree-row>'
  const row = document.querySelector('creative-tree-row')
  const tree = row.querySelector('.creative-tree')
  const raw = '<a href="https://youtu.be/dQw4w9WgXcQ">Video</a>'
  updateQueuedCreativeRow(tree, { content: raw, contentType: 'html' })
  const older = queuedCreativeCompletion(tree, jest.fn())
  const newer = queuedCreativeCompletion(tree, jest.fn())

  expect(newer({ description_embedded_html: '<iframe></iframe>' })).toBe(true)
  expect(older({ description_embedded_html: '<p>Old</p>' })).toBe(false)
  expect(row.descriptionHtml).toBe('<iframe></iframe>')
  expect(row.dataset.descriptionHtml).toBe('<iframe></iframe>')
  expect(row.dataset.descriptionRawHtml).toBe(raw)
})
