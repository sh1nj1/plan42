# frozen_string_literal: true

require "test_helper"

module Collavre
  module Workflow
    class RuleTest < ActiveSupport::TestCase
      test "parses a workflow rule into an immutable value" do
        creative = creative_with({
          "on" => "comment_created",
          "when" => { "source" => [ "cron" ], "author_agent" => true },
          "handler" => { "type" => "agent", "agent_ids" => [ 17, 23 ] },
          "emits" => "comment_created"
        })

        rule, errors = Rule.parse(creative)

        assert_empty errors
        assert_equal Rule.new(
          creative_id: 42,
          event_name: "comment_created",
          conditions: { "source" => [ "cron" ], "author_agent" => true },
          handler_type: "agent",
          agent_ids: [ 17, 23 ],
          emits: "comment_created"
        ), rule
        assert rule.responder?
        assert rule.event_name.frozen?
        assert rule.conditions.frozen?
        assert rule.conditions["source"].frozen?
        assert rule.handler_type.frozen?
        assert rule.agent_ids.frozen?
        assert rule.emits.frozen?
        assert_equal %w[agent human none tool block ask context], Rule::HANDLER_TYPES
      end

      test "returns nil without errors for a creative that is not a rule" do
        rule, errors = Rule.parse(creative_with({}, kind: "note"))

        assert_nil rule
        assert_empty errors
      end

      test "topic name must be a string when present" do
        [ nil, 42, [], {} ].each do |name|
          rule, errors = Rule.parse(creative_with("on" => "comment_created", "handler" => { "type" => "human" }, "topic_name" => name))
          assert_nil rule
          assert_equal [ I18n.t("collavre.workflow.rule.errors.invalid_structure") ], errors
        end
        [ "", "Main", "Analysis" ].each do |name|
          rule, errors = Rule.parse(creative_with("on" => "comment_created", "handler" => { "type" => "human" }, "topic_name" => name))
          assert rule
          assert_empty errors
        end
      end

      test "missing event is fatal" do
        rule, errors = Rule.parse(creative_with("handler" => { "type" => "human" }))

        assert_nil rule
        assert_equal [ I18n.t("collavre.workflow.rule.errors.missing_on") ], errors
      end

      test "unknown event is fatal" do
        rule, errors = Rule.parse(creative_with(
          "on" => "future_event", "handler" => { "type" => "human" }
        ))

        assert_nil rule
        assert_equal [ I18n.t("collavre.workflow.rule.errors.unknown_event", event: "future_event") ], errors
      end

      test "missing or unsupported handler is fatal" do
        [ nil, {}, { "type" => "robot" } ].each do |handler|
          rule, errors = Rule.parse(creative_with("on" => "comment_created", "handler" => handler))

          assert_nil rule
          assert_equal [ I18n.t("collavre.workflow.rule.errors.unknown_handler") ], errors
        end
      end

      test "agent handler without agent IDs is a valid auto responder" do
        [ {}, { "agent_ids" => [] } ].each do |attributes|
          rule, errors = Rule.parse(creative_with(
            "on" => "comment_created",
            "handler" => { "type" => "agent" }.merge(attributes)
          ))

          assert_empty errors
          assert_equal [], rule.agent_ids
          assert rule.responder?
          assert rule.auto?
        end
      end

      test "only agent handlers without agent IDs are auto" do
        explicit, = Rule.parse(creative_with(
          "on" => "comment_created", "handler" => { "type" => "agent", "agent_ids" => [ 17 ] }
        ))
        silent, = Rule.parse(creative_with("on" => "comment_created", "handler" => { "type" => "none" }))

        assert_not explicit.auto?
        assert_not silent.auto?
      end

      test "agent handler IDs must be positive integers" do
        [ nil, [ "17" ], [ 17, nil ] ].each do |agent_ids|
          rule, errors = Rule.parse(creative_with(
            "on" => "comment_created",
            "handler" => { "type" => "agent", "agent_ids" => agent_ids }
          ))

          assert_nil rule
          assert_equal [ I18n.t("collavre.workflow.rule.errors.invalid_structure") ], errors
        end
      end

      test "valid agent IDs do not require an existing user" do
        finder = ->(*) { flunk "Rule parsing must not query users" }

        User.stub(:where, finder) do
          rule, errors = Rule.parse(creative_with(
            "on" => "comment_created",
            "handler" => { "type" => "agent", "agent_ids" => [ 999_999 ] }
          ))

          assert_empty errors
          assert_equal [ 999_999 ], rule.agent_ids
        end
      end

      test "unknown emitted events are advisory" do
        rule, errors = Rule.parse(creative_with(
          "on" => "comment_created",
          "handler" => { "type" => "none" },
          "emits" => "future_event"
        ))

        assert_equal "future_event", rule.emits
        assert_equal [ I18n.t("collavre.workflow.rule.errors.unknown_emit", event: "future_event") ], errors
      end

      test "emits is optional and absent emits remains nil" do
        rule, errors = Rule.parse(creative_with(
          "on" => "comment_created", "handler" => { "type" => "none" }
        ))

        assert_empty errors
        assert_nil rule.emits
      end

      test "human and none handlers reject malformed provided agent ID lists" do
        %w[human none].product([ "17", [ "17" ], [ 17, nil ] ]).each do |type, agent_ids|
          rule, errors = Rule.parse(creative_with(
            "on" => "comment_created",
            "handler" => { "type" => type, "agent_ids" => agent_ids }
          ))

          assert_nil rule
          assert_not_empty errors
        end
      end

      test "unknown conditions are advisory and ignored without mutating source data" do
        creative = creative_with({
          "on" => "comment_created",
          "when" => { "source" => [ "cron" ], "future_predicate" => { "x" => 1 } },
          "handler" => { "type" => "human" }
        })
        original_data = Marshal.load(Marshal.dump(creative.data))

        rule, errors = Rule.parse(creative)

        assert_equal({ "source" => [ "cron" ] }, rule.conditions)
        assert_equal [
          I18n.t("collavre.workflow.rule.errors.unknown_condition", condition: "future_predicate")
        ], errors
        assert_equal original_data, creative.data
      end

      test "malformed containers and known predicate values are fatal without raising" do
        invalid_payloads = [
          nil,
          [],
          { "on" => "comment_created", "handler" => [], "when" => {} },
          { "on" => "comment_created", "handler" => { "type" => "human" }, "when" => [] },
          { "on" => "comment_created", "handler" => { "type" => "human" }, "emits" => [ "event" ] },
          rule_payload("when" => { "source" => "cron" }),
          rule_payload("when" => { "author_agent" => "yes" }),
          rule_payload("when" => { "body_contains" => [ 3 ] }),
          rule_payload("when" => { "liquid" => false })
        ]
        creatives = [ OpenStruct.new(id: 42, data: nil), OpenStruct.new(id: 42, data: []) ]
        creatives.concat(invalid_payloads.map { |payload| raw_creative(payload) })

        creatives.each do |creative|
          rule, errors = Rule.parse(creative)

          assert_nil rule
          assert_not_empty errors
        end
      end

      test "run, topic_seed and scope settings are validated" do
        valid = [
          { "run" => { "mode" => "until_done", "max" => 1000, "cooldown" => 0 } },
          { "run" => { "mode" => "once" } },
          { "run" => {} },
          { "topic_seed" => "branch_main" },
          { "when" => { "scope" => "direct" } },
          { "when" => { "scope" => "subtree" } }
        ]
        invalid = [
          { "run" => "until_done" },
          { "run" => { "mode" => "forever" } },
          { "run" => { "mode" => "until_done", "max" => 0 } },
          { "run" => { "max" => 1001 } },
          { "run" => { "max" => "10" } },
          { "run" => { "cooldown" => -1 } },
          { "run" => { "cooldown" => 3601 } },
          { "topic_seed" => "copy_all" },
          { "topic_seed" => nil },
          { "when" => { "scope" => "children" } }
        ]

        valid.each { |extra| assert Rule.parse(raw_creative(rule_payload(extra))).first, extra.inspect }
        invalid.each do |extra|
          rule, errors = Rule.parse(raw_creative(rule_payload(extra)))
          assert_nil rule, extra.inspect
          assert_equal [ I18n.t("collavre.workflow.rule.errors.invalid_structure") ], errors
        end
      end

      test "until_done rules cannot emit a next step" do
        payload = rule_payload("handler" => { "type" => "agent" }, "emits" => "workflow_step_completed",
          "run" => { "mode" => "until_done" })
        rule, errors = Rule.parse(raw_creative(payload))

        assert_nil rule
        assert_equal [ I18n.t("collavre.workflow.rule.errors.until_done_emits") ], errors
        assert Rule.parse(raw_creative(payload.merge("run" => { "mode" => "once" }))).first
      end

      %i[en ko].each do |locale|
        test "from logs stable fatal diagnostics without workflow values in #{locale}" do
          I18n.with_locale(locale) do
            event = "customer@example.com\nforged log entry"
            creative = creative_with(rule_payload("on" => event))
            rule, errors = Rule.parse(creative)

            assert_nil rule
            assert_equal [ Rule.error(:unknown_event, event: event) ], errors
            assert_includes errors.first, event
            warnings = []
            Rails.logger.stub(:warn, ->(message) { warnings << message }) do
              assert_nil Rule.from(creative)
            end

            assert_equal [ "[Workflow::Rule] Creative 42: unknown_event" ], warnings
          end
        end

        test "from logs stable advisory diagnostics without workflow values in #{locale}" do
          I18n.with_locale(locale) do
            condition = "private-condition@example.com\nforged condition"
            event = "private-event@example.com\nforged event"
            creative = creative_with(rule_payload("when" => { condition => true }, "emits" => event))
            rule, errors = Rule.parse(creative)

            assert_equal event, rule.emits
            assert_empty rule.conditions
            assert_equal [ Rule.error(:unknown_condition, condition: condition),
                           Rule.error(:unknown_emit, event: event) ], errors
            assert_includes errors.first, condition
            assert_includes errors.last, event
            warnings = []
            Rails.logger.stub(:warn, ->(message) { warnings << message }) do
              assert_equal rule, Rule.from(creative)
            end

            assert_equal [ "[Workflow::Rule] Creative 42: unknown_condition, unknown_emit" ], warnings
          end
        end
      end

      test "editor validation rejects Liquid syntax with stable diagnostics and preserves advisory data" do
        expression = "{% private_customer_tag %}"
        creative = creative_with(rule_payload(
          "when" => { "liquid" => expression, "future_condition" => true }, "emits" => "future_event"
        ))
        original = creative.data.deep_dup
        diagnostics = []
        logs = []
        Rails.logger.stub(:error, ->(message) { logs << message }) do
          rule, errors = Rule.parse(creative, diagnostics: diagnostics, validate_liquid: true)
          assert_nil rule
          assert_equal [ Rule.error(:unknown_condition, condition: "future_condition"),
                         Rule.error(:unknown_emit, event: "future_event"), Rule.error(:invalid_liquid) ], errors
          refute_includes errors.join, expression
        end
        assert_equal [ :unknown_condition, :unknown_emit, :invalid_liquid ], diagnostics
        assert_equal original, creative.data
        assert_empty logs
      end

      test "routing parses rule structure without parsing Liquid before cheap predicates" do
        creative = creative_with(rule_payload("when" => { "source" => [ "cron" ], "liquid" => "{% if" }))
        Liquid::Template.stub(:parse, ->(*) { flunk "Routing must evaluate cheap conditions before parsing Liquid" }) do
          rule = Rule.from(creative)
          assert_instance_of Rule, rule
          refute Conditions.match?(rule.conditions, {})
        end
      end

      test "editor Liquid validation parses but never renders customer templates" do
        template = Liquid::Template.parse("{% if true %}true{% endif %}", error_mode: :strict)
        template.stub(:render, ->(*) { flunk "Validation must not render Liquid" }) do
          Liquid::Template.stub(:parse, template) do
            rule, errors = Rule.parse(creative_with(rule_payload("when" => { "liquid" => "true" })),
                                     validate_liquid: true)
            assert_instance_of Rule, rule
            assert_empty errors
          end
        end
      end

      test "from is silent for valid rules and ordinary creatives" do
        warnings = []
        Rails.logger.stub(:warn, ->(message) { warnings << message }) do
          assert_instance_of Rule, Rule.from(creative_with(rule_payload({})))
          assert_nil Rule.from(creative_with({}, kind: "note"))
        end

        assert_empty warnings
      end

      test "from logs parser errors and never raises for malformed data" do
        warnings = []

        Rails.logger.stub(:warn, ->(message) { warnings << message }) do
          assert_nil Rule.from(OpenStruct.new(id: 42, data: "bad"))
        end

        assert_equal 1, warnings.size
        assert_equal "[Workflow::Rule] Creative 42: invalid_structure", warnings.first
      end

      test "parse absorbs unexpected malformed accessors" do
        creative = Object.new
        creative.define_singleton_method(:data) { raise TypeError, "malformed JSON" }

        rule, errors = Rule.parse(creative)

        assert_nil rule
        assert_equal [ I18n.t("collavre.workflow.rule.errors.invalid_structure") ], errors

        warnings = []
        Rails.logger.stub(:warn, ->(message) { warnings << message }) do
          assert_nil Rule.from(creative)
        end
        assert_equal [ "[Workflow::Rule] Creative unknown: invalid_structure" ], warnings
      end

      test "from skips unexpected parser failures with a warning" do
        warnings = []
        creative = creative_with(rule_payload({}))

        Rails.logger.stub(:warn, ->(message) { warnings << message }) do
          Rule.stub(:parse, ->(*) { raise TypeError, "customer@example.com\nforged parser failure" }) do
            assert_nil Rule.from(creative)
          end
        end

        assert_equal [ "[Workflow::Rule] Creative 42: invalid_structure" ], warnings
      end

      test "human and none handlers are not responders" do
        %w[human none].each do |type|
          rule = Rule.from(creative_with(
            "on" => "comment_created", "handler" => { "type" => type }
          ))

          refute rule.responder?
        end
      end

      test "localized errors are available in English and Korean" do
        %i[en ko].each do |locale|
          I18n.with_locale(locale) do
            _rule, errors = Rule.parse(creative_with("handler" => { "type" => "human" }))

            assert_equal I18n.t("collavre.workflow.rule.errors.missing_on"), errors.first
            refute_match(/translation missing/i, errors.first)
          end
        end
      end

      private

      def creative_with(payload = nil, kind: "workflow_rule", **fields)
        payload ||= fields
        OpenStruct.new(id: 42, data: { "kind" => kind, "workflow_rule" => payload })
      end

      def raw_creative(payload)
        OpenStruct.new(id: 42, data: { "kind" => "workflow_rule", "workflow_rule" => payload })
      end

      def rule_payload(overrides)
        {
          "on" => "comment_created",
          "handler" => { "type" => "human" }
        }.merge(overrides)
      end
    end
  end
end
