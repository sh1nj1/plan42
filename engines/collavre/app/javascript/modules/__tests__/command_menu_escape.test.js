/**
 * @jest-environment jsdom
 */

import { jest } from '@jest/globals'

jest.unstable_mockModule('../creative_link_picker', () => ({
  openCreativeLinkPicker: jest.fn(),
}))

await import('../command_menu')

const flush = () => new Promise((resolve) => setTimeout(resolve, 0))

// Registered MCP tools supply their own label/aliases/args, so the menu must
// render every one of them as text rather than markup.
const HOSTILE = {
  name: 'evil',
  label: '/evil<img src=x onerror="window.__xss = true">',
  aliases: ['<b class="alias">a</b>'],
  args: '<i class="arg">x</i>',
}

describe('command menu escaping', () => {
  const originalFetch = global.fetch

  afterEach(() => {
    document.body.innerHTML = ''
    global.fetch = originalFetch
  })

  test('label, aliases and args are rendered as text, not elements', async () => {
    global.fetch = jest.fn(() => Promise.resolve({ ok: true, json: () => Promise.resolve([HOSTILE]) }))
    document.body.innerHTML = `
      <form id="new-comment-form"><textarea></textarea></form>
      <div id="comments-popup" data-creative-id="7"></div>
      <div id="command-menu" style="display:none"><ul data-popup-list></ul></div>
    `
    document.dispatchEvent(new Event('turbo:load'))
    const textarea = document.querySelector('textarea')
    textarea.value = '/'
    textarea.setSelectionRange(1, 1)
    textarea.dispatchEvent(new Event('input', { bubbles: true }))
    await flush()

    const item = document.querySelector('#command-menu .common-popup-item')
    expect(item).not.toBeNull()
    expect(item.querySelector('img, b.alias, i.arg')).toBeNull()
    expect(item.querySelector('.command-label').textContent).toBe(HOSTILE.label)
    expect(item.querySelector('.command-aliases').textContent).toBe(`(${HOSTILE.aliases[0]})`)
    expect(item.querySelector('.command-args').textContent).toBe(HOSTILE.args)
  })
})
