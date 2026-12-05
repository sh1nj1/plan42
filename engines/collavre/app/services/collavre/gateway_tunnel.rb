# frozen_string_literal: true

module Collavre
  # Reverse tunnel for agent gateways: the proxy dials Collavre, long-polls
  # `/gateway_tunnel/jobs` for work and uploads results as events. The wire
  # contract lives in cli-openai-proxy `docs/reverse-tunnel.md`.
  module GatewayTunnel
    # Three missed proxy heartbeats (one every 10 s of upload silence).
    LIVENESS = 30.seconds
    # A delivered job must show a heartbeat or event within this window, or it
    # is offered again: the proxy may have restarted mid-poll.
    LEASE = 30.seconds
    # Polls arrive at least every 25 s while the proxy runs.
    CONNECTED_WINDOW = 45.seconds
    # How long an undelivered request waits for a connected / absent proxy.
    PICKUP_TIMEOUT = 30.seconds
    NOT_CONNECTED_TIMEOUT = 10.seconds
    MAX_DELIVERIES = 3
    # A caller that died without cancelling (SIGKILL, OOM) stops renewing its
    # job; the proxy's next upload is then answered 410 and its run killed.
    CALLER_TIMEOUT = 30.seconds
    CALLER_TOUCH_INTERVAL = 5.seconds

    class Error < StandardError
      attr_reader :code

      def initialize(message, code:)
        super(message)
        @code = code
      end
    end

    # The gateway, not the provider behind it, ended the request: it shut down
    # or restarted, stopped heartbeating, lost the job or never picked it up.
    # A Faraday::ConnectionFailed so RubyLLM treats it like any dropped
    # connection, and recognisable through RubyLLM's wrapping (as the cause of
    # its ConnectionError) so AiClient can suspend the turn instead of ending
    # it in an "AI Error" reply.
    class Interrupted < Faraday::ConnectionFailed
    end
  end
end
