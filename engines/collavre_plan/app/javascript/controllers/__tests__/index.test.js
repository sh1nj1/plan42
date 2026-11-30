/**
 * @jest-environment jsdom
 */

import { jest } from '@jest/globals'

jest.unstable_mockModule('collavre/lib/utils/dialog', () => ({ alertDialog: jest.fn() }))

const { registerControllers } = await import('../index')
const { default: SetPlanButtonController } = await import('../creatives/set_plan_button_controller')
const { default: SetPlanModalController } = await import('../creatives/set_plan_modal_controller')

describe('registerControllers', () => {
  test('registers the set plan button and modal controllers', () => {
    const application = { register: jest.fn() }

    registerControllers(application)

    expect(application.register).toHaveBeenCalledWith('creatives--set-plan-button', SetPlanButtonController)
    expect(application.register).toHaveBeenCalledWith('creatives--set-plan-modal', SetPlanModalController)
  })
})
