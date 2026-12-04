# frozen_string_literal: true

require "test_helper"

module Collavre
  module AiAgent
    class TurnBlockTest < ActiveSupport::TestCase
      setup do
        @sender = users(:two)
        @agent = users(:ai_bot)
        @creative = Creative.create!(description: "Project", user: @sender)
        @topic = @creative.topics.create!(name: "Shared", user: @sender)
        @task = Task.create!(name: "Turn", agent: @agent, status: "running", creative: @creative, topic_id: @topic.id)
      end

      test "fails the turn and tells the sender in their locale" do
        @sender.update!(locale: "ko")
        locales = []

        assert_raises(CancelledError) { block(&->(locale) { locales << locale; "Stopped" }) }

        assert @task.reload.failed?
        assert_equal [ "ko" ], locales.map(&:to_s)
        assert_equal "Stopped", @creative.comments.where(user: @agent).sole.content
      end

      test "a turn that already ended or was superseded is left alone" do
        @task.update!(status: "cancelled")
        assert_raises(CancelledError) { block { "Stopped" } }
        assert @task.reload.cancelled?

        @task.update!(status: "running")
        Orchestration::ExecutionFence.stub(:superseded?, true) do
          assert_raises(CancelledError) { block { "Stopped" } }
        end
        assert @task.reload.running?
        assert_empty @creative.comments.where(user: @agent)
      end

      test "a turn without a topic or creative posts no notice, and a failed notice is not raised" do
        @task.update!(topic_id: nil)
        assert_raises(CancelledError) { block { "Stopped" } }
        assert @task.reload.failed?

        @task.update!(status: "running", topic_id: @topic.id)
        assert_raises(CancelledError) { block(creative: nil) { "Stopped" } }

        @task.update!(status: "running")
        assert_raises(CancelledError) { block { raise "boom" } }
        assert @task.reload.failed?
        assert_empty @creative.comments.where(user: @agent)
      end

      private

      def block(creative: @creative, &notice)
        TurnBlock.new(task: @task, agent: @agent, creative: creative, principal: @sender,
                      execution_generation: Orchestration::ExecutionFence.generation(@task)).block!(&notice)
      end
    end
  end
end
