# frozen_string_literal: true

module Collavre
  class LlmUsage
    class TopicSummary
      DEFAULT_CONTEXT_LIMIT = 128_000

      def initialize(topic, user)
        @topic = topic
        @usage = LlmUsage.visible_to(user).where(topic_id: topic.id)
      end

      def call
        measurement, input, output, vendor, model = latest_conversation_usage
        context_limit = model_context_limit(vendor, model)
        {
          context_tokens: context_tokens(measurement, input, output),
          context_limit: context_limit || DEFAULT_CONTEXT_LIMIT,
          default_context_limit: context_limit.nil?,
          **totals
        }
      end

      private

      def context_tokens(measurement, input, output)
        return unless measurement == "call" && input && output

        input + output
      end

      def latest_conversation_usage
        # A moved topic starts a different proxy session because the creative ID
        # is part of its session key. Its cumulative usage still moves with it.
        conversation_usage.order(occurred_at: :desc, id: :desc)
          .pick(:measurement, :input_tokens, :output_tokens, :vendor, :model)
      end

      def conversation_usage
        # Auxiliary judges can be charged to the source task, but their
        # independent prompts are not part of the conversation context.
        @usage.where(creative_id: @topic.creative_id).where(<<~SQL.squish)
          COALESCE(llm_usages.raw_usage ->> 'purpose', '') != 'evaluation'
          AND NOT EXISTS (
            SELECT 1 FROM tasks
            WHERE tasks.id = llm_usages.task_id AND tasks.agent_id != llm_usages.agent_id
          )
        SQL
      end

      def totals
        count, input_count, output_count, input, output = @usage.pick(
          Arel.sql("COUNT(*), COUNT(input_tokens), COUNT(output_tokens), SUM(input_tokens), SUM(output_tokens)")
        )
        { input_tokens: input, output_tokens: output, partial: input_count < count || output_count < count }
      end

      def model_context_limit(vendor, model)
        return if vendor == "cli_proxy" # The local runtime can override the model window.


        provider = AiClient::VENDOR_TO_PROVIDER[vendor]
        return unless provider

        limit = RubyLLM.models.find(model, provider: provider).context_window
        limit if limit.to_i.positive?
      rescue RubyLLM::ModelNotFoundError
        nil
      end
    end
  end
end
