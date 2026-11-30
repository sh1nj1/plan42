/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'
import { Application } from '@hotwired/stimulus'

jest.unstable_mockModule('collavre/lib/utils/dialog', () => ({ alertDialog: jest.fn() }))

const { default: SetPlanButtonController } = await import('../set_plan_button_controller')
const { default: SetPlanModalController } = await import('../set_plan_modal_controller')

describe('SetPlanButtonController', () => {
  let application

  beforeEach(async () => {
    document.body.innerHTML = `
      <form id="toolbar-form">
        <button id="set-plan-btn"
                data-controller="creatives--set-plan-button"
                data-action="click->creatives--set-plan-button#open">Set Plan</button>
      </form>
      <div data-controller="creatives--set-plan-modal">
        <div data-creatives--set-plan-modal-target="modal" style="display:none"></div>
      </div>
    `
    application = Application.start()
    application.register('creatives--set-plan-button', SetPlanButtonController)
    application.register('creatives--set-plan-modal', SetPlanModalController)
    await Promise.resolve()
  })

  afterEach(() => {
    application.stop()
    document.body.innerHTML = ''
    document.body.classList.remove('no-scroll')
  })

  test('opens the set-plan modal that lives outside the button scope', () => {
    document.getElementById('set-plan-btn').click()

    expect(document.querySelector('[data-creatives--set-plan-modal-target="modal"]').style.display).toBe('flex')
    expect(document.body.classList.contains('no-scroll')).toBe(true)
  })

  test('prevents the default button action', () => {
    const submitted = jest.fn((event) => event.preventDefault())
    document.getElementById('toolbar-form').addEventListener('submit', submitted)
    const event = new MouseEvent('click', { bubbles: true, cancelable: true })

    document.getElementById('set-plan-btn').dispatchEvent(event)

    expect(event.defaultPrevented).toBe(true)
    expect(submitted).not.toHaveBeenCalled()
  })
})
