# frozen_string_literal: true

module Collavre
  module Workflow
    # The `judge` condition: asks a decision model (TypesafeAI or a judge
    # agent) the rule's questions about the event's comment and passes when
    # every answer meets `pass_if`.
    #
    #   judge:
    #     questions: { has_pr: { type: choice, instructions: "...", options: { YES: "...", NO: "..." } } }
    #     pass_if:   { has_pr: YES }          # choice: an option or a list of options
    #                { risk: { gte: 0.7 } }   # probability/score: gte and/or lte bounds
    #
    # The judge is a judge-capable agent shared on the creative (billed to its
    # owner); without one, the deployment's Typesafe judge. Any failure fails
    # the condition, so a hook never acts on an unanswered question.
    class Judge
      KEYS = %w[questions pass_if].freeze
      BOUNDS = %w[gte lte].freeze
      TIMEOUT_SECONDS = 30
      SYSTEM_PROMPT = "You evaluate a message posted in a collaboration tool. Answer every question about the message strictly."

      def self.valid?(config)
        return false unless config.is_a?(Hash) && (config.keys - KEYS).empty?

        questions = DecisionQuestions.new(config["questions"]).definitions
        pass_if = config["pass_if"]
        pass_if.is_a?(Hash) && pass_if.any? &&
          pass_if.all? { |name, expected| questions.key?(name) && valid_expectation?(questions[name], expected) }
      rescue ArgumentError, KeyError, NoMethodError
        false
      end

      def self.valid_expectation?(definition, expected)
        if definition["type"].to_s == "choice"
          options = definition["options"].keys.map(&:to_s)
          values = Array(expected)
          values.any? && values.all? { |value| options.include?(value) }
        else
          expected.is_a?(Hash) && expected.any? && (expected.keys - BOUNDS).empty? &&
            expected.values.all? { |value| value.is_a?(Numeric) }
        end
      end
      private_class_method :valid_expectation?

      def initialize(config, context, rule_id: nil)
        @questions = config["questions"]
        @pass_if = config["pass_if"]
        @context = context
        @rule_id = rule_id
      end

      def pass?
        content = @context.dig("comment", "content").to_s
        return false if content.blank?

        answers = client&.judge(content, questions: @questions)&.fetch("answers")
        return false unless answers

        @pass_if.all? { |name, expected| satisfied?(answers.fetch(name), expected) }
      rescue StandardError => e
        Rails.logger.error("[Workflow::Judge] error=#{e.class.name} rule_id=#{@rule_id.inspect}")
        false
      end

      private

      def satisfied?(answer, expected)
        type, value = answer.first
        return Array(expected).include?(value) if type == "choice"

        expected.all? { |bound, limit| bound == "gte" ? value >= limit : value <= limit }
      end

      def client
        judge = creative&.find_ai_agent(:feedback, capability: :judge)
        return agent_client(judge) if judge

        api_key = IntegrationSettings::Resolver.get(:typesafe_api_key)
        return log_unavailable if api_key.blank?

        build_client(vendor: "typesafe", model: SystemSetting.screening_model, api_key: api_key,
          gateway_url: IntegrationSettings::Resolver.get(:typesafe_api_base), usage_user: author)
      end

      def agent_client(judge)
        build_client(vendor: judge.llm_vendor, model: judge.llm_model,
          api_key: judge.llm_api_key.presence || judge.creator&.llm_api_key,
          gateway_url: judge.gateway_url.presence || judge.creator&.gateway_url, usage_user: judge)
      end

      def build_client(vendor:, model:, api_key:, gateway_url:, usage_user:)
        AiClient.new(
          vendor: vendor, model: model, system_prompt: SYSTEM_PROMPT,
          llm_api_key: api_key, gateway_url: gateway_url,
          request_timeout_seconds: -> { TIMEOUT_SECONDS },
          context: { user: usage_user, usage_source_task: task, evaluation_session_id: SecureRandom.uuid }
        )
      end

      def log_unavailable
        Rails.logger.warn("[Workflow::Judge] no judge available rule_id=#{@rule_id.inspect}")
        nil
      end

      def creative
        @creative ||= Creative.find_by(id: @context.dig("creative", "id"))
      end

      def author
        User.find_by(id: @context.dig("comment", "user_id"))
      end

      def task
        Task.find_by(id: @context.dig("task", "id")) if @context.dig("task", "id")
      end
    end
  end
end
