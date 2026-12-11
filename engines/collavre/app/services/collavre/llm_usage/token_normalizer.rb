# frozen_string_literal: true

module Collavre
  class LlmUsage
    class TokenNormalizer
      FIELDS = { input_tokens: :input, output_tokens: :output,
                 cache_read_tokens: :cache_read, cache_write_tokens: :cache_write }.freeze

      def self.parts(response)
        tokens = response.tokens if response.respond_to?(:tokens)
        FIELDS.to_h do |key, method|
          value = tokens.public_send(method) if tokens.respond_to?(method)
          [ key, count?(value) ? value : nil ]
        end
      end

      # The last model call a runtime reported beside its run totals. Its input
      # already includes cached tokens, so the two counts add up to the context.
      def self.context(response)
        reported = response.context_usage if response.respond_to?(:context_usage)
        return {} unless reported.is_a?(Hash)

        input, output, window = reported.values_at("input_tokens", "output_tokens", "context_window")
        return {} unless count?(input) && count?(output)

        { context_tokens: input + output, context_window: (window if count?(window) && window.positive?) }
      end

      def self.count?(value)
        value.is_a?(Integer) && value >= 0
      end

      def self.normalize(parts, raw_usage = {}, vendor: nil)
        parts = parts.dup
        if %w[openai cli_proxy].include?(vendor) && parts[:cache_write_tokens] == 0 && !raw_usage.dig("prompt_tokens_details", "cache_write_tokens")
          parts[:cache_write_tokens] = nil
        end
        input = parts[:input_tokens]
        total = input && input + parts[:cache_read_tokens].to_i + parts[:cache_write_tokens].to_i
        parts.merge(input_tokens: total, raw_usage: { "ruby_llm" => parts, "provider" => raw_usage,
                                                   "input_semantics" => "uncached_plus_cache" })
      end

      # Keep only provider usage, never prompts, tool arguments, or credentials.
      def self.raw_usage(response)
        raw = response.raw if response.respond_to?(:raw)
        body = raw.respond_to?(:body) ? raw.body : raw
        return usage_from(body) if body.is_a?(Hash)
        return {} unless body.is_a?(String)

        if body.lstrip.start_with?("{")
          usage_from(JSON.parse(body))
        else
          body.lines.grep(/^data: /).each_with_object({}) do |line, usage|
            usage.merge!(usage_from(JSON.parse(line.delete_prefix("data: "))))
          rescue JSON::ParserError
            next
          end
        end
      rescue JSON::ParserError
        {}
      end

      def self.usage_from(body)
        value = body["usage"] || body["usageMetadata"] || body.dig("message", "usage")
        value.is_a?(Hash) ? value : {}
      end
    end
  end
end
