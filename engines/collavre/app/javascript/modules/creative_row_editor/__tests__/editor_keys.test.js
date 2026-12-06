/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'

const { handleEditorEnterKey, handleEditorKeyDown, handleDocumentEnter } = await import('../editor_keys')

function keyEvent(props) {
  return { preventDefault: jest.fn(), ...props }
}

function buildSession(boundary = { atStart: false, atEnd: false }) {
  return {
    addNew: jest.fn(),
    addChild: jest.fn(),
    closeByUser: jest.fn(),
    levelDown: jest.fn(),
    levelUp: jest.fn(),
    move: jest.fn(),
    lexicalEditor: {
      selectionBoundary: jest.fn(() => boundary),
      focus: jest.fn(),
    },
  }
}

describe('handleEditorEnterKey', () => {
  test('adds a new sibling and reports the key as handled', () => {
    const session = buildSession()
    expect(handleEditorEnterKey(session)).toBe(true)
    expect(session.addNew).toHaveBeenCalledTimes(1)
  })
})

describe('handleEditorKeyDown', () => {
  let rafSpy
  beforeEach(() => {
    rafSpy = jest.spyOn(window, 'requestAnimationFrame').mockImplementation((cb) => { cb(); return 1 })
    global.requestAnimationFrame = window.requestAnimationFrame
  })
  afterEach(() => {
    rafSpy.mockRestore()
  })

  test('does nothing without an editor instance', () => {
    const session = buildSession()
    const event = keyEvent({ key: 'Escape' })
    handleEditorKeyDown(session, event, null)
    expect(event.preventDefault).not.toHaveBeenCalled()
    expect(session.closeByUser).not.toHaveBeenCalled()
  })

  test.each([
    [{ key: 'Escape' }, 'closeByUser'],
    [{ key: 'Enter', altKey: true }, 'addChild'],
    [{ key: '.', ctrlKey: true, shiftKey: true }, 'levelDown'],
    [{ key: '>', metaKey: true, shiftKey: true }, 'levelDown'],
    [{ key: ',', ctrlKey: true, shiftKey: true }, 'levelUp'],
    [{ key: '<', metaKey: true, shiftKey: true }, 'levelUp'],
  ])('%j triggers %s', (props, action) => {
    const session = buildSession()
    const event = keyEvent(props)
    handleEditorKeyDown(session, event, {})
    expect(event.preventDefault).toHaveBeenCalled()
    expect(session[action]).toHaveBeenCalledTimes(1)
    expect(session.move).not.toHaveBeenCalled()
  })

  test('a level shortcut without shift is not a structure action', () => {
    const session = buildSession()
    const event = keyEvent({ key: '.', ctrlKey: true })
    handleEditorKeyDown(session, event, {})
    expect(session.levelDown).not.toHaveBeenCalled()
    expect(event.preventDefault).not.toHaveBeenCalled()
  })

  test('ignores keys that are neither shortcuts nor boundary moves', () => {
    const session = buildSession({ atStart: true, atEnd: true })
    const event = keyEvent({ key: 'a' })
    handleEditorKeyDown(session, event, {})
    expect(session.lexicalEditor.selectionBoundary).not.toHaveBeenCalled()
    expect(event.preventDefault).not.toHaveBeenCalled()
  })

  test('a non-string key is ignored', () => {
    const session = buildSession({ atStart: true, atEnd: true })
    const event = keyEvent({ key: undefined, ctrlKey: true })
    handleEditorKeyDown(session, event, {})
    expect(session.move).not.toHaveBeenCalled()
  })

  test.each([
    [{ key: 'ArrowUp' }, { atStart: true, atEnd: false }, -1],
    [{ key: 'P', ctrlKey: true }, { atStart: true, atEnd: false }, -1],
    [{ key: 'ArrowDown' }, { atStart: false, atEnd: true }, 1],
    [{ key: 'n', metaKey: true }, { atStart: false, atEnd: true }, 1],
  ])('%j at the boundary moves by the direction and refocuses', (props, boundary, direction) => {
    const session = buildSession(boundary)
    const editor = {}
    const event = keyEvent(props)
    handleEditorKeyDown(session, event, editor)
    expect(session.lexicalEditor.selectionBoundary).toHaveBeenCalledWith(editor)
    expect(event.preventDefault).toHaveBeenCalled()
    expect(session.move).toHaveBeenCalledWith(direction)
    expect(session.lexicalEditor.focus).toHaveBeenCalled()
  })

  test.each([
    [{ key: 'ArrowUp' }, { atStart: false, atEnd: true }],
    [{ key: 'ArrowDown' }, { atStart: true, atEnd: false }],
  ])('%j away from the matching boundary lets the editor move the caret', (props, boundary) => {
    const session = buildSession(boundary)
    const event = keyEvent(props)
    handleEditorKeyDown(session, event, {})
    expect(event.preventDefault).not.toHaveBeenCalled()
    expect(session.move).not.toHaveBeenCalled()
  })
})

