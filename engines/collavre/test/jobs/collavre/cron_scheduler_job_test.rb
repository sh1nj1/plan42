# frozen_string_literal: true

require "test_helper"

module Collavre
  class CronSchedulerJobTest < ActiveSupport::TestCase
    include ActiveJob::TestHelper

    class UnrelatedRecurringJob < ApplicationJob
      def perform(once:); end
    end

    setup do
      @now = Time.zone.parse("2026-02-20 10:05:00")
      travel_to @now
      @previous_adapter = ActiveJob::Base.queue_adapter
      ActiveJob::Base.queue_adapter = :test
      Rails.cache.clear
    end

    teardown do
      travel_back
      ActiveJob::Base.queue_adapter = @previous_adapter
      Rails.cache.clear
    end

    test "enqueues matching dynamic tasks" do
      SolidQueue::RecurringTask.create!(
        key: "cron_test_abc",
        class_name: "Collavre::CronActionJob",
        schedule: "*/5 * * * *",
        queue_name: "default",
        static: false,
        arguments: [ { creative_id: 1, topic_id: nil, agent_id: 1, message: "test" } ]
      )

      assert_enqueued_with(job: Collavre::CronActionJob) do
        CronSchedulerJob.perform_now
      end
    end

    test "skips tasks that do not match current time" do
      SolidQueue::RecurringTask.create!(
        key: "cron_test_no_match",
        class_name: "Collavre::CronActionJob",
        schedule: "0 9 * * *",
        queue_name: "default",
        static: false,
        arguments: [ { creative_id: 1, topic_id: nil, agent_id: 1, message: "test" } ]
      )

      assert_no_enqueued_jobs(only: Collavre::CronActionJob) do
        CronSchedulerJob.perform_now
      end
    end

    test "does not enqueue same task twice in same minute" do
      SolidQueue::RecurringTask.create!(
        key: "cron_test_dedup",
        class_name: "Collavre::CronActionJob",
        schedule: "*/5 * * * *",
        queue_name: "default",
        static: false,
        arguments: [ { creative_id: 1, topic_id: nil, agent_id: 1, message: "test" } ]
      )

      CronSchedulerJob.perform_now

      # Second run in same minute should not enqueue CronActionJob again
      assert_no_enqueued_jobs(only: Collavre::CronActionJob) do
        CronSchedulerJob.perform_now
      end
    end

    test "ignores static tasks" do
      SolidQueue::RecurringTask.create!(
        key: "cron_test_static",
        class_name: "Collavre::CronActionJob",
        schedule: "*/5 * * * *",
        queue_name: "default",
        static: true,
        arguments: [ { creative_id: 1, topic_id: nil, agent_id: 1, message: "test" } ]
      )

      assert_no_enqueued_jobs(only: Collavre::CronActionJob) do
        CronSchedulerJob.perform_now
      end
    end

    test "enqueues task again in next matching minute" do
      SolidQueue::RecurringTask.create!(
        key: "cron_test_next",
        class_name: "Collavre::CronActionJob",
        schedule: "*/5 * * * *",
        queue_name: "default",
        static: false,
        arguments: [ { creative_id: 1, topic_id: nil, agent_id: 1, message: "test" } ]
      )

      CronSchedulerJob.perform_now

      travel_to @now + 5.minutes

      assert_enqueued_with(job: Collavre::CronActionJob) do
        CronSchedulerJob.perform_now
      end
    end

    test "removes a run-once task after its first enqueue" do
      creative = creatives(:tshirt)
      task = SolidQueue::RecurringTask.create!(
        key: "cron_test_once",
        class_name: "Collavre::CronActionJob",
        schedule: "*/5 * * * *",
        queue_name: "default",
        static: false,
        arguments: [ { creative_id: creative.id, topic_id: nil, agent_id: 1, message: "test", once: true } ]
      )

      changed_creative = nil
      Crons::ChangeBroadcaster.stub(:call, ->(value) { changed_creative = value }) do
        assert_enqueued_with(
          job: Collavre::CronActionJob,
          args: [ { creative_id: creative.id, topic_id: nil, agent_id: 1, message: "test",
                    recurring_task_id: nil } ]
        ) do
          CronSchedulerJob.perform_now
        end
      end

      assert_not SolidQueue::RecurringTask.exists?(task.id)
      assert_equal creative, changed_creative
    end

    test "keeps a run-once task when enqueueing fails" do
      task = SolidQueue::RecurringTask.create!(
        key: "cron_test_once_retry",
        class_name: "Collavre::CronActionJob",
        schedule: "*/5 * * * *",
        queue_name: "default",
        static: false,
        arguments: [ { creative_id: 1, topic_id: nil, agent_id: 1, message: "test", once: true } ]
      )

      Collavre::CronActionJob.stub(:perform_later, ->(**) { raise "queue unavailable" }) do
        CronSchedulerJob.perform_now
      end

      assert SolidQueue::RecurringTask.exists?(task.id)
    end

    test "keeps a run-once task with an unknown job class" do
      Collavre.const_set(:EphemeralCronJob, Class.new(ApplicationJob))
      task = SolidQueue::RecurringTask.create!(
        key: "cron_test_once_unknown",
        class_name: "Collavre::EphemeralCronJob",
        schedule: "*/5 * * * *",
        queue_name: "default",
        static: false,
        arguments: [ { creative_id: 1, once: true } ]
      )
      Collavre.send(:remove_const, :EphemeralCronJob)

      CronSchedulerJob.perform_now

      assert SolidQueue::RecurringTask.exists?(task.id)
    ensure
      Collavre.send(:remove_const, :EphemeralCronJob) if Collavre.const_defined?(:EphemeralCronJob, false)
    end

    test "preserves once arguments for unrelated dynamic tasks" do
      task = SolidQueue::RecurringTask.create!(
        key: "unrelated_dynamic_task",
        class_name: UnrelatedRecurringJob.name,
        schedule: "*/5 * * * *",
        queue_name: "default",
        static: false,
        arguments: [ { once: true } ]
      )

      assert_enqueued_with(job: UnrelatedRecurringJob, args: [ { once: true } ]) do
        CronSchedulerJob.perform_now
      end

      assert SolidQueue::RecurringTask.exists?(task.id)
    end

    test "handles a run-once task removed by another scheduler" do
      task = Struct.new(:class_name, :arguments).new(
        CronActionJob.name,
        [ { creative_id: 1, once: true } ]
      )
      def task.with_lock = raise(ActiveRecord::RecordNotFound)

      assert_equal false, CronSchedulerJob.new.send(:dispatch_task, task)
    end

    test "does not dispatch a materialized recurring task after Main cleanup" do
      creative = creatives(:tshirt)
      main = creative.main_topic
      task = SolidQueue::RecurringTask.create!(
        key: "cron_#{creative.id}_stale",
        class_name: CronActionJob.name,
        schedule: "*/5 * * * *",
        static: false,
        arguments: [ { creative_id: creative.id, topic_id: nil, agent_id: 1, message: "stale" } ]
      )
      stale_task = SolidQueue::RecurringTask.find(task.id)
      main.destroy!
      Topics::OrphanedCronNotifier.new(
        topic_id: main.id, topic_name: Creative::MAIN_TOPIC_NAME, creative_id: creative.id
      ).call
      replacement = creative.main_topic
      assert_not_equal main.id, replacement.id
      assert_not SolidQueue::RecurringTask.exists?(task.id)

      assert_no_enqueued_jobs(only: CronActionJob) do
        assert_equal false, CronSchedulerJob.new.send(:dispatch_task, stale_task)
      end
    end

    test "a backfilled locked task cannot post into Main recreated before enqueue" do
      creative = creatives(:tshirt)
      main = creative.main_topic
      task = SolidQueue::RecurringTask.create!(
        key: "cron_#{creative.id}_locked", class_name: CronActionJob.name,
        schedule: "* * * * *", static: false,
        arguments: [ { creative_id: creative.id, topic_id: nil, agent_id: users(:ai_bot).id, message: "stale locked" } ]
      )
      require Rails.root.join("engines/collavre/db/migrate/20261014000000_backfill_implicit_main_cron_topics")
      BackfillImplicitMainCronTopics.new.up
      task.reload
      assert_equal main.id, task.arguments.first["topic_id"]
      task.with_lock do
        main.destroy!
        travel 1.second
        replacement = creative.main_topic
        travel 1.second
        assert CronSchedulerJob.new.send(:enqueue_task, task)
        occurrence = enqueued_jobs.find { |job| job[:job] == CronActionJob }
        assert_no_difference("Comment.count") do
          SystemEvents::Dispatcher.stub(:dispatch, ->(*) { flunk "Cancelled cron must not dispatch" }) do
            ActiveJob::Base.deserialize(occurrence).perform_now
          end
        end
        assert_empty replacement.comments
      end
    end

    test "a queued recurring occurrence is cancelled when its task is deleted" do
      creative = creatives(:tshirt)
      topic = creative.main_topic
      task = SolidQueue::RecurringTask.create!(
        key: "cron_#{creative.id}_cancel", class_name: CronActionJob.name,
        schedule: "* * * * *", static: false,
        arguments: [ { creative_id: creative.id, topic_id: topic.id, agent_id: users(:ai_bot).id, message: "cancelled" } ]
      )
      assert CronSchedulerJob.new.send(:dispatch_task, task)
      occurrence = enqueued_jobs.find { |job| job[:job] == CronActionJob }
      task.destroy!
      assert_no_difference("Comment.count") { ActiveJob::Base.deserialize(occurrence).perform_now }
    end

    test "live recurring and run-once occurrences still post to their original Main" do
      creative = creatives(:tshirt)
      main = creative.main_topic
      main.update!(created_at: @now - 1.second)
      [ false, true ].each do |once|
        task = SolidQueue::RecurringTask.create!(
          key: "cron_#{creative.id}_live_#{once}", class_name: CronActionJob.name,
          schedule: "* * * * *", static: false,
          arguments: [ { creative_id: creative.id, topic_id: nil, agent_id: users(:ai_bot).id,
                         message: "live #{once}", once: once } ]
        )
        clear_enqueued_jobs
        assert CronSchedulerJob.new.send(:dispatch_task, task)
        assert_equal !once, SolidQueue::RecurringTask.exists?(task.id)
        occurrence = enqueued_jobs.find { |job| job[:job] == CronActionJob }
        SystemEvents::Dispatcher.stub(:dispatch, []) do
          assert_difference(-> { main.comments.where(content: "live #{once}").count }, 1) do
            ActiveJob::Base.deserialize(occurrence).perform_now
          end
        end
      end
    end

    test "treats malformed arguments as recurring" do
      task = Struct.new(:class_name, :arguments).new(CronActionJob.name, nil)

      assert_equal false, CronSchedulerJob.new.send(:run_once?, task)
    end

    test "reschedules itself after perform" do
      assert_enqueued_with(job: Collavre::CronSchedulerJob) do
        CronSchedulerJob.perform_now
      end
    end

    test "does not reschedule if pending scheduler already exists" do
      # Simulate a pending CronSchedulerJob in SolidQueue
      SolidQueue::Job.create!(
        class_name: "Collavre::CronSchedulerJob",
        queue_name: "default",
        finished_at: nil
      )

      # Should not enqueue another CronSchedulerJob
      assert_no_enqueued_jobs(only: Collavre::CronSchedulerJob) do
        CronSchedulerJob.perform_now
      end
    end

    test "skips paused tasks and keeps paused run-once tasks" do
      recurring = SolidQueue::RecurringTask.create!(
        key: "cron_test_paused", class_name: "Collavre::CronActionJob", schedule: "*/5 * * * *",
        queue_name: "default", static: false,
        arguments: [ { creative_id: 1, topic_id: nil, agent_id: 1, message: "test", paused: true } ]
      )
      once = SolidQueue::RecurringTask.create!(
        key: "cron_test_paused_once", class_name: "Collavre::CronActionJob", schedule: "*/5 * * * *",
        queue_name: "default", static: false,
        arguments: [ { creative_id: 1, topic_id: nil, agent_id: 1, message: "test", once: true, paused: true } ]
      )

      assert_no_enqueued_jobs(only: Collavre::CronActionJob) do
        CronSchedulerJob.perform_now
      end
      assert SolidQueue::RecurringTask.exists?(recurring.id)
      assert SolidQueue::RecurringTask.exists?(once.id)
    end

    test "does not pass the paused flag to the cron action job" do
      task = SolidQueue::RecurringTask.create!(
        key: "cron_test_resumed", class_name: "Collavre::CronActionJob", schedule: "*/5 * * * *",
        queue_name: "default", static: false,
        arguments: [ { creative_id: 1, topic_id: nil, agent_id: 1, message: "test", paused: false } ]
      )

      assert_enqueued_with(
        job: Collavre::CronActionJob,
        args: [ { creative_id: 1, topic_id: nil, agent_id: 1, message: "test", recurring_task_id: task.id } ]
      ) do
        CronSchedulerJob.perform_now
      end
    end

    test "rechecks the paused state under the lock before running a run-once task" do
      task = SolidQueue::RecurringTask.create!(
        key: "cron_test_paused_race", class_name: "Collavre::CronActionJob", schedule: "*/5 * * * *",
        queue_name: "default", static: false,
        arguments: [ { creative_id: 1, topic_id: nil, agent_id: 1, message: "test", once: true } ]
      )
      stale = SolidQueue::RecurringTask.find(task.id)
      task.update!(arguments: [ task.arguments.first.merge("paused" => true) ])

      assert_no_enqueued_jobs(only: Collavre::CronActionJob) do
        assert_equal false, CronSchedulerJob.new.send(:dispatch_task, stale)
      end
      assert SolidQueue::RecurringTask.exists?(task.id)
    end
  end
end
