# frozen_string_literal: true

require "test_helper"

module Collavre
  module Orchestration
    class RelevanceScorerTest < ActiveSupport::TestCase
      class FixedScorer < RelevanceScorer
        def score(agent)
          agent.id * 0.1
        end
      end

      setup do
        @original_registry = RelevanceScorer.instance_variable_get(:@registry)
      end

      teardown do
        RelevanceScorer.instance_variable_set(:@registry, @original_registry)
      end

      test "default is the heuristic scorer" do
        assert_equal RelevanceScorers::Heuristic, RelevanceScorer.default
        assert_equal RelevanceScorers::Heuristic, RelevanceScorer.fetch("heuristic")
      end

      test "register accepts a class and fetch returns it" do
        RelevanceScorer.register(:fixed, FixedScorer)

        assert_equal FixedScorer, RelevanceScorer.fetch(:fixed)
      end

      test "register accepts a class name and resolves it on fetch" do
        RelevanceScorer.register("fixed", "Collavre::Orchestration::RelevanceScorerTest::FixedScorer")

        assert_equal FixedScorer, RelevanceScorer.fetch(:fixed)
      end

      test "registering an existing key replaces it" do
        RelevanceScorer.register(:heuristic, FixedScorer)

        assert_equal FixedScorer, RelevanceScorer.default
      end

      test "fetch raises KeyError for an unknown scorer" do
        error = assert_raises(KeyError) { RelevanceScorer.fetch(:nope) }

        assert_match(/Unknown relevance scorer 'nope'/, error.message)
        assert_match(/heuristic/, error.message)
      end

      test "score must be implemented by subclasses" do
        assert_raises(NotImplementedError) { RelevanceScorer.new({}).score(users(:ai_bot)) }
      end

      test "score_all maps score over candidates in order" do
        agent = Struct.new(:id)
        first = agent.new(3)
        second = agent.new(1)

        scores = FixedScorer.new({}).score_all([ first, second ])

        assert_equal [ first, second ], scores.keys
        assert_in_delta 0.3, scores[first]
        assert_in_delta 0.1, scores[second]
      end
    end
  end
end
