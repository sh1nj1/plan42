/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'

const creativesApi = { archive: jest.fn(), unarchive: jest.fn() }
const alertDialog = jest.fn()
const releaseTreeReload = jest.fn()
const holdCreativeTreeReload = jest.fn(() => releaseTreeReload)
const reloadCreativeTree = jest.fn()

jest.unstable_mockModule('../../../lib/api/creatives', () => ({ default: creativesApi }))
jest.unstable_mockModule('../../../lib/utils/dialog', () => ({ alertDialog, confirmDialog: jest.fn() }))
jest.unstable_mockModule('../tree_refresh', () => ({
  holdCreativeTreeReload, reloadCreativeTree,
  attachTemplate: jest.fn(), hideRow: jest.fn(), showRow: jest.fn(), refreshRow: jest.fn(), refreshChildren: jest.fn(),
}))

const { bindArchiveButton } = await import('../archive_action')
const { SAVE_FAILED } = await import('../close_flow')

const flushPromises = () => new Promise((resolve) => setTimeout(resolve, 0))

function buildRow(id, container = document.getElementById('creatives')) {
  const row = document.createElement('creative-tree-row')
  row.setAttribute('creative-id', String(id))
  const tree = document.createElement('div')
  tree.className = 'creative-tree'
  tree.id = `creative-${id}`
  tree.dataset.id = String(id)
  row.appendChild(tree)
  container.appendChild(row)
  return { row, tree }
}

function makeSession(overrides = {}) {
  const archiveBtn = document.createElement('button')
  archiveBtn.dataset.confirm = 'Archive?'
  archiveBtn.dataset.restoreConfirm = 'Restore?'
  archiveBtn.dataset.failureMessage = 'Archive failed'
  archiveBtn.dataset.restoreFailureMessage = 'Restore failed'
  const form = document.createElement('form')
  form.dataset.creativeId = '1'
  const session = {
    archiveBtn,
    form,
    currentTree: null,
    confirmForCurrent: jest.fn(() => Promise.resolve(true)),
    hideCurrent: jest.fn(() => Promise.resolve()),
    ...overrides,
  }
  bindArchiveButton(session)
  return session
}

async function click(session) {
  session.archiveBtn.click()
  await flushPromises()
  await flushPromises()
}

beforeEach(() => {
  document.body.innerHTML = '<div id="creatives"></div>'
  jest.clearAllMocks()
})

test('binding without an archive button is a no-op', () => {
  expect(() => bindArchiveButton({ archiveBtn: null })).not.toThrow()
})

test('does nothing without an open creative', async () => {
  const session = makeSession()
  session.form.dataset.creativeId = ''
  await click(session)
  expect(session.confirmForCurrent).not.toHaveBeenCalled()
})

test('does nothing when the user cancels the confirmation', async () => {
  buildRow(1)
  const session = makeSession({ confirmForCurrent: jest.fn(() => Promise.resolve(false)) })
  await click(session)
  expect(session.confirmForCurrent).toHaveBeenCalledWith('Archive?')
  expect(holdCreativeTreeReload).not.toHaveBeenCalled()
  expect(session.hideCurrent).not.toHaveBeenCalled()
})

test('abandons the archive and releases the reload hold when the flush fails', async () => {
  buildRow(1)
  const session = makeSession({ hideCurrent: jest.fn(() => Promise.resolve(SAVE_FAILED)) })
  await click(session)
  expect(session.hideCurrent).toHaveBeenCalledWith(undefined, { switching: true, waitForServer: true })
  expect(releaseTreeReload).toHaveBeenCalledTimes(1)
  expect(creativesApi.archive).not.toHaveBeenCalled()
})

test('treats a rejected flush as a failed save', async () => {
  buildRow(1)
  const error = new Error('boom')
  const consoleError = jest.spyOn(console, 'error').mockImplementation(() => {})
  const session = makeSession({ hideCurrent: jest.fn(() => Promise.reject(error)) })
  await click(session)
  expect(consoleError).toHaveBeenCalledWith('CreativeRowEditor: Failed to flush the editor before archiving', error)
  expect(releaseTreeReload).toHaveBeenCalledTimes(1)
  expect(creativesApi.archive).not.toHaveBeenCalled()
  consoleError.mockRestore()
})

