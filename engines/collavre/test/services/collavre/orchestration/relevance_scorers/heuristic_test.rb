# frozen_string_literal: true

require "test_helper"

module Collavre
  module Orchestration
    module RelevanceScorers
      class HeuristicTest < ActiveSupport::TestCase
        Agent = Struct.new(:id, :name, :system_prompt, :ai_agent, keyword_init: true)
        Profile = Struct.new(:system_prompt, :description, keyword_init: true)

        setup do
          @creative = creatives(:tshirt)
          @topic = Topic.create!(name: "Scoring Topic", creative: @creative, user: users(:one))
          @context = { "topic" => { "id" => @topic.id } }
        end

        def scorer(content, context: @context)
          Heuristic.new(context.merge("comment" => { "content" => content }))
        end

        def clear_participation(agent)
          Rails.cache.delete("orchestrator:participation:topic:#{@topic.id}:agent:#{agent.id}")
        end

        test "blank message scores zero" do
          agent = Agent.new(id: 1, name: "Ruby Expert")

          assert_equal 0.0, Heuristic.new(@context).score(agent)
          assert_equal 0.0, scorer("   ").score(agent)
        end

        test "message text falls back to comment body and message content" do
          agent = Agent.new(id: -1, name: "Ruby Expert")

          body = Heuristic.new({ "comment" => { "body" => "ruby please" } })
          message = Heuristic.new({ "message" => { "content" => "ruby please" } })

          assert_operator body.score(agent), :>, 0.0
          assert_operator message.score(agent), :>, 0.0
        end

        test "keyword score weights message coverage and expertise density" do
          agent = Agent.new(id: -1, name: "Ruby Expert", system_prompt: "Rails backend")

          # message words: ruby, rails, migration -> common: ruby, rails
          # coverage 2/3, density 2/4 -> (2/3 * 0.7 + 0.5 * 0.3) * 0.5
          expected = ((2.0 / 3) * 0.7 + 0.5 * 0.3) * 0.5

          assert_in_delta expected, scorer("Ruby rails migration?", context: {}).score(agent), 1e-12
        end

        test "expertise includes the ai_agent profile" do
          profile = Profile.new(system_prompt: "kubernetes", description: "terraform")
          agent = Agent.new(id: -1, name: "Ops", ai_agent: profile)

          assert_in_delta (0.7 + (2.0 / 3) * 0.3) * 0.5,
                          scorer("kubernetes terraform", context: {}).score(agent), 1e-12
        end

        test "keyword score is zero without overlap or expertise words" do
          assert_equal 0.0, scorer("hello", context: {}).score(Agent.new(id: -1, name: "Ruby Expert"))
          assert_equal 0.0, scorer("ruby", context: {}).score(Agent.new(id: -1, name: "AI"))
          assert_equal 0.0, scorer("a b", context: {}).score(Agent.new(id: -1, name: "Ruby Expert"))
          assert_equal 0.0, scorer("ruby", context: {}).score(Object.new.tap { |o| o.define_singleton_method(:id) { -1 } })
        end

        test "participation counts recent topic comments and caches the result" do
          agent = users(:ai_bot)
          clear_participation(agent)
          2.times { Comment.create!(topic: @topic, creative: @creative, user: agent, content: "hi", created_at: 1.hour.ago) }
          Comment.create!(topic: @topic, creative: @creative, user: agent, content: "old", created_at: 2.days.ago)

          only_participation = Agent.new(id: agent.id, name: "")

          assert_in_delta 0.4 * 0.3, scorer("zzz").score(only_participation), 1e-12

          Comment.create!(topic: @topic, creative: @creative, user: agent, content: "new", created_at: 1.minute.ago)

          # Cached for five minutes, so the new comment is not counted yet.
          assert_in_delta 0.4 * 0.3, scorer("zzz").score(only_participation), 1e-12
        ensure
          clear_participation(agent)
        end

        test "participation saturates at five comments" do
          agent = users(:ai_bot)
          clear_participation(agent)
          6.times { Comment.create!(topic: @topic, creative: @creative, user: agent, content: "hi") }

          assert_in_delta 0.3, scorer("zzz").score(Agent.new(id: agent.id, name: "")), 1e-12
        ensure
          clear_participation(agent)
        end

        test "score_all scores every candidate" do
          ruby = Agent.new(id: -1, name: "Ruby Expert")
          js = Agent.new(id: -2, name: "JavaScript Expert")

          scores = scorer("ruby question", context: {}).score_all([ ruby, js ])

          assert_equal [ ruby, js ], scores.keys
          assert_operator scores[ruby], :>, scores[js]
        end
      end
    end
  end
end
