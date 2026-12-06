/** @jest-environment jsdom */
import { jest } from '@jest/globals'
import {
    renderAddButton,
    renderCreationContainer,
    showInput,
    resetInput,
    handleInputKey,
    showEditInput,
    handleEditKey,
    cancelEdit,
} from '../topic_inline_inputs'

function controller(overrides = {}) {
    const listTarget = document.createElement('div')
    const creationContainerTarget = document.createElement('span')
    document.body.append(listTarget, creationContainerTarget)
    return {
        listTarget,
        creationContainerTarget,
        hasCreationContainerTarget: true,
        creativeId: '42',
        topics: [{ id: 1, name: 'First' }],
        archivedTopics: [],
        createTopic: jest.fn(),
        resetInput: jest.fn(),
        updateTopic: jest.fn(),
        cancelEdit: jest.fn(),
        ...overrides,
    }
}

function keyEvent(key, target = { value: '', dataset: {} }) {
    return { key, target, preventDefault: jest.fn() }
}

beforeEach(() => {
    global.requestAnimationFrame = fn => { fn(); return 1 }
})

afterEach(() => {
    jest.useRealTimers()
    document.body.innerHTML = ''
})

describe('creation container', () => {
    test('renderAddButton shows the + button', () => {
        const c = controller()
        renderAddButton(c)
        expect(c.creationContainerTarget.querySelector('.add-topic-btn')).not.toBeNull()
    })

    test('does nothing without the target', () => {
        const c = controller({ hasCreationContainerTarget: false })
        renderCreationContainer(c, true)
        expect(c.creationContainerTarget.innerHTML).toBe('')
    })

    test('hides and empties the container without create permission', () => {
        const c = controller()
        c.creationContainerTarget.innerHTML = '<b></b>'
        renderCreationContainer(c, false)
        expect(c.creationContainerTarget.hidden).toBe(true)
        expect(c.creationContainerTarget.innerHTML).toBe('')
    })

    test('keeps a name being typed for the same creative', () => {
        const c = controller({ _draftCreativeId: '42' })
        c.creationContainerTarget.innerHTML = '<input class="topic-input">'
        renderCreationContainer(c, true)
        expect(c.creationContainerTarget.hidden).toBe(false)
        expect(c.creationContainerTarget.querySelector('.topic-input')).not.toBeNull()
    })

    test('replaces a submitted or other-creative draft with the button', () => {
        const submitted = controller({ _draftCreativeId: '42', creating: true })
        submitted.creationContainerTarget.innerHTML = '<input class="topic-input">'
        renderCreationContainer(submitted, true)
        expect(submitted.creationContainerTarget.querySelector('.add-topic-btn')).not.toBeNull()

        const stale = controller({ _draftCreativeId: '7' })
        stale.creationContainerTarget.innerHTML = '<input class="topic-input">'
        renderCreationContainer(stale, true)
        expect(stale.creationContainerTarget.querySelector('.add-topic-btn')).not.toBeNull()

        const empty = controller({ _draftCreativeId: '42' })
        renderCreationContainer(empty, true)
        expect(empty.creationContainerTarget.querySelector('.add-topic-btn')).not.toBeNull()
    })
})

