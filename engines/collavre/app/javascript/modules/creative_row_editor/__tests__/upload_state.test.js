/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'

const {
  getUploadCompletion, waitForUploads, handleUploadStateChange, uploadControls,
} = await import('../upload_state')

function buildSession({ withElements = true } = {}) {
  const closeBtn = withElements ? document.createElement('button') : null
  const template = withElements ? document.createElement('div') : null
  return {
    closeBtn,
    template,
    uploadsPending: false,
    uploadCompletionPromise: null,
    resolveUploadCompletion: null,
    updateActionButtonStates: jest.fn(),
  }
}

describe('getUploadCompletion', () => {
  test('creates one completion promise and reuses it', () => {
    const session = buildSession()
    const first = getUploadCompletion(session)
    expect(first).toBeInstanceOf(Promise)
    expect(typeof session.resolveUploadCompletion).toBe('function')
    expect(getUploadCompletion(session)).toBe(first)
  })
})

describe('waitForUploads', () => {
  test('resolves at once when nothing is uploading', async () => {
    const session = buildSession()
    await expect(waitForUploads(session)).resolves.toBeUndefined()
    expect(session.uploadCompletionPromise).toBeNull()
  })

  test('waits for the completion promise while uploads are pending', async () => {
    const session = buildSession()
    session.uploadsPending = true
    let settled = false
    const wait = waitForUploads(session).then(() => { settled = true })
    await Promise.resolve()
    expect(settled).toBe(false)
    session.resolveUploadCompletion()
    await wait
    expect(settled).toBe(true)
  })
})

describe('handleUploadStateChange', () => {
  test('pending uploads disable close, flag the template and open a completion', () => {
    const session = buildSession()
    handleUploadStateChange(session, 1)
    expect(session.uploadsPending).toBe(true)
    expect(session.closeBtn.disabled).toBe(true)
    expect(session.template.dataset.uploading).toBe('true')
    expect(session.uploadCompletionPromise).toBeInstanceOf(Promise)
    expect(session.updateActionButtonStates).toHaveBeenCalledTimes(1)
  })

  test('finishing uploads settles the completion and clears the flags', async () => {
    const session = buildSession()
    handleUploadStateChange(session, true)
    const completion = session.uploadCompletionPromise
    handleUploadStateChange(session, false)
    await expect(completion).resolves.toBeUndefined()
    expect(session.uploadsPending).toBe(false)
    expect(session.closeBtn.disabled).toBe(false)
    expect(session.template.dataset.uploading).toBeUndefined()
    expect(session.uploadCompletionPromise).toBeNull()
    expect(session.resolveUploadCompletion).toBeNull()
  })

  test('not pending without an open completion only updates the toolbar', () => {
    const session = buildSession({ withElements: false })
    handleUploadStateChange(session, false)
    expect(session.uploadsPending).toBe(false)
    expect(session.uploadCompletionPromise).toBeNull()
    expect(session.updateActionButtonStates).toHaveBeenCalledTimes(1)
  })

  test('works without a close button or template', () => {
    const session = buildSession({ withElements: false })
    handleUploadStateChange(session, true)
    expect(session.uploadsPending).toBe(true)
    expect(session.uploadCompletionPromise).toBeInstanceOf(Promise)
  })
})

describe('uploadControls', () => {
  test('setUploadsPending(true) installs a fresh completion and marks pending', () => {
    const session = buildSession()
    const controls = uploadControls(session)
    controls.setUploadsPending(true)
    expect(controls.isUploadPending()).toBe(true)
    expect(session.uploadCompletionPromise).toBeInstanceOf(Promise)
    expect(session.template.dataset.uploading).toBe('true')
  })

  test('setUploadsPending(false) settles an open completion', async () => {
    const session = buildSession()
    const controls = uploadControls(session)
    controls.setUploadsPending(true)
    const completion = session.uploadCompletionPromise
    controls.setUploadsPending(false)
    await expect(completion).resolves.toBeUndefined()
    expect(controls.isUploadPending()).toBe(false)
    expect(session.uploadCompletionPromise).toBeNull()
  })

  test('setUploadsPending(false) with nothing open just clears the state', () => {
    const session = buildSession()
    const controls = uploadControls(session)
    controls.setUploadsPending(false)
    expect(controls.isUploadPending()).toBe(false)
    expect(session.updateActionButtonStates).toHaveBeenCalledTimes(1)
  })

  test('resolveUploadCompletion resolves waiters and clears pending', async () => {
    const session = buildSession()
    const controls = uploadControls(session)
    controls.setUploadsPending(true)
    const waiting = waitForUploads(session)
    controls.resolveUploadCompletion()
    await expect(waiting).resolves.toBeUndefined()
    expect(controls.isUploadPending()).toBe(false)
    expect(session.resolveUploadCompletion).toBeNull()
    expect(session.closeBtn.disabled).toBe(false)
  })

  test('resolveUploadCompletion is a no-op with nothing pending', () => {
    const session = buildSession()
    const controls = uploadControls(session)
    controls.resolveUploadCompletion()
    expect(session.updateActionButtonStates).not.toHaveBeenCalled()
  })
})
