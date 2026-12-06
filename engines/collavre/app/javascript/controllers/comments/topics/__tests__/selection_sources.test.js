/** @jest-environment jsdom */
import { jest } from '@jest/globals'
import {
    urlTopicId,
    currentTopicIdOf,
    hasDeepLinkSelection,
    clearUrlTopicId,
    releaseDeepLinkSelection,
    releaseSelectionSourcesOtherThan,
} from '../selection_sources'

function visit(search) {
    window.history.replaceState({ keep: true }, '', `/creatives/1${search}`)
}

function controller(overrides = {}) {
    const c = { overrideTopicId: undefined, serverLastTopicId: undefined, ...overrides }
    c.clearOverrideTopicId = jest.fn(() => { c.overrideTopicId = undefined })
    return c
}

afterEach(() => visit(''))

test('urlTopicId reads ?topic_id=', () => {
    visit('?topic_id=5')
    expect(urlTopicId()).toBe('5')
    visit('')
    expect(urlTopicId()).toBeNull()
})

describe('currentTopicIdOf', () => {
    test('prefers the override, even when empty', () => {
        visit('?topic_id=5')
        expect(currentTopicIdOf(controller({ overrideTopicId: '7', serverLastTopicId: '9' }))).toBe('7')
        expect(currentTopicIdOf(controller({ overrideTopicId: '', serverLastTopicId: '9' }))).toBe('')
    })

    test('then the URL, then the saved preference, then blank', () => {
        visit('?topic_id=5')
        expect(currentTopicIdOf(controller({ overrideTopicId: null, serverLastTopicId: '9' }))).toBe('5')
        visit('')
        expect(currentTopicIdOf(controller({ serverLastTopicId: '9' }))).toBe('9')
        expect(currentTopicIdOf(controller())).toBe('')
    })
})

test('hasDeepLinkSelection reports an override or a URL topic', () => {
    expect(hasDeepLinkSelection(controller({ overrideTopicId: '' }))).toBe(true)
    expect(hasDeepLinkSelection(controller())).toBe(false)
    visit('?topic_id=5')
    expect(hasDeepLinkSelection(controller())).toBe(true)
})

describe('clearUrlTopicId', () => {
    test('drops only a matching topic id and keeps history state', () => {
        visit('?topic_id=5&x=1')
        clearUrlTopicId(6)
        expect(window.location.search).toBe('?topic_id=5&x=1')
        clearUrlTopicId(5)
        expect(window.location.search).toBe('?x=1')
        expect(window.history.state).toEqual({ keep: true })
    })
})

test('releaseDeepLinkSelection clears the override and a matching URL topic', () => {
    visit('?topic_id=5')
    const c = controller({ overrideTopicId: '5' })
    releaseDeepLinkSelection(c, '5')
    expect(c.clearOverrideTopicId).toHaveBeenCalled()
    expect(window.location.search).toBe('')
})

describe('releaseSelectionSourcesOtherThan', () => {
    test('drops sources naming a different topic', () => {
        visit('?topic_id=5')
        const c = controller({ overrideTopicId: '4' })
        releaseSelectionSourcesOtherThan(c, '6')
        expect(c.clearOverrideTopicId).toHaveBeenCalled()
        expect(window.location.search).toBe('')
    })

    test('keeps sources that already name the selection, or are unset', () => {
        visit('?topic_id=6')
        const c = controller({ overrideTopicId: '6' })
        releaseSelectionSourcesOtherThan(c, 6)
        expect(c.clearOverrideTopicId).not.toHaveBeenCalled()
        expect(window.location.search).toBe('?topic_id=6')

        visit('')
        const unset = controller()
        releaseSelectionSourcesOtherThan(unset, '6')
        expect(unset.clearOverrideTopicId).not.toHaveBeenCalled()
    })
})
