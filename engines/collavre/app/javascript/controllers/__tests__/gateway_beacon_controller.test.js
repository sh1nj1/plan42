/**
 * @jest-environment jsdom
 */

import { jest } from '@jest/globals'
import { Application } from '@hotwired/stimulus'
import GatewayBeaconController from '../gateway_beacon_controller'

const flush = async () => {
  for (let i = 0; i < 5; i += 1) await Promise.resolve()
}

const beaconHtml = (id, state, label, title = '') => `
  <span class="gateway-beacon is-${state}" ${title ? `title="${title}"` : ''}
        data-gateway-beacon-target="beacon" data-gateway-id="${id}" data-state="${state}">
    <span class="gateway-beacon__dot"></span><span class="gateway-beacon__label">${label}</span>
  </span>`

describe('gateway-beacon', () => {
  let application
  let hidden

  const beacon = (id) => document.querySelector(`.gateway-beacon[data-gateway-id="${id}"]`)
  const label = (id) => beacon(id).querySelector('.gateway-beacon__label').textContent
  const tunnelStatus = () => document.querySelector('[data-gateway-beacon-target="tunnelStatus"]')
  const respond = (body, ok = true) => {
    global.fetch = jest.fn().mockResolvedValue({ ok, status: ok ? 200 : 500, json: async () => body })
  }
  const poll = async () => {
    jest.advanceTimersByTime(30000)
    await flush()
  }

  beforeEach(async () => {
    jest.useFakeTimers()
    hidden = false
    Object.defineProperty(document, 'hidden', { configurable: true, get: () => hidden })
    document.body.innerHTML = `
      <div data-controller="gateway-beacon" data-gateway-beacon-url-value="/settings/agent-gateways.json"
           data-gateway-beacon-unknown-label-value="Not checked">
        ${beaconHtml(1, 'online', 'Online')}
        ${beaconHtml(2, 'offline', 'Offline', 'timed out')}
        ${beaconHtml(3, 'inactive', 'Inactive')}
        <p data-gateway-beacon-target="tunnelStatus" data-gateway-id="1">Connected · 5 seconds</p>
      </div>`
    application = Application.start()
    application.register('gateway-beacon', GatewayBeaconController)
    await flush()
  })

  afterEach(() => {
    application.stop()
    document.body.innerHTML = ''
    jest.useRealTimers()
    delete document.hidden
  })

  test('repaints beacons and the tunnel line from each poll', async () => {
    respond([
      { id: 1, state: 'offline', label: 'Offline', detail: 'engines down', tunnel_status: 'Not connected' },
      { id: 2, state: 'online', label: 'Online', detail: null, tunnel_status: null },
      { id: 99, state: 'online', label: 'Online', detail: null, tunnel_status: null },
    ])
    await poll()

    expect(global.fetch).toHaveBeenCalledWith('/settings/agent-gateways.json', {
      headers: { Accept: 'application/json' },
      credentials: 'same-origin',
    })
    expect(beacon(1).className).toBe('gateway-beacon is-offline')
    expect(beacon(1).dataset.state).toBe('offline')
    expect(beacon(1).title).toBe('engines down')
    expect(label(1)).toBe('Offline')
    expect(tunnelStatus().textContent).toBe('Not connected')
    expect(beacon(2).className).toBe('gateway-beacon is-online')
    expect(beacon(2).hasAttribute('title')).toBe(false)
    expect(label(3)).toBe('Inactive')
  })

  test('leaves the tunnel line alone when the poll has nothing new for it', async () => {
    const node = tunnelStatus().firstChild
    respond([{ id: 1, state: 'online', label: 'Online', detail: null, tunnel_status: 'Connected · 5 seconds' }])
    await poll()
    expect(tunnelStatus().firstChild).toBe(node)

    respond([{ id: 1, state: 'online', label: 'Online', detail: null, tunnel_status: null }])
    await poll()
    expect(tunnelStatus().textContent).toBe('Connected · 5 seconds')
  })

  test.each([
    ['an error response', () => respond({}, false)],
    ['a network failure', () => { global.fetch = jest.fn().mockRejectedValue(new Error('offline')) }],
  ])('stops vouching for a state after %s', async (_name, arrange) => {
    arrange()
    await poll()

    expect(beacon(1).className).toBe('gateway-beacon is-unknown')
    expect(label(1)).toBe('Not checked')
    expect(beacon(2).hasAttribute('title')).toBe(false)
    expect(label(2)).toBe('Not checked')
    expect(beacon(3).className).toBe('gateway-beacon is-inactive')
    expect(label(3)).toBe('Inactive')
  })

  test('skips the poll while the tab is hidden and stops when disconnected', async () => {
    respond([])
    hidden = true
    await poll()
    expect(global.fetch).not.toHaveBeenCalled()

    hidden = false
    await poll()
    expect(global.fetch).toHaveBeenCalledTimes(1)

    document.querySelector('[data-controller="gateway-beacon"]').remove()
    await flush()
    await poll()
    expect(global.fetch).toHaveBeenCalledTimes(1)
  })
})
