/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'

const {
  announceEditingStop, stopEditingPing, startEditingPresence, stopSessionEditingPing, setSaveStatus,
} = await import('../editing_presence')

function buildSession(creativeId = '') {
  const form = document.createElement('form')
  if (creativeId) form.dataset.creativeId = creativeId
  return { form, editingPingInterval: null }
}

function recordEvents(name) {
  const events = []
  const handler = (event) => events.push(event.detail)
  document.addEventListener(name, handler)
  return { events, stop: () => document.removeEventListener(name, handler) }
}

describe('editing presence', () => {
  beforeEach(() => jest.useFakeTimers())
  afterEach(() => jest.useRealTimers())

  test('announceEditingStop dispatches the stop event', () => {
    const rec = recordEvents('creative-editing:stop')
    announceEditingStop(7)
    rec.stop()
    expect(rec.events).toEqual([{ creativeId: 7 }])
  })

  test('startEditingPresence announces and keeps pinging every 3s', () => {
    const session = buildSession()
    const rec = recordEvents('creative-editing:start')
    startEditingPresence(session, '12')
    expect(rec.events).toEqual([{ creativeId: 12 }])
    jest.advanceTimersByTime(6000)
    expect(rec.events).toHaveLength(3)
    stopEditingPing(session)
    expect(session.editingPingInterval).toBeNull()
    jest.advanceTimersByTime(6000)
    rec.stop()
    expect(rec.events).toHaveLength(3)
  })

  test('startEditingPresence replaces an earlier ping', () => {
    const session = buildSession()
    const rec = recordEvents('creative-editing:start')
    startEditingPresence(session, 1)
    startEditingPresence(session, 2)
    rec.events.length = 0
    jest.advanceTimersByTime(3000)
    rec.stop()
    stopEditingPing(session)
    expect(rec.events).toEqual([{ creativeId: 2 }])
  })

  test('startEditingPresence ignores a non-numeric id', () => {
    const session = buildSession()
    const rec = recordEvents('creative-editing:start')
    startEditingPresence(session, null)
    rec.stop()
    expect(rec.events).toEqual([])
    expect(session.editingPingInterval).toBeNull()
  })

  test('stopEditingPing is a no-op without a ping', () => {
    const session = buildSession()
    expect(() => stopEditingPing(session)).not.toThrow()
    expect(session.editingPingInterval).toBeNull()
  })

  describe('stopSessionEditingPing', () => {
    test('stops the ping and announces the stop for the open creative', () => {
      const session = buildSession('5')
      startEditingPresence(session, '5')
      const rec = recordEvents('creative-editing:stop')
      stopSessionEditingPing(session)
      rec.stop()
      expect(session.editingPingInterval).toBeNull()
      expect(rec.events).toEqual([{ creativeId: 5 }])
    })

    test('stops the ping silently for a row without an id', () => {
      const session = buildSession('')
      startEditingPresence(session, '5')
      const rec = recordEvents('creative-editing:stop')
      stopSessionEditingPing(session)
      rec.stop()
      expect(session.editingPingInterval).toBeNull()
      expect(rec.events).toEqual([])
    })

    test('does nothing when no ping is running', () => {
      const session = buildSession('5')
      const rec = recordEvents('creative-editing:stop')
      stopSessionEditingPing(session)
      rec.stop()
      expect(rec.events).toEqual([])
    })
  })
})

describe('setSaveStatus', () => {
  afterEach(() => { document.body.innerHTML = '' })

  test('does nothing without the status element', () => {
    expect(() => setSaveStatus('saved')).not.toThrow()
  })

  test('shows the localized label for the state', () => {
    document.body.innerHTML = '<span id="inline-save-status" data-label-saved="Saved!" data-label-pending="Pending"></span>'
    const el = document.getElementById('inline-save-status')
    setSaveStatus('saved')
    expect(el.textContent).toBe('Saved!')
    expect(el.dataset.state).toBe('saved')
  })

  test('a state without a label clears the text but records the state', () => {
    document.body.innerHTML = '<span id="inline-save-status">old</span>'
    const el = document.getElementById('inline-save-status')
    setSaveStatus('error')
    expect(el.textContent).toBe('')
    expect(el.dataset.state).toBe('error')
  })

  test('an empty state clears both', () => {
    document.body.innerHTML = '<span id="inline-save-status" data-state="saved">Saved</span>'
    const el = document.getElementById('inline-save-status')
    setSaveStatus('')
    expect(el.textContent).toBe('')
    expect(el.dataset.state).toBe('')
    setSaveStatus(undefined)
    expect(el.dataset.state).toBe('')
  })
})
