# frozen_string_literal: true

module Collavre
  class CronBadgeComponent < ViewComponent::Base
    include Crons::RecurringTaskArguments

    def initialize(tasks:, creative_id:, can_delete: false)
      @tasks = tasks
      @creative_id = creative_id
      @can_delete = can_delete
      @menu_id = "cron-badge-menu-#{SecureRandom.hex(4)}"
    end

    attr_reader :tasks, :creative_id, :menu_id

    def can_manage? = @can_delete

    def count_label
      t("collavre.creatives.index.cron_count", count: tasks.size)
    end

    def task_message(task)
      parse_arguments(task)["message"].presence || t("collavre.crons.not_available")
    end

    def task_message_value(task)
      parse_arguments(task)["message"].to_s
    end

    def textarea_message(task)
      "\n#{task_message_value(task)}"
    end

    def paused?(task)
      recurring_task_paused?(task)
    end

    def task_classes(task)
      paused?(task) ? "cron-task cron-task--paused" : "cron-task"
    end

    def pause_toggle_label(task)
      t(paused?(task) ? "collavre.crons.resume" : "collavre.crons.pause")
    end

    def next_run(task)
      task.next_time
    end

    def next_run_label(time)
      time ? helpers.l(time.in_time_zone, format: :short) : t("collavre.crons.not_available")
    end

    def destroy_path(task)
      helpers.collavre.creative_cron_path(creative_id, task.key)
    end

    def update_path(task)
      helpers.collavre.creative_cron_path(creative_id, task.key)
    end
  end
end
