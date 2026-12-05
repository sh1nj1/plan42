# frozen_string_literal: true

require "test_helper"

module Collavre
  module Orchestration
    module RelevanceScorers
      class JevTest < ActiveSupport::TestCase
        setup do
          @owner = users(:one)
          @creative = creatives(:tshirt)
          @comment = Comment.create!(creative: @creative, user: @owner, content: "Who can review this?")
          @first = users(:ai_bot)
          @second = User.create!(name: "Second", email: "second-#{SecureRandom.hex(4)}@ai.local", password: SecureRandom.hex(24),
                                 llm_vendor: "google", llm_model: "gemini-2.5-flash", created_by_id: @owner.id)
          @context = { "comment" => { "id" => @comment.id } }
        end

        test "is registered as :jev" do
          assert_equal Jev, RelevanceScorer.fetch(:jev)
        end

        test "scores each candidate with the judge's responder probability" do
          probabilities = { option(@first) => 0.2, option(@second) => 0.7, "none" => 0.1 }
          scorer = Jev.new(@context)

          scores = with_answer(choice: option(@second), confidence: 0.7, probabilities: probabilities) do
            scorer.score_all([ @first, @second ])
          end

          assert_equal({ @first => 0.2, @second => 0.7 }, scores)
          assert_equal @second.id, scorer.decision.responder_id
          assert scorer.decision.fresh
        end

        test "without probabilities the pick scores its confidence and the rest zero" do
          scores = with_answer(choice: option(@first), confidence: 0.8, probabilities: nil) do
            Jev.new(@context).score_all([ @first, @second ])
          end

          assert_equal({ @first => 0.8, @second => 0.0 }, scores)
        end

        test "score asks about a single agent" do
          score = with_answer(choice: option(@first), confidence: 0.6, probabilities: nil) { Jev.new(@context).score(@first) }

          assert_equal 0.6, score
        end

        test "a failed judge scores everyone zero and records the error" do
          scorer = Jev.new(@context)
          failing = Object.new
          failing.define_singleton_method(:judge) { |*, **| raise "boom" }

          scores = RoutingJudge.stub(:new, failing) { scorer.score_all([ @first ]) }

          assert_equal({ @first => 0.0 }, scores)
          assert scorer.decision.failed?
          assert_equal "RuntimeError: boom", scorer.decision.error
        end

        test "a cached decision is not fresh" do
          with_answer(choice: "none", confidence: 0.9, probabilities: nil) { Jev.new(@context).score_all([ @first ]) }
          scorer = Jev.new(@context)

          RoutingJudge.stub(:new, ->(**) { flunk "cached" }) { scorer.score_all([ @first ]) }

          assert_not scorer.decision.fresh
          assert_nil scorer.decision.responder_id
        end

        private

        def option(agent) = RoutingDecision.option_key(agent.id)

        def with_answer(choice:, confidence:, probabilities:, &block)
          responder = { "choice" => choice, "confidence" => confidence }
          responder["probabilities"] = probabilities if probabilities
          result = { "answers" => { "responder" => responder, "needs_agent_action" => { "probability" => 0.5 } } }
          judge = Object.new
          judge.define_singleton_method(:judge) { |*, **| result }
          RoutingJudge.stub(:new, judge, &block)
        end
      end
    end
  end
end
