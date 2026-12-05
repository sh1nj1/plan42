# frozen_string_literal: true

module Collavre
  module Workflow
    # Runs a `tool` hook handler: renders the rule's arguments and calls the
    # tool as the agent whose reply raised the event, with that agent's tool
    # grants and creative permissions — a rule can never do more than the
    # agent could have done itself.
    #
    # With a `body_pattern` condition the tool runs once per distinct match
    # (`{{ match }}`, at most Conditions::MAX_MATCHES); otherwise once, with
    # `match` empty. Arguments are Liquid templates over the event context,
    # cast to the tool's declared parameter types.
    class ToolHook
      ToolCall = Data.define(:name, :arguments)

      def initialize(rule, context, agent:, task: nil)
        @rule = rule
        @context = context
        @agent = agent
        @task = task
      end

      def call
        name = @rule.tool.fetch("name")
        matches.map { |match| invoke(name, match) }
      end

      private

      def matches
        pattern = @rule.conditions["body_pattern"]
        pattern ? Conditions.pattern_matches(pattern, @context) : [ nil ]
      end

      # A call that would wait for a human cannot run unattended from a hook.
      # The rendered call is checked whole, so a meta_tool wrapper is judged
      # by the tool it runs too.
      def approval_required?(name, arguments)
        ToolApprovalPolicy.required_for_call?(ToolCall.new(name: name, arguments: arguments), agent: @agent)
      end

      def invoke(name, match)
        arguments = render_arguments(name, match)
        return HookResult.skip(I18n.t("collavre.workflow.hooks.approval_required", tool: name)) if approval_required?(name, arguments)

        response = execute(name, arguments)
        return HookResult.error(response[:error].to_s) if response[:error]

        HookResult.allow({ "tool" => name, "arguments" => arguments, "result" => response[:result] }.as_json)
      rescue StandardError => e
        Rails.logger.error("[Workflow::ToolHook] rule_id=#{@rule.creative_id} tool=#{name} error=#{e.class.name}: #{e.message}")
        HookResult.error(e.message)
      end

      def execute(name, arguments)
        Creatives::AgentTurnHistory.call(@agent, workspace_user, @task) do
          ::Tools::MetaToolService.new.call(action: "run", tool_name: name, arguments: arguments)
        end
      end

      def workspace_user
        AiAgent::TaskWorkspaceUser.resolve(@task) if @task
      end

      def render_arguments(name, match)
        types = parameter_types(name)
        variables = @context.merge("match" => match.to_s)
        @rule.tool.fetch("arguments").to_h do |key, value|
          value = Liquid::Template.parse(value).render(variables).strip if value.is_a?(String)
          [ key, cast(value, types[key]) ]
        end
      end

      def cast(value, type)
        return value unless value.is_a?(String)

        case type
        when :integer then Integer(value, 10)
        when :number then Float(value)
        when :boolean then ActiveModel::Type::Boolean.new.cast(value)
        else value
        end
      end

      def parameter_types(name)
        service = ToolMeta.registry.find { |klass| klass.tool_metadata[:name] == name }
        return {} unless service

        ToolSchema::Builder.build(service)[:params].to_h { |param| [ param[:name].to_s, param[:type] ] }
      end
    end
  end
end
