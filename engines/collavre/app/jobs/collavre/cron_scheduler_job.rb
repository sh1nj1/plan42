# frozen_string_literal: true

module Collavre
  # CronSchedulerJob is a self-scheduling job that runs every minute and
  # picks up dynamically-created recurring tasks (static: false) whose
  # cron schedule matches the current minute. For each match it enqueues
  # the target job (e.g. CronActionJob).
  #
  # This exists because Solid Queue's built-in Scheduler only processes
  # static (config-defined) recurring tasks — dynamic ones created via
  # cron_create are ignored by the Scheduler.
  #
  # Self-scheduling: after each run, the job re-enqueues itself with
  # `wait: 1.minute`. Boot-time scheduling is handled by the engine
  # initializer (see collavre/engine.rb).
  #
  # Paused tasks (`paused: true` in their arguments) are skipped entirely;
  # resuming does not backfill occurrences missed while paused.
  #
  # Duplicate-execution guard: uses Rails.cache with a per-task, per-minute
  # key so that even if this job runs twice in the same minute window,
  # each task fires at most once. (This cache is process-local and acceptable
  # since CronSchedulerJob runs in a single SQ worker process.)
  #
  # Reschedule guard: uses SolidQueue::Job table (DB-based) to prevent
  # duplicate scheduler chains — works across all environments without
  # shared cache infrastructure.
  class CronSchedulerJob < ApplicationJob
    include Crons::RecurringTaskArguments

    queue_as :default

    def perform
      now = Time.current
      dynamic_tasks = SolidQueue::RecurringTask.where(static: false)

      dynamic_tasks.find_each do |task|
        next if recurring_task_paused?(task)
        next unless schedule_matches?(task, now)
        next if already_dispatched?(task, now)

        next unless dispatch_task(task)

        mark_dispatched(task, now)
      end
    ensure
      reschedule
    end

    private

    def schedule_matches?(task, time)
      cron = Fugit.parse(task.schedule)
      return false unless cron.is_a?(Fugit::Cron)

      # Truncate to the beginning of the current minute so that
      # cron.match? works regardless of which second the job runs at.
      minute_start = time.change(sec: 0)
      cron.match?(minute_start)
    end

    def cache_key(task, time)
      minute = time.strftime("%Y%m%d%H%M")
      "cron_scheduler:#{task.key}:#{minute}"
    end

    def already_dispatched?(task, time)
      Rails.cache.read(cache_key(task, time)).present?
    end

    def mark_dispatched(task, time)
      Rails.cache.write(cache_key(task, time), true, expires_in: 2.minutes)
    end

    def enqueue_task(task)
      job_class = task.class_name.safe_constantize
      unless job_class
        Rails.logger.warn("[CronScheduler] Unknown job class: #{task.class_name} for task #{task.key}")
        return false
      end

      args = task.arguments || []
      if args.is_a?(Array) && args.first.is_a?(Hash)
        keyword_args = args.first.symbolize_keys
        keyword_args = cron_arguments(task, keyword_args) if task.class_name == CronActionJob.name
        job_class.perform_later(**keyword_args)
      elsif args.is_a?(Array)
        job_class.perform_later(*args)
      else
        job_class.perform_later
      end

      Rails.logger.info("[CronScheduler] Enqueued #{task.class_name} for task #{task.key}")
      true
    rescue StandardError => e
      Rails.logger.error("[CronScheduler] Failed to enqueue #{task.key}: #{e.message}")
      false
    end

    def cron_arguments(task, arguments)
      arguments.except(:once, :paused).merge(
        recurring_task_id: run_once?(task) ? nil : task.id
      )
    end

    # Pause state is re-checked under the row lock (with_lock reloads the
    # task), so a pause committed after the unlocked check in #perform still
    # prevents the run — and keeps a paused run-once task from being deleted.
    def dispatch_task(task)
      creative = nil
      enqueued = task.with_lock do
        next false if recurring_task_paused?(task)
        next false unless enqueue_task(task)

        if run_once?(task)
          creative = once_task_creative(task)
          task.destroy!
        end
        true
      end
      Crons::ChangeBroadcaster.call(creative) if creative
      enqueued
    rescue ActiveRecord::RecordNotFound
      false
    end

    def run_once?(task)
      return false unless task.class_name == CronActionJob.name

      args = task.arguments
      return false unless args.is_a?(Array) && args.first.is_a?(Hash)

      args.first.with_indifferent_access[:once] == true
    end

    def once_task_creative(task)
      args = task.arguments.first.with_indifferent_access
      Creative.find_by(id: args[:creative_id])
    end

    def reschedule
      # DB-based guard: skip if a CronSchedulerJob is already pending
      return if pending_scheduler_exists?

      self.class.set(wait: 1.minute).perform_later
      Rails.logger.info("[CronScheduler] Rescheduled for next minute")
    end

    def pending_scheduler_exists?
      scope = SolidQueue::Job
        .where(class_name: self.class.name)
        .where(finished_at: nil)

      # Exclude the currently running job to avoid blocking our own reschedule
      scope = scope.where.not(id: provider_job_id) if provider_job_id.present?

      # Exclude failed jobs — they won't run again without manual retry
      failed_job_ids = SolidQueue::FailedExecution.pluck(:job_id)
      scope = scope.where.not(id: failed_job_ids) if failed_job_ids.any?

      scope.exists?
    end
  end
end
