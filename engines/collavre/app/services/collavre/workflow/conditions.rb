# frozen_string_literal: true

module Collavre
  module Workflow
    class Conditions
      # judge stays last: all? stops at the first miss, so the model is only
      # asked once every cheaper condition has passed.
      KEYS = %w[source author_agent body_contains body_pattern liquid scope judge].freeze
      PATTERN_TIMEOUT = 0.1
      MAX_PATTERN_LENGTH = 500
      MAX_MATCHES = 5

      def self.match?(conditions, context, rule_id: nil)
        new(conditions, context, rule_id: rule_id).match?
      end

      def self.valid_liquid?(expression)
        return true if expression.nil?

        parse_liquid(expression, error_mode: :strict)
        true
      rescue Liquid::SyntaxError
        false
      end

      # A tool argument is a Liquid template (`{{ match }}`), not a condition.
      def self.valid_liquid_template?(template)
        Liquid::Template.parse(template, error_mode: :strict)
        true
      rescue Liquid::SyntaxError
        false
      end

      def self.valid_pattern?(pattern)
        return false unless pattern.is_a?(String) && pattern.present? && pattern.length <= MAX_PATTERN_LENGTH

        compile_pattern(pattern)
        true
      rescue RegexpError
        false
      end

      # Case-insensitive, with a match timeout so a rule author cannot stall
      # the worker with a catastrophic pattern.
      def self.compile_pattern(pattern)
        Regexp.new(pattern, Regexp::IGNORECASE, timeout: PATTERN_TIMEOUT)
      end

      # Distinct matches of +pattern+ in the comment, in order, at most
      # MAX_MATCHES. Each is the whole match.
      def self.pattern_matches(pattern, context)
        content = context.dig("comment", "content")
        return [] if content.blank?

        content.to_enum(:scan, compile_pattern(pattern)).map { Regexp.last_match[0] }.uniq.first(MAX_MATCHES)
      rescue RegexpError, Regexp::TimeoutError
        []
      end

      def self.parse_liquid(expression, error_mode: :lax)
        expression = expression.strip
        expression = "{% if #{expression} %}true{% endif %}" unless expression.start_with?("{%")
        Liquid::Template.parse(expression, error_mode: error_mode)
      end

      def initialize(conditions, context, rule_id: nil)
        @conditions = conditions
        @context = context
        @rule_id = rule_id
      end

      # +anchor_id+ is the creative that linked the rule's context directly
      # (see Resolver#anchor_for); the scope condition compares it.
      def match?(conditions = @conditions, rule_id: @rule_id, anchor_id: nil)
        @conditions = conditions.to_h.stringify_keys
        @rule_id = rule_id
        @anchor_id = anchor_id

        KEYS.all? do |key|
          !@conditions.key?(key) || send("#{key}_matches?", @conditions[key])
        end
      end

      private

      def source_matches?(sources)
        envelope = SystemEvents::Envelope.in(@context)

        envelope.present? && Array(sources).include?(envelope.source)
      end

      def author_agent_matches?(expected)
        return false unless author

        expected == author.ai_user?
      end

      def body_contains_matches?(fragments)
        content = @context.dig("comment", "content")
        return false if content.nil?

        body = content.downcase
        Array(fragments).any? { |fragment| body.include?(fragment.to_s.downcase) }
      end

      def body_pattern_matches?(pattern)
        self.class.pattern_matches(pattern, @context).any?
      end

      def judge_matches?(config)
        Judge.new(config, @context, rule_id: @rule_id).pass?
      end

      def liquid_matches?(expression)
        template = self.class.parse_liquid(expression)
        template.render(@context.except("agent", :agent)).strip == "true"
      rescue StandardError => e
        Rails.logger.error("[Workflow::Conditions] Liquid error=#{e.class.name} rule_id=#{@rule_id.inspect}")
        false
      end

      # direct: the context is linked on the new child's parent (child_added) or
      # on the event's creative itself, not inherited from further up.
      def scope_matches?(scope)
        return true if scope == "subtree"

        expected = @context.dig("parent", "id") || @context.dig("creative", "id")
        @anchor_id.present? && @anchor_id == expected
      end

      def author
        return @author if defined?(@author)

        @author = User.find_by(id: @context.dig("comment", "user_id"))
      end
    end
  end
end
