// CollavrePlan Engine Controllers
import CreativesSetPlanButtonController from "./creatives/set_plan_button_controller"
import CreativesSetPlanModalController from "./creatives/set_plan_modal_controller"

export function registerControllers(application) {
  application.register("creatives--set-plan-button", CreativesSetPlanButtonController)
  application.register("creatives--set-plan-modal", CreativesSetPlanModalController)
}
