# frozen_string_literal: true

module Collavre
  module Workflow
    class Rule < Data.define(:creative_id, :event_name, :conditions, :handler_type, :agent_ids, :emits, :tool, :directive)
      TOPIC_NAME_MAX_LENGTH = 255
      # pre_dispatch directives: stop the turn, ask before it, or add context.
      DIRECTIVE_TYPES = %w[block ask context].freeze
      HANDLER_TYPES = (%w[agent human none tool] + DIRECTIVE_TYPES).freeze
      # Hook events run every matching rule instead of routing the event to
      # one responder, so each takes only its own hook handlers.
      HOOK_HANDLER_TYPES = { "post_response" => %w[tool].freeze, "pre_dispatch" => DIRECTIVE_TYPES }.freeze
      HOOK_EVENTS = SystemEvents::Vocabulary::EVENTS.values.select(&:hook).map(&:name).freeze
      # Liquid templates over the event context, bounded before and after rendering.
      DIRECTIVE_LIMITS = { "reason" => 500, "content" => 4000 }.freeze
      # Options that shape a routed execution and mean nothing to a hook.
      ROUTING_OPTIONS = %w[emits topic_name topic_seed run].freeze
      TOOL_NAME = /\A[a-z][a-z0-9_]{0,63}\z/
      MAX_TOOL_ARGUMENTS = 20
      RUN_MODES = %w[once until_done].freeze
      TOPIC_SEEDS = %w[branch_main].freeze
      # Same bounds as `/keep --max --cooldown`.
      RUN_LIMITS = { "max" => 1..1000, "cooldown" => 0..3600 }.freeze
      CONDITION_TYPES = {
        "source" => ->(value) { value.is_a?(Array) && value.all?(String) },
        "author_agent" => ->(value) { value == true || value == false },
        "body_contains" => ->(value) { value.is_a?(Array) && value.all?(String) },
        "body_pattern" => ->(value) { Conditions.valid_pattern?(value) },
        "liquid" => ->(value) { value.is_a?(String) },
        "scope" => ->(value) { %w[direct subtree].include?(value) },
        "judge" => ->(value) { Judge.valid?(value) }
      }.freeze

      def initialize(creative_id:, event_name:, conditions:, handler_type:, agent_ids:, emits:, tool: nil, directive: nil) = super

      def self.parse(creative, diagnostics: [], validate_liquid: false)
        rule, errors = Parser.new(creative, diagnostics).parse
        if validate_liquid && rule && !Conditions.valid_liquid?(rule.conditions["liquid"])
          diagnostics << :invalid_liquid
          return [ nil, errors + [ error(:invalid_liquid) ] ]
        end

        [ rule, errors ]
      rescue StandardError
        diagnostics << :invalid_structure
        [ nil, [ error(:invalid_structure) ] ]
      end

      def self.from(creative)
        diagnostics = []
        rule, = parse(creative, diagnostics: diagnostics)
        Rails.logger.warn("[Workflow::Rule] Creative #{creative_id_for_log(creative)}: #{diagnostics.uniq.join(', ')}") if diagnostics.any?
        rule
      rescue StandardError
        Rails.logger.warn("[Workflow::Rule] Creative #{creative_id_for_log(creative)}: invalid_structure")
        nil
      end

      def self.error(key, **options)
        I18n.t("collavre.workflow.rule.errors.#{key}", **options)
      end

      def self.creative_id_for_log(creative)
        creative&.id
      rescue StandardError
        "unknown"
      end
      private_class_method :creative_id_for_log

      def responder?
        handler_type == "agent"
      end

      def hook?
        SystemEvents::Vocabulary.hook?(event_name)
      end

      # A responder rule with no agent_ids lets ordinary routing pick who answers.
      def auto?
        responder? && agent_ids.empty?
      end

      class Parser
        def initialize(creative, diagnostics)
          @creative = creative
          @diagnostics = diagnostics
          @errors = []
        end

        def parse
          return invalid unless data.is_a?(Hash)
          return [ nil, [] ] unless data["kind"] == "workflow_rule"
          return invalid unless payload.is_a?(Hash)

          parse_fields
          return [ nil, @errors ] if fatal?

          [ build_rule, @errors ]
        end

        private

        def data
          @data ||= @creative&.data
        end

        def payload
          @payload ||= data["workflow_rule"]
        end

        def parse_fields
          parse_event
          parse_handler
          parse_conditions
          parse_emits
          parse_topic_name
          parse_topic_seed
          parse_run
          parse_hook_compatibility
        end

        # Hook events take hook handlers and nothing that shapes a routed
        # execution; routed events never take a hook handler. A judge asks a
        # model, so it only runs where the caller is already asynchronous.
        def parse_hook_compatibility
          return if fatal?

          hook_event = HOOK_EVENTS.include?(@event_name)
          if (mismatch = hook_handler_mismatch)
            add_fatal(mismatch)
          elsif hook_event && ROUTING_OPTIONS.any? { |key| payload.key?(key) }
            add_fatal(:hook_routing_options)
          elsif !hook_event && @conditions.key?("judge")
            add_fatal(:judge_requires_hook)
          end
        end

        # pre_dispatch takes only directives and directives only pre_dispatch;
        # every other hook event takes its own handlers, routed events none.
        def hook_handler_mismatch
          allowed = HOOK_HANDLER_TYPES.fetch(@event_name, [])
          hook_handler = HOOK_HANDLER_TYPES.values.flatten.include?(@handler_type)
          return if allowed.include?(@handler_type) || (allowed.empty? && !hook_handler)

          directive = allowed == DIRECTIVE_TYPES || DIRECTIVE_TYPES.include?(@handler_type)
          directive ? :pre_dispatch_handler_mismatch : :hook_handler_mismatch
        end

        def parse_topic_seed
          return unless payload.key?("topic_seed")

          add_fatal(:invalid_structure) unless TOPIC_SEEDS.include?(payload["topic_seed"])
        end

        # run: { mode: once|until_done, max:, cooldown: } within RUN_LIMITS.
        def parse_run
          return unless payload.key?("run")

          run = payload["run"]
          return add_fatal(:invalid_structure) unless run.is_a?(Hash) && RUN_MODES.include?(run.fetch("mode", "once"))

          add_fatal(:invalid_structure) unless RUN_LIMITS.all? { |key, range| !run.key?(key) || (run[key].is_a?(Integer) && range.cover?(run[key])) }
          # A rule settles on its first reply, so an until_done loop would emit
          # its next step before the loop finishes.
          add_fatal(:until_done_emits) if run["mode"] == "until_done" && payload.key?("emits")
        end

        def parse_topic_name
          return unless payload.key?("topic_name")
          name = payload["topic_name"]
          return add_fatal(:invalid_structure) unless name.is_a?(String)

          limit = Topic.columns_hash.fetch("name").limit || TOPIC_NAME_MAX_LENGTH
          add_fatal(:topic_name_too_long, count: limit) if name.strip.length > limit
        end

        def parse_event
          @event_name = payload["on"]
          if @event_name.blank?
            add_fatal(:missing_on)
          elsif !SystemEvents::Vocabulary.known?(@event_name)
            add_fatal(:unknown_event, event: @event_name)
          end
        end

        def parse_handler
          handler = payload["handler"]
          return add_fatal(:unknown_handler) unless handler.is_a?(Hash)

          @handler_type = handler["type"]
          return add_fatal(:unknown_handler) unless HANDLER_TYPES.include?(@handler_type)

          @agent_ids = handler.fetch("agent_ids", [])
          add_fatal(:invalid_structure) unless valid_agent_ids?
          parse_tool(handler) if @handler_type == "tool"
          parse_directive(handler) if DIRECTIVE_TYPES.include?(@handler_type)
        end

        # handler: { type: block|ask, reason: "..." } or
        #          { type: context, content: "...", reason: "..." }
        def parse_directive(handler)
          directive = handler.slice(*DIRECTIVE_LIMITS.keys)
          return add_fatal(:directive_reason_invalid, count: DIRECTIVE_LIMITS["reason"]) unless valid_directive_text?(directive, "reason")

          context = @handler_type == "context"
          return add_fatal(:directive_content_forbidden) if !context && directive.key?("content")
          return add_fatal(:context_content_missing) if context && directive["content"].blank?
          return add_fatal(:context_content_invalid, count: DIRECTIVE_LIMITS["content"]) unless valid_directive_text?(directive, "content")

          @directive = immutable_copy(directive) if directive.any?
        end

        def valid_directive_text?(directive, key)
          value = directive[key]
          !directive.key?(key) || (value.is_a?(String) && value.length <= DIRECTIVE_LIMITS[key] &&
            Conditions.valid_liquid_template?(value))
        end

        # handler: { type: tool, name: "pr_monitor", arguments: { pr_url: "{{ match }}" } }
        # String arguments are Liquid templates rendered against the event.
        def parse_tool(handler)
          name = handler["name"]
          arguments = handler.fetch("arguments", {})
          return add_fatal(:missing_tool) unless name.is_a?(String) && name.match?(TOOL_NAME)
          return add_fatal(:invalid_structure) unless valid_tool_arguments?(arguments)

          @tool = immutable_copy({ "name" => name, "arguments" => arguments })
        end

        def valid_tool_arguments?(arguments)
          arguments.is_a?(Hash) && arguments.size <= MAX_TOOL_ARGUMENTS &&
            arguments.all? do |key, value|
              key.is_a?(String) && key.match?(TOOL_NAME) &&
                (value.is_a?(Integer) || value == true || value == false ||
                  (value.is_a?(String) && Conditions.valid_liquid_template?(value)))
            end
        end

        def valid_agent_ids?
          @agent_ids.is_a?(Array) && @agent_ids.all? { |id| id.is_a?(Integer) && id.positive? }
        end

        def parse_conditions
          source = payload.fetch("when", {})
          return add_fatal(:invalid_structure) unless source.is_a?(Hash)

          @conditions = source.each_with_object({}) do |(key, value), known|
            if !Conditions::KEYS.include?(key)
              add_error(:unknown_condition, condition: key)
            elsif !CONDITION_TYPES.fetch(key).call(value)
              add_fatal(:invalid_structure)
            else
              known[key] = immutable_copy(value)
            end
          end.freeze
        end

        def parse_emits
          return @emits = nil unless payload.key?("emits")

          source = payload["emits"]
          return add_fatal(:invalid_structure) unless source.is_a?(String)

          @emits = immutable_copy(source)
          return add_error(:unknown_emit, event: source) unless SystemEvents::Vocabulary.known?(source)

          # A hook event is never dispatched, so a rule cannot emit one.
          add_fatal(:hook_emit, event: source) if SystemEvents::Vocabulary.hook?(source)
        end

        def build_rule
          Rule.new(
            creative_id: @creative.id,
            event_name: immutable_copy(@event_name),
            conditions: @conditions,
            handler_type: immutable_copy(@handler_type),
            agent_ids: immutable_copy(@agent_ids),
            emits: @emits,
            tool: @tool,
            directive: @directive
          )
        end

        def immutable_copy(value)
          case value
          when Array then value.map { |item| immutable_copy(item) }.freeze
          when Hash then value.to_h { |key, item| [ immutable_copy(key), immutable_copy(item) ] }.freeze
          else value.frozen? ? value : value.dup.freeze
          end
        end

        def invalid
          add_fatal(:invalid_structure)
          [ nil, @errors ]
        end

        def add_fatal(key, **options)
          @fatal = true
          add_error(key, **options)
        end

        def add_error(key, **options)
          @diagnostics << key
          @errors << Rule.error(key, **options)
        end

        def fatal?
          @fatal == true
        end
      end
      private_constant :Parser, :CONDITION_TYPES
    end
  end
end