test('archives and removes the row and its children container', async () => {
  const { row } = buildRow(1)
  const children = document.createElement('div')
  children.id = 'creative-children-1'
  document.getElementById('creatives').appendChild(children)
  creativesApi.archive.mockResolvedValue({ ok: true })
  const session = makeSession()
  await click(session)
  expect(creativesApi.archive).toHaveBeenCalledWith('1')
  expect(row.isConnected).toBe(false)
  expect(children.isConnected).toBe(false)
  expect(reloadCreativeTree).not.toHaveBeenCalled()
  expect(releaseTreeReload).toHaveBeenCalledTimes(1)
})

test('removes the row when the editor is open on an unrelated row', async () => {
  const { row } = buildRow(1)
  const { tree: other } = buildRow(2)
  creativesApi.archive.mockResolvedValue({ ok: true })
  const session = makeSession({ currentTree: other })
  await click(session)
  expect(row.isConnected).toBe(false)
  expect(other.isConnected).toBe(true)
})

test('leaves the row to the tree controller when the editor reopened inside it', async () => {
  const { row, tree } = buildRow(1)
  creativesApi.archive.mockResolvedValue({ ok: true })
  const session = makeSession({ currentTree: tree })
  await click(session)
  expect(row.isConnected).toBe(true)
  expect(reloadCreativeTree).toHaveBeenCalledTimes(1)
})

test('leaves the row in place when the editor reopened inside its children container', async () => {
  const { row } = buildRow(1)
  const children = document.createElement('div')
  children.id = 'creative-children-1'
  document.getElementById('creatives').appendChild(children)
  const { tree: child } = buildRow(2, children)
  creativesApi.archive.mockResolvedValue({ ok: true })
  const session = makeSession({ currentTree: child })
  await click(session)
  expect(row.isConnected).toBe(true)
  expect(children.isConnected).toBe(true)
  expect(reloadCreativeTree).toHaveBeenCalledTimes(1)
})

test('restores an archived row and reloads the tree', async () => {
  const { row } = buildRow(1)
  row.setAttribute('archived', '')
  creativesApi.unarchive.mockResolvedValue({ ok: true })
  const session = makeSession()
  await click(session)
  expect(session.confirmForCurrent).toHaveBeenCalledWith('Restore?')
  expect(creativesApi.unarchive).toHaveBeenCalledWith('1')
  expect(creativesApi.archive).not.toHaveBeenCalled()
  expect(row.isConnected).toBe(true)
  expect(reloadCreativeTree).toHaveBeenCalledTimes(1)
})

test('reports a non-OK archive response with the localized message', async () => {
  const { row } = buildRow(1)
  creativesApi.archive.mockResolvedValue({ ok: false })
  const session = makeSession()
  await click(session)
  expect(alertDialog).toHaveBeenCalledWith('Archive failed')
  expect(row.isConnected).toBe(true)
  expect(releaseTreeReload).toHaveBeenCalledTimes(1)
})

test('reports a missing restore response with the restore message', async () => {
  const { row } = buildRow(1)
  row.setAttribute('archived', '')
  creativesApi.unarchive.mockResolvedValue(null)
  const session = makeSession()
  await click(session)
  expect(alertDialog).toHaveBeenCalledWith('Restore failed')
  expect(reloadCreativeTree).not.toHaveBeenCalled()
})

test('logs and reports a rejected request', async () => {
  buildRow(1)
  const error = new Error('network')
  creativesApi.archive.mockRejectedValue(error)
  const consoleError = jest.spyOn(console, 'error').mockImplementation(() => {})
  const session = makeSession()
  await click(session)
  expect(consoleError).toHaveBeenCalledWith('CreativeRowEditor: archive request failed', error)
  expect(alertDialog).toHaveBeenCalledWith('Archive failed')
  expect(releaseTreeReload).toHaveBeenCalledTimes(1)
  consoleError.mockRestore()
})

test('stays silent on failure when no localized message is rendered', async () => {
  buildRow(1)
  creativesApi.archive.mockResolvedValue({ ok: false })
  const session = makeSession()
  delete session.archiveBtn.dataset.failureMessage
  await click(session)
  expect(alertDialog).not.toHaveBeenCalled()
})

test('compares the bare tree when the open tree has no row component', async () => {
  const { row } = buildRow(1)
  const detached = document.createElement('div')
  creativesApi.archive.mockResolvedValue({ ok: true })
  const session = makeSession({ currentTree: detached })
  await click(session)
  expect(row.isConnected).toBe(false)
  expect(reloadCreativeTree).not.toHaveBeenCalled()
})
