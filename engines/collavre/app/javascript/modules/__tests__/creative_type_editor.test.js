/** @jest-environment jsdom */
import { jest } from '@jest/globals'
import { CreativeTypeEditor } from '../creative_type_editor'
import SearchCombobox from '../../lib/search_combobox'

let editor, form, onChange
beforeEach(() => {
  window.HTMLElement.prototype.scrollIntoView = jest.fn()
  document.body.innerHTML = `<form><div data-creative-type-editor data-add-label='Add type "%{name}"' data-save-failed="Save failed">
    <input id="type" role="combobox"><input type="hidden" name="creative[creative_type]" disabled>
    <div class="common-popup" style="display:none"><ul></ul></div><button type="button">Cancel</button><span role="alert"></span>
  </div></form>`
  form = document.querySelector('form')
  form.firstChild.dataset.options = JSON.stringify([{ value: '', name: 'General' }, { value: 'milestone', name: 'Milestone' }])
  form.firstChild.dataset.typeProtection = JSON.stringify({ inbox: 'both', workflow_rule: 'one_way' })
  onChange = jest.fn()
  editor = new CreativeTypeEditor(form, onChange)
  editor.load({ id: 7, creative_type: '' })
})
afterEach(() => editor.popup.hide())

function search(text) {
  editor.input.focus()
  editor.input.value = text
  editor.input.dispatchEvent(new Event('input'))
}
function key(name, extra = {}) {
  const event = new KeyboardEvent('keydown', { key: name, bubbles: true, cancelable: true, ...extra })
  editor.input.dispatchEvent(event)
  return event
}

test('search is not submitted until an explicit selection, with keyboard accessibility', () => {
  search('mile')
  expect(new FormData(form).has('creative[creative_type]')).toBe(false)
  expect(editor.input.getAttribute('aria-expanded')).toBe('true')
  expect(document.getElementById(editor.input.getAttribute('aria-activedescendant')).getAttribute('role')).toBe('option')
  expect(key('Enter').defaultPrevented).toBe(true)
  expect(editor.value).toBe('milestone')
  expect(new FormData(form).get('creative[creative_type]')).toBe('milestone')
  editor.saved({ id: 7, creative_type: 'milestone' }, 'milestone')
  expect(editor.value).toBeUndefined()
})

test('normalizes and adds a custom type explicitly without injecting HTML', () => {
  search('  Ｐｒｏｊｅｃｔ   Ａ  ')
  expect(editor.popup.items).toEqual([{ name: 'Add type "project a"', value: 'project a', custom: true }])
  key('Enter')
  expect(editor.value).toBe('project a')
  search('PROJECT A')
  expect(editor.popup.items).toHaveLength(1)
  expect(editor.popup.items[0].custom).toBeUndefined()
  search('<img src=x>')
  expect(editor.root.querySelector('img')).toBeNull()
})

test.each(['Escape', 'Tab'])('%s cancels search without saving and preserves normal Tab navigation', name => {
  search('new type')
  const event = key(name)
  expect(editor.input.value).toBe('General')
  expect(editor.value).toBeUndefined()
  expect(onChange).not.toHaveBeenCalled()
  expect(event.defaultPrevented).toBe(name === 'Escape')
  expect(editor.input.hasAttribute('aria-activedescendant')).toBe(false)
})

test('blur cancels search, IME Enter does not add, and arrows navigate options', () => {
  search('new type')
  key('Enter', { isComposing: true })
  expect(editor.value).toBeUndefined()
  expect(key('a').defaultPrevented).toBe(false)
  editor.input.blur()
  expect(editor.input.value).toBe('General')
  editor.input.focus()
  key('ArrowDown')
  expect(editor.popup.activeIndex).toBe(1)
  key('ArrowUp')
  expect(editor.popup.activeIndex).toBe(0)
})

test('protected and too-long names cannot be added; existing system type is read only', () => {
  for (const value of ['INBOX', 'workflow_rule', 'x'.repeat(65)]) {
    search(value)
    expect(editor.popup.isOpen()).toBe(false)
  }
  editor.protectedLabels = { inbox: 'Inbox' }
  editor.load({ id: 7, creative_type: 'inbox' })
  expect(editor.input.disabled).toBe(true)
  expect(editor.input.value).toBe('Inbox')
})

test('protected types come from the server-rendered registry, not a hardcoded list', () => {
  form.firstChild.dataset.typeProtection = JSON.stringify({ ledger: 'one_way' })
  editor = new CreativeTypeEditor(form, onChange)
  editor.load({ id: 7, creative_type: '' })
  search('ledger')
  expect(editor.popup.isOpen()).toBe(false)
  search('inbox')
  expect(editor.popup.items).toEqual([{ name: 'Add type "inbox"', value: 'inbox', custom: true }])
  editor.load({ id: 7, creative_type: 'ledger' })
  expect(editor.input.disabled).toBe(true)
  expect(editor.cancelButton.disabled).toBe(true)
})

test('missing protection data protects nothing', () => {
  delete form.firstChild.dataset.typeProtection
  editor = new CreativeTypeEditor(form, onChange)
  editor.load({ id: 7, creative_type: 'workflow_rule' })
  expect(editor.input.disabled).toBe(false)
})

