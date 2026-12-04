/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'
import { Application } from '@hotwired/stimulus'
import TopicsController from '../topics_controller'

describe('TopicsController loop marker', () => {
    let application, controller
    const labels = JSON.stringify({ states: { running: 'Running', awaiting_user: 'Awaiting user' } })

    beforeEach(() => {
        global.requestAnimationFrame = (fn) => { fn(); return 0 }
        document.body.innerHTML = `
          <div id="comments-popup" data-controller="comments--topics" data-topic-main-text="All Messages"
               data-automation-labels='${labels}'>
            <div data-comments--topics-target="list"></div>
            <button data-comments--topics-target="topicListButton" aria-expanded="false"></button>
          </div>
        `
        application = Application.start()
        application.register('comments--topics', TopicsController)
        return new Promise((resolve) => setTimeout(resolve, 0)).then(() => {
            controller = application.getControllerForElementAndIdentifier(
                document.getElementById('comments-popup'), 'comments--topics'
            )
            controller.topics = [{ id: 1, name: 'Main' }, { id: 2, name: 'QA run', loop: { state: 'running', source: 'rule' } }]
            controller.archivedTopics = [{ id: 3, name: 'Old', loop: { state: 'awaiting_user', source: 'keep' } }]
            controller.showingArchived = true
            controller.mainTopicId = '1'
        })
    })

    afterEach(() => {
        document.body.innerHTML = ''
        application.stop()
        jest.restoreAllMocks()
    })

    const chip = (id) => controller.listTarget.querySelector(`.topic-tag[data-id="${id}"]`)
    const render = () => controller.renderTopics(controller.topics, false, false, false)

    test('a topic whose loop is in progress shows ⚡ in place of "#"', () => {
        render()
        expect(chip(1).textContent.trim()).toBe('#Main')
        expect(chip(2).textContent.trim()).toBe('⚡QA run')
        expect(chip(2).querySelector('.topic-loop-marker').title).toBe('Running')
        expect(chip(3).textContent.trim()).toBe('⚡Old')
        expect(chip(3).querySelector('.topic-loop-marker').title).toBe('Awaiting user')
    })

    test('a loop broadcast updates the marker and the open topic list', () => {
        render()
        const refresh = jest.spyOn(controller, 'refreshOpenTopicListPopup')

        controller.handleTopicMessage({ action: 'updated', topic: { id: 1, loop: { state: 'running', source: 'keep' } } })
        expect(chip(1).textContent.trim()).toBe('⚡Main')

        controller.handleTopicMessage({ action: 'updated', topic: { id: 2, loop: null } })
        expect(chip(2).textContent.trim()).toBe('#QA run')
        expect(controller.topics[1].loop).toBeNull()
        expect(refresh).toHaveBeenCalledTimes(2)
    })

    test('a loop broadcast for an archived topic updates its chip', () => {
        render()
        controller.handleTopicMessage({ action: 'updated', topic: { id: 3, loop: null } })
        expect(chip(3).textContent.trim()).toBe('#Old')
        expect(controller.archivedTopics[0].loop).toBeNull()
    })

    test('a broadcast that keeps the loop state, or names an unknown topic, re-renders nothing', () => {
        render()
        const renderSpy = jest.spyOn(controller, 'renderTopics')

        controller.handleTopicMessage({ action: 'updated', topic: { id: 2, loop: { state: 'running', source: 'rule' } } })
        controller.handleTopicMessage({ action: 'updated', topic: { id: 99, loop: { state: 'running' } } })
        expect(renderSpy).not.toHaveBeenCalled()
    })

    test('the archived chips keep their unread badge', () => {
        controller.archivedTopics[0].unread_count = 4
        render()
        expect(chip(3).querySelector('.topic-unread-badge').textContent).toBe('4')
    })
})
