module Collavre
require "sorbet-runtime"
require "rails_mcp_engine"
module Tools
  class CronUpdateService
    extend T::Sig
    extend ToolMeta
    include Collavre::Crons::RecurringTaskArguments

    tool_name "cron_update"
    tool_description "Update the schedule, message, or description of an existing recurring job, or pause/resume it. A paused job keeps its configuration but does not run; resuming does not replay missed runs. Only jobs for creatives you have write access to can be updated."

    tool_param :key, description: "The unique key of the cron job to update.", required: true
    tool_param :schedule, description: "New cron schedule expression (optional).", required: false
    tool_param :message, description: "New message content (optional).", required: false
    tool_param :description, description: "New description (optional).", required: false
    tool_param :paused, description: "Set true to pause the job, false to resume it (optional).", required: false

    sig do
      params(
        key: String,
        schedule: T.nilable(String),
        message: T.nilable(String),
        description: T.nilable(String),
        paused: T.nilable(T::Boolean)
      ).returns(T::Hash[Symbol, T.untyped])
    end
    def call(key:, schedule: nil, message: nil, description: nil, paused: nil)
      raise "Current.user is required" unless Current.user

      task = SolidQueue::RecurringTask.find_by(key: key, static: false)
      return { error: "Cron job not found", key: key } unless task

      args = parse_arguments(task)
      creative = recurring_task_creative(task, args)

      unless creative&.has_permission?(Current.user, :write)
        return { error: "No write permission to update this cron job", key: key }
      end

      if schedule.present? && !Fugit.parse(schedule).is_a?(Fugit::Cron)
        return { error: "Invalid cron schedule: #{schedule}. Use cron syntax like '0 9 * * *'." }
      end

      saved = task.with_lock do
        apply_changes(task, schedule: schedule, message: message, description: description, paused: paused)
      end
      return { error: "Failed to update cron job", details: task.errors.full_messages } unless saved

      Crons::ChangeBroadcaster.call(creative)

      {
        success: true,
        key: task.key,
        schedule: task.schedule,
        description: task.description,
        paused: recurring_task_paused?(task),
        next_run: task.next_time&.iso8601
      }
    end

    private

    # Runs under the task's row lock (with_lock reloads the record first), so
    # the arguments merged here are the latest committed ones. This keeps a
    # concurrent message edit from overwriting a pause, and vice versa.
    def apply_changes(task, schedule:, message:, description:, paused:)
      args = parse_arguments(task)
      new_args = updated_arguments(args, message: message, paused: paused)
      task.arguments = [ new_args.symbolize_keys ] unless new_args == args
      task.schedule = schedule if schedule.present?
      task.description = description if description.present?
      task.save
    end

    def updated_arguments(args, message:, paused:)
      args = args.merge("message" => message) if message.present?
      return args if paused.nil?

      paused ? args.merge("paused" => true) : args.except("paused")
    end
  end
end
end
