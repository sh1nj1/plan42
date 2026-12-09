module Collavre
  class UsersController < ApplicationController
    include UsersController::Registration
    include UsersController::AiProfileAccess
    include UsersController::AiUserManagement
    include UsersController::ContactManagement
    include UsersController::AdminOperations
    include UsersController::ProfileAndSettings

    # The AI agent settings page shows its gateway's runtime card.
    helper Collavre::AgentGatewaysHelper
  end
end
