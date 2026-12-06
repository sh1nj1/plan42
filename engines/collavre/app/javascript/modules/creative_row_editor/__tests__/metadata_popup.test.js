/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'

const getMock = jest.fn()
const updateMetadataMock = jest.fn()
const alertDialogMock = jest.fn()

jest.unstable_mockModule('../../../lib/api/creatives', () => ({
  default: { get: getMock, updateMetadata: updateMetadataMock },
}))
jest.unstable_mockModule('../../../lib/utils/dialog', () => ({
  alertDialog: alertDialogMock,
  confirmDialog: jest.fn(),
}))

const {
  loadMetadataForCreative, isMetadataPopupVisible, reloadOpenMetadata, bindMetadataPopup,
} = await import('../metadata_popup')

const flushPromises = () => new Promise((resolve) => setTimeout(resolve, 0))

function buildSession({ creativeId = '9', withPopup = true, withButtons = true } = {}) {
  const form = document.createElement('form')
  if (creativeId) form.dataset.creativeId = creativeId
  const metadataPopup = withPopup ? document.createElement('div') : null
  if (metadataPopup) metadataPopup.style.display = 'none'
  return {
    form,
    metadataPopup,
    metadataEditor: withPopup ? document.createElement('textarea') : null,
    metadataBtn: document.createElement('button'),
    metadataCloseBtn: withButtons ? document.createElement('button') : null,
    metadataSaveBtn: withButtons ? document.createElement('button') : null,
    editTickets: { take: jest.fn() },
  }
}

let errorSpy
beforeEach(() => {
  getMock.mockReset()
  updateMetadataMock.mockReset()
  alertDialogMock.mockReset()
  errorSpy = jest.spyOn(console, 'error').mockImplementation(() => {})
})
afterEach(() => errorSpy.mockRestore())

describe('loadMetadataForCreative', () => {
  test('fills the editor with the creative metadata as YAML', async () => {
    const session = buildSession()
    getMock.mockResolvedValue({ data: { owner: 'kim', tags: ['a'] } })
    loadMetadataForCreative(session, '9')
    await flushPromises()
    expect(getMock).toHaveBeenCalledWith('9')
    expect(session.metadataEditor.value).toBe('owner: kim\ntags:\n  - a\n')
  })

  test('renders an empty object when the creative has no metadata', async () => {
    const session = buildSession()
    getMock.mockResolvedValue({})
    loadMetadataForCreative(session, '9')
    await flushPromises()
    expect(session.metadataEditor.value).toBe('{}\n')
  })

  test('alerts when loading fails', async () => {
    const session = buildSession()
    getMock.mockRejectedValue(new Error('boom'))
    loadMetadataForCreative(session, '9')
    await flushPromises()
    expect(alertDialogMock).toHaveBeenCalledWith('Failed to load metadata')
  })

  test.each([
    ['no id', '', true],
    ['no popup', '9', false],
  ])('skips with %s', (_label, id, withPopup) => {
    loadMetadataForCreative(buildSession({ withPopup }), id)
    expect(getMock).not.toHaveBeenCalled()
  })
})

describe('isMetadataPopupVisible', () => {
  test('reflects the popup display', () => {
    const session = buildSession()
    expect(isMetadataPopupVisible(session)).toBe(false)
    session.metadataPopup.style.display = 'block'
    expect(isMetadataPopupVisible(session)).toBe(true)
    expect(isMetadataPopupVisible({ metadataPopup: null })).toBeFalsy()
  })
})

describe('reloadOpenMetadata', () => {
  test('does nothing while the popup is hidden', () => {
    const session = buildSession()
    reloadOpenMetadata(session, '3', { data: { a: 1 } })
    expect(session.metadataPopup.dataset.creativeId).toBeUndefined()
    expect(session.metadataEditor.value).toBe('')
  })

  test('uses metadata already in the payload', () => {
    const session = buildSession()
    session.metadataPopup.style.display = 'block'
    reloadOpenMetadata(session, '3', { data: { a: 1 } })
    expect(session.metadataPopup.dataset.creativeId).toBe('3')
    expect(session.metadataEditor.value).toBe('a: 1\n')
    expect(getMock).not.toHaveBeenCalled()
  })

  test('null metadata in the payload renders as an empty object', () => {
    const session = buildSession()
    session.metadataPopup.style.display = 'block'
    reloadOpenMetadata(session, undefined, { data: null })
    expect(session.metadataPopup.dataset.creativeId).toBe('')
    expect(session.metadataEditor.value).toBe('{}\n')
  })

  test('fetches when the payload has no metadata', async () => {
    const session = buildSession()
    session.metadataPopup.style.display = 'block'
    getMock.mockResolvedValue({ data: { b: 2 } })
    reloadOpenMetadata(session, '4', {})
    await flushPromises()
    expect(getMock).toHaveBeenCalledWith('4')
    expect(session.metadataEditor.value).toBe('b: 2\n')
  })
})

