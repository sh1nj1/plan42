/** @jest-environment jsdom */
import { jest } from '@jest/globals'
import {
    TOPIC_SCROLL_DURATION,
    easeOutCubic,
    centeredScrollLeft,
    cancelProgrammaticScroll,
    scrollTopicIntoView,
    interruptProgrammaticScroll,
} from '../topic_scroll'

function rect(left, width) {
    return () => ({ left, width })
}

function list({ scrollLeft = 0, scrollWidth = 1000, clientWidth = 200, left = 0 } = {}) {
    const el = document.createElement('div')
    Object.defineProperty(el, 'scrollWidth', { value: scrollWidth })
    Object.defineProperty(el, 'clientWidth', { value: clientWidth })
    el.scrollLeft = scrollLeft
    el.getBoundingClientRect = rect(left, clientWidth)
    return el
}

function chip(left, width = 40) {
    const el = document.createElement('span')
    el.getBoundingClientRect = rect(left, width)
    return el
}

let frames
beforeEach(() => {
    frames = new Map()
    let next = 1
    global.requestAnimationFrame = jest.fn(fn => { const id = next++; frames.set(id, fn); return id })
    global.cancelAnimationFrame = jest.fn(id => frames.delete(id))
    jest.spyOn(performance, 'now').mockReturnValue(0)
})

afterEach(() => {
    jest.restoreAllMocks()
})

test('easeOutCubic eases from 0 to 1', () => {
    expect(easeOutCubic(0)).toBe(0)
    expect(easeOutCubic(1)).toBe(1)
    expect(easeOutCubic(0.5)).toBeCloseTo(0.875)
})

test('centeredScrollLeft centres the chip and clamps to the scroll range', () => {
    expect(centeredScrollLeft(list(), chip(400))).toBe(320)
    expect(centeredScrollLeft(list(), chip(-500))).toBe(0)
    expect(centeredScrollLeft(list(), chip(5000))).toBe(800)
    expect(centeredScrollLeft(list({ scrollWidth: 100 }), chip(400))).toBe(0)
})

test('cancelProgrammaticScroll is a no-op without a frame', () => {
    const controller = { _topicScrollFrame: null }
    cancelProgrammaticScroll(controller)
    expect(global.cancelAnimationFrame).not.toHaveBeenCalled()
})

test('scrollTopicIntoView animates to the centred position', () => {
    const controller = { listTarget: list(), _topicScrollFrame: null }
    scrollTopicIntoView(controller, chip(400))

    const first = controller._topicScrollFrame
    frames.get(first)(TOPIC_SCROLL_DURATION / 2)
    expect(controller.listTarget.scrollLeft).toBeCloseTo(320 * 0.875)
    expect(controller._topicScrollFrame).not.toBe(first)

    frames.get(controller._topicScrollFrame)(TOPIC_SCROLL_DURATION)
    expect(controller.listTarget.scrollLeft).toBe(320)
    expect(controller._topicScrollFrame).toBeNull()
})

test('scrollTopicIntoView replaces a running animation', () => {
    const controller = { listTarget: list(), _topicScrollFrame: null }
    scrollTopicIntoView(controller, chip(400))
    const first = controller._topicScrollFrame
    scrollTopicIntoView(controller, chip(600))
    expect(global.cancelAnimationFrame).toHaveBeenCalledWith(first)
})

test('scrollTopicIntoView skips tiny moves, closed popups and interrupted strips', () => {
    const still = { listTarget: list(), _topicScrollFrame: null }
    scrollTopicIntoView(still, chip(80))
    expect(global.requestAnimationFrame).not.toHaveBeenCalled()

    scrollTopicIntoView({ listTarget: list(), _topicScrollFrame: null, _popupClosed: true }, chip(400))
    scrollTopicIntoView({ listTarget: list(), _topicScrollFrame: null, _topicScrollInterrupted: true }, chip(400))
    expect(global.requestAnimationFrame).not.toHaveBeenCalled()
})

test('interruptProgrammaticScroll stops the animation and records the gesture', () => {
    const controller = { listTarget: list(), _topicScrollFrame: null, _topicScrollInterruptionVersion: 2 }
    scrollTopicIntoView(controller, chip(400))
    interruptProgrammaticScroll(controller)
    expect(controller._topicScrollInterruptionVersion).toBe(3)
    expect(controller._topicScrollInterrupted).toBe(true)
    expect(controller._topicScrollFrame).toBeNull()
})