describe('handleDocumentEnter', () => {
  let addButton
  beforeEach(() => {
    document.body.innerHTML = `
      <div class="creative-actions-row"><button class="add-creative-btn">Add</button></div>
      <div id="plain">text</div>
      <input id="field">
      <div id="editable"></div>
    `
    addButton = document.querySelector('.add-creative-btn')
    addButton.click = jest.fn()
  })

  function enterOn(target, props = {}) {
    return keyEvent({ key: 'Enter', target, defaultPrevented: false, isComposing: false, ...props })
  }

  test('clicks the add button for a bare Enter on a non-interactive target', () => {
    const event = enterOn(document.getElementById('plain'))
    handleDocumentEnter(event)
    expect(event.preventDefault).toHaveBeenCalled()
    expect(addButton.click).toHaveBeenCalledTimes(1)
  })

  test('falls back to the new-root button', () => {
    document.querySelector('.creative-actions-row').innerHTML = '<button class="new-root-creative-btn">Root</button>'
    const root = document.querySelector('.new-root-creative-btn')
    root.click = jest.fn()
    handleDocumentEnter(enterOn(document.getElementById('plain')))
    expect(root.click).toHaveBeenCalledTimes(1)
  })

  test.each([
    ['already prevented', { defaultPrevented: true }],
    ['composing', { isComposing: true }],
    ['another key', { key: 'a' }],
    ['alt', { altKey: true }],
    ['ctrl', { ctrlKey: true }],
    ['meta', { metaKey: true }],
    ['shift', { shiftKey: true }],
  ])('ignores Enter when %s', (_label, props) => {
    const event = enterOn(document.getElementById('plain'), props)
    handleDocumentEnter(event)
    expect(addButton.click).not.toHaveBeenCalled()
    expect(event.preventDefault).not.toHaveBeenCalled()
  })

  test('ignores Enter inside an interactive control', () => {
    handleDocumentEnter(enterOn(document.getElementById('field')))
    expect(addButton.click).not.toHaveBeenCalled()
  })

  test('ignores Enter on a contentEditable target outside the selector', () => {
    const target = { closest: () => null, isContentEditable: true }
    handleDocumentEnter(enterOn(target))
    expect(addButton.click).not.toHaveBeenCalled()
  })

  test('treats a target without closest() as non-interactive', () => {
    const event = enterOn({})
    handleDocumentEnter(event)
    expect(addButton.click).toHaveBeenCalledTimes(1)
  })

  test('handles a missing target', () => {
    handleDocumentEnter(enterOn(null))
    expect(addButton.click).toHaveBeenCalledTimes(1)
  })

  test('does nothing when there is no add button', () => {
    document.querySelector('.creative-actions-row').remove()
    const event = enterOn(document.getElementById('plain'))
    handleDocumentEnter(event)
    expect(event.preventDefault).not.toHaveBeenCalled()
  })
})
