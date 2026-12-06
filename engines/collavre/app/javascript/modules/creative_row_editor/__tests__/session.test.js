/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'

const { CreativeSaveQueue } = await import('../../creative_save_queue')
const { queryEditorElements, createEditorSession, bindSessionActions } = await import('../session')
const { buildEditorDom } = await import('../../__tests__/support/inline_editor_dom')

beforeEach(() => {
  document.body.innerHTML = ''
})

describe('queryEditorElements', () => {
  test('resolves every rendered element by id and reads missing ones as null', () => {
    buildEditorDom(document.body)
    const elements = queryEditorElements()
    expect(elements.form).toBe(document.getElementById('inline-edit-form-element'))
    expect(elements.closeBtn).toBe(document.getElementById('inline-close'))
    expect(elements.metadataEditor).toBe(document.getElementById('metadata-yaml-editor'))
    expect(elements.markdownTextarea).toBe(document.getElementById('markdown-editor-textarea'))
    // Not rendered by the test skeleton.
    expect(elements.deletePopupToggle).toBeNull()
    expect(elements.toggleMarkdownBtn).toBe(document.getElementById('inline-toggle-markdown'))
    expect(Object.keys(elements)).toHaveLength(37)
  })

  test('every element is null without the form', () => {
    expect(Object.values(queryEditorElements()).every((el) => el === null)).toBe(true)
  })
})

describe('createEditorSession', () => {
  test('merges services, elements and fresh editor state', () => {
    const template = buildEditorDom(document.body)
    const progress = document.getElementById('inline-creative-progress')
    progress.dataset.completeLabel = 'Done'
    progress.dataset.incompleteLabel = 'Todo'
    const listeners = { add: jest.fn() }
    const deleteAttachment = jest.fn()

    const session = createEditorSession(template, { listeners, deleteAttachment })

    expect(session.template).toBe(template)
    expect(session.listeners).toBe(listeners)
    expect(session.deleteAttachment).toBe(deleteAttachment)
    expect(session.form.id).toBe('inline-edit-form-element')
    expect(session.editorContainer).toBe(template.querySelector('[data-lexical-editor-root]'))
    expect(session.progressCompleteLabel).toBe('Done')
    expect(session.progressIncompleteLabel).toBe('Todo')
    expect(session.progressHiddenInput).toBe(document.querySelector('input[type="hidden"][name="creative[progress]"]'))
    expect(session.saveQueue).toBeInstanceOf(CreativeSaveQueue)
    expect(session.destroyedCreativeIds).toBeInstanceOf(Set)
    expect(typeof session.editTickets.take).toBe('function')
    expect(session).toMatchObject({
      markdownMode: false, currentTree: null, pendingSave: false, isDirty: false,
      originalContent: '', originalProgress: 0, editorRevision: 0, closeSaveInProgress: false,
    })
  })

  test('falls back to English progress labels and null optional elements', () => {
    const template = document.createElement('div')
    document.body.appendChild(template)
    const session = createEditorSession(template, {})
    expect(session.progressCompleteLabel).toBe('Complete')
    expect(session.progressIncompleteLabel).toBe('Incomplete')
    expect(session.editorContainer).toBeNull()
    expect(session.progressHiddenInput).toBeNull()
  })

  test('each session gets its own mutable state', () => {
    const template = buildEditorDom(document.body)
    const a = createEditorSession(template, {})
    const b = createEditorSession(template, {})
    a.destroyedCreativeIds.add('1')
    expect(b.destroyedCreativeIds.size).toBe(0)
    expect(a.saveQueue).not.toBe(b.saveQueue)
    expect(a.editTickets).not.toBe(b.editTickets)
  })
})

describe('bindSessionActions', () => {
  test('exposes each action as a session method that receives the session first', () => {
    const session = { value: 2 }
    const add = jest.fn((s, n) => s.value + n)
    const noop = jest.fn()
    bindSessionActions(session, { add, noop })
    expect(session.add(3)).toBe(5)
    expect(add).toHaveBeenCalledWith(session, 3)
    session.noop('a', 'b')
    expect(noop).toHaveBeenCalledWith(session, 'a', 'b')
  })

  test('bound methods can call one another through the session', () => {
    const session = {}
    bindSessionActions(session, {
      outer: (s, x) => s.inner(x) * 2,
      inner: (s, x) => x + 1,
    })
    expect(session.outer(1)).toBe(4)
  })
})
