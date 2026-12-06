# frozen_string_literal: true

require "test_helper"

module Collavre
  module Tools
    class CronListServiceTest < ActiveSupport::TestCase
      setup do
        @user = users(:one)
        @creative = creatives(:tshirt)
        @topic = Collavre::Topic.create!(
          name: "Cron List Topic",
          creative: @creative,
          user: @user
        )
        Current.user = @user

        @task = SolidQueue::RecurringTask.create!(
          key: "cron_#{@creative.id}_listtest",
          class_name: "Collavre::CronActionJob",
          schedule: "0 9 * * *",
          static: false,
          description: "Test cron",
          arguments: [ {
            creative_id: @creative.id,
            topic_id: @topic.id,
            agent_id: @user.id,
            message: "Hello"
          } ]
        )
      end

      teardown do
        SolidQueue::RecurringTask.where(static: false).destroy_all
        @topic&.destroy
        Current.user = nil
      end

      test "lists cron jobs for accessible creatives" do
        result = CronListService.new.call
        assert result[:success]
        assert result[:count] >= 1

        keys = result[:cron_jobs].map { |j| j[:key] }
        assert_includes keys, @task.key
      end

      test "filters by creative_id" do
        result = CronListService.new.call(creative_id: @creative.id)
        assert result[:success]
        assert result[:count] >= 1
        result[:cron_jobs].each do |job|
          assert_equal @creative.id, job[:creative_id]
        end
      end

      test "filters by creative_id without matching ids that share a prefix" do
        other_key = "cron_#{@creative.id}0_listtest"
        SolidQueue::RecurringTask.create!(
          key: other_key,
          class_name: "Collavre::CronActionJob",
          schedule: "0 9 * * *",
          static: false,
          arguments: [ { creative_id: Creative.create!(user: @user, description: "Other").id, message: "unrelated" } ]
        )

        result = CronListService.new.call(creative_id: @creative.id)

        keys = result[:cron_jobs].map { |j| j[:key] }
        assert_includes keys, @task.key
        assert_not_includes keys, other_key
        assert(result[:cron_jobs].all? { |j| j[:creative_id] == @creative.id })
      end

      test "returns error for nonexistent creative" do
        result = CronListService.new.call(creative_id: 999_999)
        assert result[:error]
      end

      test "does not list static tasks" do
        SolidQueue::RecurringTask.create!(
          key: "static_test_list",
          class_name: "Collavre::StuckDetectorJob",
          schedule: "0 9 * * *",
          static: true
        )

        result = CronListService.new.call
        keys = result[:cron_jobs].map { |j| j[:key] }
        assert_not_includes keys, "static_test_list"
      ensure
        SolidQueue::RecurringTask.find_by(key: "static_test_list")&.destroy
      end

      test "returns job details" do
        result = CronListService.new.call(creative_id: @creative.id)
        job = result[:cron_jobs].find { |j| j[:key] == @task.key }

        assert_not_nil job
        assert_equal "0 9 * * *", job[:schedule]
        assert_equal "Test cron", job[:description]
        assert_equal "Hello", job[:message]
        assert_equal false, job[:once]
        assert_equal false, job[:paused]
      end

      test "identifies a paused job" do
        @task.update!(arguments: [ @task.arguments.first.merge(paused: true) ])

        result = CronListService.new.call(creative_id: @creative.id)
        job = result[:cron_jobs].find { |candidate| candidate[:key] == @task.key }

        assert_equal true, job[:paused]
      end

      test "identifies a run-once job" do
        arguments = @task.arguments.first.merge(once: true)
        @task.update!(arguments: [ arguments ])

        result = CronListService.new.call(creative_id: @creative.id)
        job = result[:cron_jobs].find { |candidate| candidate[:key] == @task.key }

        assert_equal true, job[:once]
      end
    end
  end
end
