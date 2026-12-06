/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'

const alertDialogMock = jest.fn()
jest.unstable_mockModule('../../../lib/utils/dialog', () => ({
  alertDialog: alertDialogMock,
  confirmDialog: jest.fn(),
}))

const {
  formatProgressDisplay, readProgressValue, progressValueChanged, setProgressState,
  updateProgressInputAvailability, rowFlagHasChildren, currentRowHasChildren,
  bindProgressInput, suspendProgressInputs,
} = await import('../progress_input')

function buildSession(overrides = {}) {
  const progressInput = document.createElement('input')
  progressInput.type = 'checkbox'
  const progressHiddenInput = document.createElement('input')
  progressHiddenInput.type = 'hidden'
  const progressValue = document.createElement('span')
  document.body.append(progressInput, progressHiddenInput, progressValue)
  return {
    progressInput,
    progressHiddenInput,
    progressValue,
    progressCompleteLabel: 'Done',
    progressIncompleteLabel: 'Todo',
    originalProgress: 0,
    currentRowElement: null,
    currentTree: null,
    editorRevision: 0,
    completionCascadePending: false,
    pendingSave: false,
    saveQueue: { cancelTimer: jest.fn() },
    requestSave: jest.fn(),
    ...overrides,
  }
}

// The Lit row reflects TreeBuilder's `has_children` onto the property.
function rowWithChildren() {
  const row = document.createElement('creative-tree-row')
  row.hasChildren = true
  return row
}

beforeEach(() => {
  document.body.innerHTML = ''
  jest.clearAllMocks()
})

describe('display and reading helpers', () => {
  test('formatProgressDisplay picks the complete/incomplete label', () => {
    const session = buildSession()
    expect(formatProgressDisplay(session, 1)).toBe('Done')
    expect(formatProgressDisplay(session, 0.5)).toBe('Todo')
  })

  test('readProgressValue reflects the checkbox, 0 without one', () => {
    const session = buildSession()
    expect(readProgressValue(session)).toBe(0)
    session.progressInput.checked = true
    expect(readProgressValue(session)).toBe(1)
    expect(readProgressValue({ progressInput: null })).toBe(0)
  })

  test('progressValueChanged compares the checkbox with the original progress', () => {
    const session = buildSession({ originalProgress: 1 })
    session.progressInput.checked = true
    expect(progressValueChanged(session)).toBe(false)
    session.progressInput.checked = false
    expect(progressValueChanged(session)).toBe(true)
    expect(progressValueChanged({ progressInput: null })).toBe(false)
  })
})

describe('setProgressState', () => {
  test('checks the box and writes the label', () => {
    const session = buildSession()
    setProgressState(session, 1)
    expect(session.progressInput.checked).toBe(true)
    expect(session.progressValue.textContent).toBe('Done')
    setProgressState(session, 0)
    expect(session.progressInput.checked).toBe(false)
    expect(session.progressValue.textContent).toBe('Todo')
  })

  test('works without a label element and is a no-op without the checkbox', () => {
    const session = buildSession({ progressValue: null })
    setProgressState(session, 1)
    expect(session.progressInput.checked).toBe(true)
    expect(() => setProgressState({ progressInput: null }, 1)).not.toThrow()
  })
})

describe('children detection', () => {
  test('rowFlagHasChildren reads the property or the attribute', () => {
    expect(rowFlagHasChildren(null)).toBe(false)
    expect(rowFlagHasChildren({ hasChildren: true })).toBe(true)
    expect(rowFlagHasChildren(rowWithChildren())).toBe(true)
    const attributeOnly = document.createElement('creative-tree-row')
    attributeOnly.setAttribute('has-children', 'true')
    expect(rowFlagHasChildren(attributeOnly)).toBe(true)
    expect(rowFlagHasChildren(document.createElement('creative-tree-row'))).toBe(false)
    expect(rowFlagHasChildren({})).toBe(false)
  })

  test('currentRowHasChildren uses the row element, else the tree\'s row, else false', () => {
    expect(currentRowHasChildren(buildSession({ currentRowElement: rowWithChildren() }))).toBe(true)

    const row = rowWithChildren()
    const tree = document.createElement('div')
    row.appendChild(tree)
    expect(currentRowHasChildren(buildSession({ currentTree: tree }))).toBe(true)

    expect(currentRowHasChildren(buildSession())).toBe(false)
  })
})