describe('bindMetadataPopup', () => {
  test('binds nothing without the popup elements', () => {
    const session = buildSession({ withPopup: false })
    bindMetadataPopup(session)
    session.metadataBtn.click()
    expect(getMock).not.toHaveBeenCalled()
  })

  test('the button opens the popup for the open creative, then closes it', async () => {
    const session = buildSession()
    getMock.mockResolvedValue({ data: { x: 1 } })
    bindMetadataPopup(session)

    session.metadataBtn.click()
    expect(session.editTickets.take).toHaveBeenCalled()
    expect(session.metadataPopup.dataset.creativeId).toBe('9')
    expect(session.metadataPopup.style.display).toBe('block')
    await flushPromises()
    expect(session.metadataEditor.value).toBe('x: 1\n')

    session.metadataBtn.click()
    expect(session.metadataPopup.style.display).toBe('none')
    expect(getMock).toHaveBeenCalledTimes(1)
  })

  test('the button does nothing when no creative is open', () => {
    const session = buildSession({ creativeId: '' })
    bindMetadataPopup(session)
    session.metadataBtn.click()
    expect(session.metadataPopup.style.display).toBe('none')
    expect(session.editTickets.take).not.toHaveBeenCalled()
  })

  test('the close button hides the popup', () => {
    const session = buildSession()
    bindMetadataPopup(session)
    session.metadataPopup.style.display = 'block'
    session.metadataCloseBtn.click()
    expect(session.metadataPopup.style.display).toBe('none')
  })

  test('works without close and save buttons', () => {
    const session = buildSession({ withButtons: false })
    expect(() => bindMetadataPopup(session)).not.toThrow()
  })

  describe('save', () => {
    function openSession() {
      const session = buildSession()
      bindMetadataPopup(session)
      session.metadataPopup.style.display = 'block'
      session.metadataPopup.dataset.creativeId = '9'
      return session
    }

    test('PATCHes the parsed YAML and hides the popup on success', async () => {
      const session = openSession()
      session.metadataEditor.value = 'owner: kim\n'
      updateMetadataMock.mockResolvedValue({ ok: true })
      session.metadataSaveBtn.click()
      await flushPromises()
      expect(updateMetadataMock).toHaveBeenCalledWith('9', { owner: 'kim' })
      expect(session.metadataPopup.style.display).toBe('none')
    })

    test('an empty document saves as an empty object', async () => {
      const session = openSession()
      session.metadataEditor.value = ''
      updateMetadataMock.mockResolvedValue({ ok: true })
      session.metadataSaveBtn.click()
      await flushPromises()
      expect(updateMetadataMock).toHaveBeenCalledWith('9', {})
    })

    test('alerts the server error on a failed response', async () => {
      const session = openSession()
      session.metadataEditor.value = 'a: 1'
      updateMetadataMock.mockResolvedValue({ ok: false, json: () => Promise.resolve({ error: 'nope' }) })
      session.metadataSaveBtn.click()
      await flushPromises()
      expect(alertDialogMock).toHaveBeenCalledWith('Failed to save metadata: nope')
      expect(session.metadataPopup.style.display).toBe('block')
    })

    test('falls back to Unknown error', async () => {
      const session = openSession()
      session.metadataEditor.value = 'a: 1'
      updateMetadataMock.mockResolvedValue({ ok: false, json: () => Promise.resolve({}) })
      session.metadataSaveBtn.click()
      await flushPromises()
      expect(alertDialogMock).toHaveBeenCalledWith('Failed to save metadata: Unknown error')
    })

    test('alerts when the request rejects', async () => {
      const session = openSession()
      session.metadataEditor.value = 'a: 1'
      updateMetadataMock.mockRejectedValue(new Error('offline'))
      session.metadataSaveBtn.click()
      await flushPromises()
      expect(alertDialogMock).toHaveBeenCalledWith('Failed to save metadata')
    })

    test('alerts on invalid YAML without sending', () => {
      const session = openSession()
      session.metadataEditor.value = 'a: [unclosed'
      session.metadataSaveBtn.click()
      expect(updateMetadataMock).not.toHaveBeenCalled()
      expect(alertDialogMock).toHaveBeenCalledWith(expect.stringMatching(/^Invalid YAML format: /))
    })

    test('does nothing when the popup has no creative id', () => {
      const session = openSession()
      delete session.metadataPopup.dataset.creativeId
      session.metadataSaveBtn.click()
      expect(updateMetadataMock).not.toHaveBeenCalled()
    })
  })
})
