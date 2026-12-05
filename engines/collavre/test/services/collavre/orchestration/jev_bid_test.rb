# frozen_string_literal: true

require "test_helper"

module Collavre
  module Orchestration
    class JevBidTest < ActiveSupport::TestCase
      # Stands in for RoutingJudge: records each call and answers from a block.
      class FakeJudge
        attr_reader :calls

        def initialize(&answer)
          @answer = answer
          @calls = []
        end

        def judge(input, options:, categories: [])
          @calls << { input: input, options: options, categories: categories }
          result = @answer.call(options)
          raise result if result.is_a?(Exception)

          result
        end
      end

      # Every candidate scores the same, so the candidates' order decides.
      class FlatScorer < RelevanceScorer
        def score(_agent) = 0.0
      end

      setup do
        @owner = users(:one)
        @creative = creatives(:tshirt)
        @topic = Topic.create!(name: "Routing", creative: @creative, user: @owner)
        @comment = Comment.create!(creative: @creative, topic: @topic, user: @owner, content: "Please draft the launch plan")
        @writer = create_agent("Writer", llm_model: "gemini-2.5-pro", tools: [ "creative_create_service" ])
        @helper = create_agent("Helper", llm_model: "gemini-2.5-flash")
        @offline = create_agent("Offline", online: false)
        OrchestratorPolicy.create!(policy_type: "arbitration", config: { "strategy" => "jev_bid" })
      end

      test "a confident pick is assigned and the decision is logged" do
        judge = fake_judge { |options| answer(options, choice: key(@writer), confidence: 0.95) }

        selected = run_arbiter(judge, [ @helper, @writer, @offline ])

        assert_equal [ @writer ], selected
        call = judge.calls.sole
        assert_equal [ key(@helper), key(@writer) ], call[:options].keys
        assert_equal @writer.name, call[:options][key(@writer)]["name"]
        assert_equal [ "creative" ], call[:categories]
        assert_equal "Please draft the launch plan", call[:input].dig("message", "text")

        log = routing_logs.sole
        assert_equal @comment.id, log.comment_id
        assert_equal @creative.id, log.creative_id
        assert_nil log.user_id
        assert_equal "jev_bid", log.log["strategy"]
        assert_equal [ @helper.id, @writer.id ], log.log["candidates"]
        assert_equal({ @offline.id.to_s => "offline" }, log.log["rejections"])
        assert_equal key(@writer), log.log.dig("jev", "choice")
        assert_equal 0.95, log.log.dig("jev", "responder_confidence")
        assert_equal 0.9, log.log.dig("jev", "needs_agent_action")
        assert_equal "light", log.log.dig("jev", "difficulty")
        assert_equal 1, log.log.dig("jev", "urgency")
        assert_kind_of Integer, log.log["latency_ms"]
        assert_equal [ "assigned", "jev_pick", [ @writer.id ] ], log.log.values_at("outcome", "reason", "selected")
      end

      test "a confident none keeps every agent silent" do
        judge = fake_judge { |options| answer(options, choice: "none", confidence: 0.97) }

        assert_equal [], run_arbiter(judge, [ @helper, @writer ])
        assert_equal [ "silent", "jev_none", "none" ], routing_logs.sole.log.values_at("outcome", "reason").push(routing_logs.sole.log.dig("jev", "choice"))
      end

      test "low confidence keeps every agent silent" do
        judge = fake_judge { |options| answer(options, choice: key(@writer), confidence: 0.3) }

        assert_equal [], run_arbiter(judge, [ @helper, @writer ])
        assert_equal %w[silent low_confidence], routing_logs.sole.log.values_at("outcome", "reason")
      end

      test "medium confidence falls back to the heuristic bid, cheapest capable tier first" do
        judge = fake_judge { |options| answer(options, choice: key(@writer), confidence: 0.7, difficulty: 1) }

        selected = RelevanceScorer.stub(:default, FlatScorer) { run_arbiter(judge, [ @writer, @helper ]) }

        # The flash (light) model cannot cover "standard", so the pro (deep) one leads.
        assert_equal [ @writer ], selected
        assert_equal [ "fallback_heuristic", "medium_confidence", [ @writer.id ] ],
                     routing_logs.sole.log.values_at("outcome", "reason", "selected")
      end

      test "an easy request falls back to the lowest tier that covers it" do
        judge = fake_judge { |options| answer(options, choice: key(@writer), confidence: 0.7, difficulty: 0) }

        selected = RelevanceScorer.stub(:default, FlatScorer) { run_arbiter(judge, [ @writer, @helper ]) }

        assert_equal [ @helper ], selected
      end

      test "a confident pick lacking the required capability falls back among capable agents" do
        judge = fake_judge { |options| answer(options, choice: key(@helper), confidence: 0.95, capability: "creative") }

        selected = RelevanceScorer.stub(:default, FlatScorer) { run_arbiter(judge, [ @helper, @writer ]) }

        assert_equal [ @writer ], selected
        assert_equal %w[fallback_heuristic pick_lacks_capability], routing_logs.sole.log.values_at("outcome", "reason")
        assert_equal "creative", routing_logs.sole.log.dig("jev", "required_capability")
      end

      test "a capability cut from the prompt snapshot still counts as held" do
        # Custom and uncategorized tools fill the prompt's category cap, so the
        # single "source" tool (last by key among the ties) is cut from it.
        McpTool.insert!({ creative_id: @creative.id, name: "my_custom_tool", source_code: "class Foo; end" })
        @writer.update!(tools: %w[
          creative_retrieval_service creative_update_service creative_create_service
          topic_list topic_create keep shell_exec my_custom_tool cron_list preview_attach
          approval_request github_pr_diff collavre_source_read
        ])
        shown = AgentProfile.for(@writer).capabilities.map { |c| c[:category].to_s }
        assert_not_includes shown, "source"
        judge = fake_judge { |options| answer(options, choice: key(@writer), confidence: 0.95, capability: "source") }

        selected = RelevanceScorer.stub(:default, FlatScorer) { run_arbiter(judge, [ @helper, @writer ]) }

        assert_equal [ @writer ], selected
        assert_equal %w[assigned jev_pick], routing_logs.sole.log.values_at("outcome", "reason")
      end

      test "a confident pick with the required capability is assigned" do
        judge = fake_judge { |options| answer(options, choice: key(@writer), confidence: 0.95, capability: "creative") }

        assert_equal [ @writer ], run_arbiter(judge, [ @helper, @writer ])
      end

      test "an answer without confidence falls back to the heuristic bid" do
        judge = fake_judge { |options| answer(options, choice: key(@writer), confidence: nil) }

        selected = RelevanceScorer.stub(:default, FlatScorer) { run_arbiter(judge, [ @helper, @writer ]) }

        assert_equal [ @helper ], selected
        assert_equal %w[fallback_heuristic no_confidence], routing_logs.sole.log.values_at("outcome", "reason")
      end

      test "a judge failure fails open to the heuristic bid" do
        judge = fake_judge { |_options| Faraday::TimeoutError.new("timed out") }

        selected = RelevanceScorer.stub(:default, FlatScorer) { run_arbiter(judge, [ @helper, @writer ]) }

        assert_equal [ @helper ], selected
        log = routing_logs.sole.log
        assert_equal "fail_open", log["outcome"]
        assert_match(/Faraday::TimeoutError: timed out/, log["reason"])
        assert_nil log.dig("jev", "choice")
      end

      test "missing Typesafe credentials fail open" do
        selected = IntegrationSettings::Resolver.stub(:get, nil) do
          RelevanceScorer.stub(:default, FlatScorer) { Arbiter.new(context).select([ @helper, @writer ]) }
        end

        assert_equal [ @helper ], selected
        assert_match(/MissingCredentialsError/, routing_logs.sole.log["reason"])
      end

      test "the judge is asked once per comment and candidate set" do
        judge = fake_judge { |options| answer(options, choice: key(@writer), confidence: 0.95) }

        2.times { assert_equal [ @writer ], run_arbiter(judge, [ @helper, @writer ]) }
        assert_equal 1, judge.calls.size
        assert_equal 1, routing_logs.count

        run_arbiter(judge, [ @writer ])
        assert_equal 2, judge.calls.size
      end

      test "no judge call when every candidate is filtered out" do
        judge = fake_judge { |_options| flunk "no judge call expected" }

        assert_equal [], run_arbiter(judge, [ @offline ])
        assert_empty routing_logs
      end

      test "an event without a comment uses the heuristic bid and logs nothing" do
        judge = fake_judge { |_options| flunk "no judge call expected" }

        selected = RoutingJudge.stub(:new, judge) do
          RelevanceScorer.stub(:default, FlatScorer) { Arbiter.new(context.except("comment")).select([ @helper, @writer ]) }
        end

        assert_equal [ @helper ], selected
        assert_empty routing_logs
      end

      test "a log write failure does not change the routing" do
        judge = fake_judge { |options| answer(options, choice: key(@writer), confidence: 0.95) }

        selected = ActivityLog.stub(:create!, ->(**) { raise ActiveRecord::RecordInvalid }) do
          run_arbiter(judge, [ @helper, @writer ])
        end

        assert_equal [ @writer ], selected
      end

      test "a creative-scoped policy turns jev_bid on for that creative only" do
        OrchestratorPolicy.delete_all
        OrchestratorPolicy.create!(policy_type: "arbitration", config: { "strategy" => "all" })
        OrchestratorPolicy.create!(policy_type: "arbitration", scope_type: "Creative", scope_id: @creative.id,
                                   config: { "strategy" => "jev_bid" })
        other = Creative.create!(user: @owner, description: "Elsewhere")

        assert_equal "jev_bid", PolicyResolver.new(context).arbitration_strategy
        assert_equal "all", PolicyResolver.new(context.merge("creative" => { "id" => other.id })).arbitration_strategy

        judge = fake_judge { |options| answer(options, choice: key(@writer), confidence: 0.95) }
        assert_equal [ @writer ], run_arbiter(judge, [ @helper, @writer ])
      end

      private

      def context
        { "comment" => { "id" => @comment.id, "content" => @comment.content, "user_id" => @owner.id },
          "creative" => { "id" => @creative.id }, "topic" => { "id" => @topic.id } }
      end

      def run_arbiter(judge, candidates)
        RoutingJudge.stub(:new, judge) { Arbiter.new(context).select(candidates) }
      end

      def fake_judge(&block)
        FakeJudge.new(&block)
      end

      def answer(options, choice:, confidence:, difficulty: 0, capability: "none")
        responder = { "choice" => choice }
        unless confidence.nil?
          responder["confidence"] = confidence
          responder["probabilities"] = options.keys.index_with { |k| k == choice ? confidence : 0.0 }.merge("none" => 0.01)
        end
        { "answers" => {
          "needs_agent_action" => { "probability" => 0.9 }, "responder" => responder,
          "required_capability" => { "choice" => capability }, "difficulty" => { "score" => difficulty },
          "urgency" => { "score" => 1 }
        }, "reason" => "", "source" => "judge" }
      end

      def key(agent) = RoutingDecision.option_key(agent.id)

      def routing_logs
        ActivityLog.where(activity: JevBid::ACTIVITY)
      end

      def create_agent(name, llm_model: "gemini-2.5-flash", tools: [], online: true)
        agent = User.create!(name: name, email: "#{name.downcase}-#{SecureRandom.hex(4)}@ai.local", password: SecureRandom.hex(24),
                             system_prompt: "#{name} agent", created_by_id: @owner.id, llm_vendor: "google",
                             llm_model: llm_model, tools: tools)
        if online
          agent.update_columns(endpoint_health_status: User.endpoint_health_statuses[:online],
                               endpoint_health_checked_at: Time.current)
        end
        agent
      end
    end
  end
end
