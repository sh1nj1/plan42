# frozen_string_literal: true

module Collavre
  # Raised out of AiClient#chat when the agent gateway, rather than the
  # provider behind it, ended the request (it shut down, restarted or dropped
  # the reverse tunnel). Unlike other provider failures it is not turned into
  # an "AI Error" reply: AiAgent::GatewayInterruption suspends the turn so it
  # resumes as the same task once the gateway is back.
  class GatewayInterruptedError < StandardError
  end
end
