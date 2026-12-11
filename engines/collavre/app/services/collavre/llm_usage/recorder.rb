# frozen_string_literal: true

module Collavre
  class LlmUsage
    class Recorder
      attr_reader :execution_id

      def initialize(context:, vendor:, model:, measurement: nil)
        @identity = Attribution.snapshot(context).merge(agent_id: Attribution.agent(context)&.id, vendor: vendor, model: model.to_s)
        @evaluation = context[:usage_source_task].present? || context[:evaluation_session_id].present?
        @execution_id = SecureRandom.uuid
        @measurement = measurement || (vendor == "cli_proxy" ? "run" : "call")
        @sequence = 0
        @seen = {}.compare_by_identity
        @pending_parts = {}
        @pending_context = {}
        @pending = false
      end

      # The gateway this execution's requests go to, resolved per call: a later
      # change of the agent's gateway must not rewrite which machine ran it.
      def bind_gateway(gateway)
        @identity[:agent_gateway_id] = gateway.id
      end

      def observe(chunk)
        @pending = true
        @pending_parts.merge!(TokenNormalizer.parts(chunk).compact)
        # A streamed message is rebuilt without it, so the chunk is the only sight of it.
        @pending_context = TokenNormalizer.context(chunk).presence || @pending_context
      end

      def record(response)
        return if response.respond_to?(:role) && response.role != :assistant
        return if @seen.key?(response)

        @seen[response] = true
        context = TokenNormalizer.context(response).presence || @pending_context
        persist(TokenNormalizer.parts(response), TokenNormalizer.raw_usage(response), runtime_of(response).merge(context))
        clear_pending
      end

      def finish(response = nil)
        record(response) if response
        persist(@pending_parts, {}, @pending_context) if @pending || @sequence.zero?
        clear_pending
      end

      def attach(log)
        return unless log.is_a?(ActivityLog)

        LlmUsage.where(execution_id: execution_id).update_all(activity_log_id: log.id)
      end

      private

      def clear_pending
        @pending_parts = {}
        @pending_context = {}
        @pending = false
      end

      # Each provider response is its own HTTP exchange, so each row reads the
      # engine from its own headers. Only a gateway's responses are asked.
      def runtime_of(response)
        return {} unless @identity[:agent_gateway_id]

        CliProxy::CallRuntime.from_response(response)
      end

      def persist(parts, raw, extra = {})
        @sequence += 1
        usage = TokenNormalizer.normalize(parts, raw, vendor: @identity[:vendor])
        usage[:raw_usage]["purpose"] = "evaluation" if @evaluation
        LlmUsage.create!(
          @identity.merge(usage).merge(extra).merge(
            event_key: "#{execution_id}:#{@sequence}", execution_id: execution_id,
            measurement: @measurement, occurred_at: Time.current
          )
        )
      end
    end
  end
end