describe('updateProgressInputAvailability', () => {
  test('disables the checkbox for a complete row with children and submits 1', () => {
    const session = buildSession({ currentRowElement: rowWithChildren() })
    session.progressHiddenInput.disabled = true
    updateProgressInputAvailability(session, 1)
    expect(session.progressInput.disabled).toBe(true)
    expect(session.progressHiddenInput.disabled).toBe(false)
    expect(session.progressHiddenInput.value).toBe('1')
  })

  test('keeps the checkbox enabled otherwise and submits 0', () => {
    const session = buildSession({ currentRowElement: rowWithChildren() })
    updateProgressInputAvailability(session, 0)
    expect(session.progressInput.disabled).toBe(false)
    expect(session.progressHiddenInput.value).toBe('0')
  })

  test('works without a hidden input and is a no-op without a checkbox', () => {
    const session = buildSession({ progressHiddenInput: null })
    updateProgressInputAvailability(session, 1)
    expect(session.progressInput.disabled).toBe(false)
    expect(() => updateProgressInputAvailability({ progressInput: null }, 1)).not.toThrow()
  })
})

describe('bindProgressInput change handler', () => {
  test('toggling on a row with children arms the cascade, alerts, and saves at once', () => {
    const session = buildSession({ currentRowElement: rowWithChildren() })
    session.progressInput.dataset.childrenAlertMessage = 'Children too'
    bindProgressInput(session)
    session.progressInput.checked = true
    session.progressInput.dispatchEvent(new Event('change'))

    expect(session.editorRevision).toBe(1)
    expect(session.progressValue.textContent).toBe('Done')
    expect(session.completionCascadePending).toBe(true)
    expect(alertDialogMock).toHaveBeenCalledWith('Children too')
    expect(session.progressInput.disabled).toBe(true)
    expect(session.pendingSave).toBe(true)
    expect(session.saveQueue.cancelTimer).toHaveBeenCalled()
    expect(session.requestSave).toHaveBeenCalledTimes(1)
  })

  test('a cascade without an alert message does not alert', () => {
    const session = buildSession({ currentRowElement: rowWithChildren() })
    bindProgressInput(session)
    session.progressInput.checked = true
    session.progressInput.dispatchEvent(new Event('change'))
    expect(session.completionCascadePending).toBe(true)
    expect(alertDialogMock).not.toHaveBeenCalled()
  })

  test('a leaf row saves without cascading and clears a stale cascade flag', () => {
    const session = buildSession({ completionCascadePending: true, progressValue: null })
    session.progressInput.dataset.childrenAlertMessage = 'Children too'
    bindProgressInput(session)
    session.progressInput.checked = true
    session.progressInput.dispatchEvent(new Event('change'))
    expect(session.completionCascadePending).toBe(false)
    expect(alertDialogMock).not.toHaveBeenCalled()
    expect(session.requestSave).toHaveBeenCalledTimes(1)
  })

  test('toggling back to the original value on a parent does not cascade', () => {
    const session = buildSession({ currentRowElement: rowWithChildren(), originalProgress: 1 })
    bindProgressInput(session)
    session.progressInput.checked = true
    session.progressInput.dispatchEvent(new Event('change'))
    expect(session.completionCascadePending).toBe(false)
  })

  test('binds nothing without a checkbox', () => {
    expect(() => bindProgressInput({ progressInput: null })).not.toThrow()
  })
})

describe('suspendProgressInputs', () => {
  test('disables both fields when progress is not persisted and restores prior state', () => {
    const session = buildSession()
    session.progressHiddenInput.disabled = true
    const restore = suspendProgressInputs(session, false)
    expect(session.progressInput.disabled).toBe(true)
    expect(session.progressHiddenInput.disabled).toBe(true)
    restore()
    expect(session.progressInput.disabled).toBe(false)
    expect(session.progressHiddenInput.disabled).toBe(true)
  })

  test('leaves the fields alone when progress is persisted', () => {
    const session = buildSession()
    const restore = suspendProgressInputs(session, true)
    expect(session.progressInput.disabled).toBe(false)
    session.progressInput.disabled = true
    restore()
    expect(session.progressInput.disabled).toBe(true)
  })

  test('tolerates missing fields', () => {
    const restore = suspendProgressInputs({ progressInput: null, progressHiddenInput: null }, false)
    expect(() => restore()).not.toThrow()
  })
})