test('cancel restores the saved type, while a newer selection survives an older response', () => {
  editor.load({ id: 7, creative_type: 'project' })
  search('milestone')
  key('Enter')
  editor.saved({ id: 7, creative_type: 'other' }, 'other')
  expect(editor.value).toBe('milestone')
  form.querySelector('button').click()
  expect(editor.selectedValue).toBe('other')
  expect(editor.value).toBeUndefined()
  editor.saved({}, 'other')
  expect(editor.value).toBeUndefined()
})

test('failed saves display server errors and keep the draft, with a localized fallback', async () => {
  search('milestone')
  key('Enter')
  for (const data of [{ errors: ['Admin required'] }, { error: 'Forbidden' }, {}]) {
    const response = { clone: () => ({ json: async () => data }) }
    expect(await editor.failed(response)).toBe(response)
    expect(editor.error.textContent).toBe(data.error || data.errors?.join(' ') || 'Save failed')
    expect(editor.value).toBe('milestone')
  }
  await editor.failed({ clone: () => ({ json: async () => { throw new Error('Network') } }) })
  expect(editor.error.textContent).toBe('Save failed')
})

test('close drains a newer pending type and refuses navigation on failed saves', async () => {
  search('milestone')
  key('Enter')
  const save = jest.fn().mockResolvedValueOnce(undefined).mockImplementationOnce(async () => {
    editor.saved({ id: 7, creative_type: 'milestone' }, 'milestone')
  })
  await editor.flush(save)
  expect(save).toHaveBeenCalledTimes(2)
  const close = jest.fn()
  expect(await editor.beforeMove(close)).toBe(true)
  expect(close).not.toHaveBeenCalled()
  search('custom')
  key('Enter')
  const failed = jest.fn().mockResolvedValue({ ok: false })
  expect(await editor.flush(failed)).toEqual({ ok: false })
  expect(failed).toHaveBeenCalledTimes(1)
  expect(await editor.beforeMove(async () => 'save-failed')).toBe(false)
  expect(await editor.beforeMove(async () => undefined)).toBe(true)
})

test('shared selector can disable custom additions and accept a label accessor', () => {
  const popup = new SearchCombobox(editor.popup.element, { input: editor.input })
  popup.showOptions([{ label: 'Model' }], 'unknown', { label: item => item.label })
  expect(popup.isOpen()).toBe(false)
  popup.showOptions([{ label: 'Model' }], 'mod', { label: item => item.label })
  expect(popup.items).toHaveLength(1)
  popup.hide()
})

test('missing template tolerates loading, saving and failure handling', async () => {
  const absent = new CreativeTypeEditor(document.createElement('form'), onChange)
  absent.load()
  absent.saved({}, '')
  const response = {}
  expect(await absent.failed(response)).toBe(response)
  expect(absent.value).toBeUndefined()
})

test('late responses only update the session they saved', () => {
  const first = {}, second = {}
  editor.acknowledgeSave({}, { id: 7, creative_type: 'milestone' }, second, first)
  expect(editor.input.value).toBe('General')
  editor.acknowledgeSave({}, { id: 7, creative_type: 'milestone' }, first, first)
  expect(editor.input.value).toBe('Milestone')
  editor.acknowledgeSave({}, { id: 7, creative_type: '' }, null, first)
  expect(editor.input.value).toBe('General')
})


test('unsaved type remains flushable after an autosave failure and teardown closes the popup', () => {
  expect(editor.needsFlush(false, false)).toBe(false)
  expect(editor.needsFlush(true, false)).toBe(true)
  expect(editor.needsFlush(false, true)).toBe(true)
  search('milestone')
  key('Enter')
  expect(editor.needsFlush(false, false)).toBe(true)
  search('new type')
  editor.dispose()
  expect(editor.popup.isOpen()).toBe(false)
  new CreativeTypeEditor(document.createElement('form'), onChange).dispose()
})


test('body-only acknowledgment refreshes a type changed by another session', () => {
  editor.saved({ id: 7, creative_type: 'milestone' }, undefined)
  expect(editor.input.value).toBe('Milestone')
  expect(editor.value).toBeUndefined()
  editor.saved({ id: 7, creative_type: 'project' }, undefined)
  expect(editor.input.value).toBe('project')
  search('project')
  expect(editor.popup.items).toEqual([{ name: 'project', value: 'project' }])
})

test('body-only acknowledgment preserves a new pending selection', () => {
  search('custom')
  key('Enter')
  editor.saved({ id: 7, creative_type: 'milestone' }, undefined)
  expect(editor.input.value).toBe('custom')
  expect(editor.value).toBe('custom')
  form.querySelector('button').click()
  expect(editor.input.value).toBe('Milestone')
})

test('the rule settings panel follows the loaded and saved type', () => {
  const sync = jest.spyOn(editor.rulePanel, 'sync')
  const dispose = jest.spyOn(editor.rulePanel, 'dispose')
  editor.load({ id: 8, creative_type: 'workflow_rule' })
  expect(sync).toHaveBeenLastCalledWith(8, 'workflow_rule')
  editor.load()
  expect(sync).toHaveBeenLastCalledWith(undefined, '')
  editor.saved({ id: 8, creative_type: 'workflow_rule' }, 'workflow_rule')
  expect(sync).toHaveBeenLastCalledWith(8, 'workflow_rule')
  editor.dispose()
  expect(dispose).toHaveBeenCalled()
})