describe('showInput / resetInput / handleInputKey', () => {
    test('showInput swaps in a focused input and records the draft creative', () => {
        const c = controller()
        c.listTarget.dataset.newTopicPlaceholder = 'Topic name'
        const event = { preventDefault: jest.fn() }
        showInput(c, event)
        const input = c.creationContainerTarget.querySelector('input')
        expect(event.preventDefault).toHaveBeenCalled()
        expect(c._draftCreativeId).toBe('42')
        expect(input.placeholder).toBe('Topic name')
        expect(document.activeElement).toBe(input)
    })

    test('showInput falls back to English and ignores a missing target', () => {
        const c = controller()
        showInput(c, { preventDefault: jest.fn() })
        expect(c.creationContainerTarget.querySelector('input').placeholder).toBe('New Topic')

        const without = controller({ hasCreationContainerTarget: false })
        showInput(without, { preventDefault: jest.fn() })
        expect(without._draftCreativeId).toBeUndefined()
    })

    test('resetInput restores the button after a short delay unless creating', () => {
        jest.useFakeTimers()
        const c = controller()
        resetInput(c)
        jest.advanceTimersByTime(200)
        expect(c.creationContainerTarget.querySelector('.add-topic-btn')).not.toBeNull()

        const creating = controller({ creating: true })
        resetInput(creating)
        const missing = controller({ hasCreationContainerTarget: false })
        resetInput(missing)
        jest.advanceTimersByTime(200)
        expect(creating.creationContainerTarget.innerHTML).toBe('')
        expect(missing.creationContainerTarget.innerHTML).toBe('')
    })

    test('Enter creates a named topic, blank Enter and Escape reset, other keys are ignored', () => {
        const c = controller()
        const enter = keyEvent('Enter', { value: '  Plan  ' })
        handleInputKey(c, enter)
        expect(enter.preventDefault).toHaveBeenCalled()
        expect(c.createTopic).toHaveBeenCalledWith('Plan')

        handleInputKey(c, keyEvent('Enter', { value: '   ' }))
        handleInputKey(c, keyEvent('Escape'))
        handleInputKey(c, keyEvent('a'))
        expect(c.resetInput).toHaveBeenCalledTimes(2)
        expect(c.createTopic).toHaveBeenCalledTimes(1)
    })
})

describe('rename', () => {
    test('showEditInput ignores unknown topics', () => {
        const c = controller()
        const el = document.createElement('span')
        el.innerHTML = 'First'
        showEditInput(c, el, 9)
        expect(el.innerHTML).toBe('First')
    })

    test('showEditInput swaps the chip for a selected rename input', () => {
        const c = controller()
        const el = document.createElement('span')
        el.innerHTML = '#First'
        document.body.appendChild(el)
        showEditInput(c, el, '1')
        const input = el.querySelector('.topic-edit-input')
        expect(el.dataset.originalHtml).toBe('#First')
        expect(input.value).toBe('First')
        expect(input.dataset.topicId).toBe('1')
        expect(document.activeElement).toBe(input)
    })

    test('handleEditKey saves, cancels on blank or Escape, and ignores other keys', () => {
        const c = controller()
        const enter = keyEvent('Enter', { value: ' Renamed ', dataset: { topicId: '1' } })
        handleEditKey(c, enter)
        expect(c.updateTopic).toHaveBeenCalledWith('1', 'Renamed')

        const blank = keyEvent('Enter', { value: ' ', dataset: { topicId: '1' } })
        handleEditKey(c, blank)
        expect(c.cancelEdit).toHaveBeenCalledWith(blank)

        const escape = keyEvent('Escape')
        handleEditKey(c, escape)
        expect(escape.preventDefault).toHaveBeenCalled()
        expect(c.cancelEdit).toHaveBeenCalledWith(escape)

        handleEditKey(c, keyEvent('x'))
        expect(c.cancelEdit).toHaveBeenCalledTimes(2)
    })

    test('cancelEdit restores the chip once per blur burst and re-badges it', () => {
        jest.useFakeTimers()
        const c = controller({ topics: [{ id: 1, name: 'First', unread_count: 2 }] })
        c.listTarget.innerHTML = '<span class="topic-tag" data-id="1"><input class="topic-edit-input"></span>'
        const chip = c.listTarget.firstElementChild
        chip.dataset.originalHtml = 'First<button></button>'
        const event = { target: chip.querySelector('input') }

        cancelEdit(c, event)
        expect(chip.dataset.originalHtml).toBeUndefined()
        expect(chip.querySelector('.topic-unread-badge').textContent).toBe('2')

        chip.dataset.originalHtml = 'Again'
        cancelEdit(c, { target: chip })
        expect(chip.dataset.originalHtml).toBe('Again')

        jest.advanceTimersByTime(100)
        expect(c.editCancelling).toBe(false)
    })

    test('cancelEdit tolerates a target outside a chip or without saved HTML', () => {
        jest.useFakeTimers()
        const c = controller()
        cancelEdit(c, { target: document.createElement('input') })
        jest.advanceTimersByTime(100)
        const chip = document.createElement('span')
        chip.className = 'topic-tag'
        chip.innerHTML = 'Plain'
        cancelEdit(c, { target: chip })
        expect(chip.innerHTML).toBe('Plain')
    })
})
