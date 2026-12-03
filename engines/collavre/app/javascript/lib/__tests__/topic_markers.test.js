/**
 * @jest-environment jsdom
 */
import { topicMarkerHtml, unchangedLoopUpdate, topicUnreadBadgeHtml, mergeListedTopic } from '../topic_markers'

describe('topic_markers', () => {
    let element

    beforeEach(() => {
        const labels = JSON.stringify({ states: { running: 'Running', awaiting_user: 'Awaiting "user"' } })
        document.body.innerHTML = `<div data-automation-labels='${labels}'><span id="inside"></span></div>`
        element = document.getElementById('inside')
    })

    const marker = (topic, el = element) => {
        const div = document.createElement('div')
        div.innerHTML = topicMarkerHtml(topic, el)
        return div.querySelector('.topic-loop-marker')
    }

    test('a topic without a loop keeps its "#"', () => {
        expect(topicMarkerHtml({ id: 1, loop: null }, element)).toBe('#')
        expect(topicMarkerHtml({ id: 1 }, element)).toBe('#')
    })

    test('a running loop shows an active ⚡ titled with its state', () => {
        const m = marker({ loop: { state: 'running', source: 'rule' } })
        expect(m.textContent).toBe('⚡')
        expect(m.classList.contains('topic-loop-marker--active')).toBe(true)
        expect(m.dataset.state).toBe('running')
        expect(m.title).toBe('Running')
    })

    test('a waiting loop shows a dimmed ⚡ and escapes its label', () => {
        const m = marker({ loop: { state: 'awaiting_user' } })
        expect(m.classList.contains('topic-loop-marker--active')).toBe(false)
        expect(m.getAttribute('aria-label')).toBe('Awaiting "user"')
    })

    test('without labels the state names itself', () => {
        expect(marker({ loop: { state: 'stuck' } }, document.createElement('div')).title).toBe('stuck')
    })

    test('only a loop-only update that keeps the loop is unchanged', () => {
        const topic = { id: 1, name: 'QA', loop: { state: 'running', source: 'rule' } }
        expect(unchangedLoopUpdate(topic, { id: 1, loop: { state: 'running', source: 'rule' } })).toBe(true)
        expect(unchangedLoopUpdate({ id: 1 }, { id: 1, loop: null })).toBe(true)
        expect(unchangedLoopUpdate(topic, { id: 1, loop: { state: 'paused', source: 'rule' } })).toBe(false)
        expect(unchangedLoopUpdate(topic, { id: 1, loop: { state: 'running', source: 'keep' } })).toBe(false)
        expect(unchangedLoopUpdate(topic, { id: 1, loop: null })).toBe(false)
        expect(unchangedLoopUpdate(topic, { id: 1, name: 'QA', loop: topic.loop })).toBe(false)
        expect(unchangedLoopUpdate(topic, { id: 1, name: 'QA' })).toBe(false)
    })

    test('a broadcast merges into the list that holds the topic', () => {
        const active = [{ id: 1, name: 'A' }]
        const archived = [{ id: 2, name: 'B', loop: { state: 'running' } }]
        expect(mergeListedTopic([active, archived], { id: 2, loop: null })).toBe(true)
        expect(archived[0]).toEqual({ id: 2, name: 'B', loop: null })
        expect(mergeListedTopic([active, archived], { id: 1, name: 'A2' })).toBe(true)
        expect(active[0].name).toBe('A2')
        expect(mergeListedTopic([active, archived], { id: 2, loop: null })).toBe(false)
        expect(mergeListedTopic([active, archived], { id: 9, loop: null })).toBe(false)
    })

    test('the unread badge shows only a positive count', () => {
        expect(topicUnreadBadgeHtml({ unread_count: 2 })).toBe('<span class="topic-unread-badge">2</span>')
        expect(topicUnreadBadgeHtml({ unread_count: 0 })).toBe('')
        expect(topicUnreadBadgeHtml({})).toBe('')
    })
})
