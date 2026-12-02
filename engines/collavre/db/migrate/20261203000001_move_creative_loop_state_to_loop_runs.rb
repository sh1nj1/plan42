# frozen_string_literal: true

# Moves each creative's `data["trigger"]["loop"]` (plus the keep sidecars
# beside it) into a collavre_loop_runs row for the topic the loop runs in,
# then strips those keys from the creative.
#
# Topic: the recorded `trigger_topic_id` when that topic still belongs to the
# creative. A loop without a recorded topic falls back the way the loop code
# resolved it: the "Drop Trigger" topic for drop loops, then "Main". A loop
# whose recorded topic is gone (or moved away) is unreachable and dropped.
#
# Idempotent: migrated keys are removed in the same per-creative transaction,
# and a topic that already has a live run keeps it (the moved loop is stored
# archived). The down direction is a no-op: the loop runs table is the only
# store from here on, and dropping it (previous migration) discards state.
class MoveCreativeLoopStateToLoopRuns < ActiveRecord::Migration[8.1]
  KEYS = %w[loop keep_generation keep_queued_dispatches keep_loop_recovery].freeze

  class MigrationCreative < ActiveRecord::Base
    self.table_name = "creatives"
  end

  class MigrationTopic < ActiveRecord::Base
    self.table_name = "topics"
  end

  class MigrationLoopRun < ActiveRecord::Base
    self.table_name = "collavre_loop_runs"
  end

  def up
    MigrationCreative.reset_column_information
    MigrationLoopRun.reset_column_information
    MigrationCreative.where("data -> 'trigger' IS NOT NULL").find_each do |creative|
      trigger = creative.data.is_a?(Hash) ? creative.data["trigger"] : nil
      next unless trigger.is_a?(Hash) && KEYS.any? { |key| trigger.key?(key) }

      MigrationCreative.transaction { move(creative) }
    end
  end

  def down
    # No-op: see the class comment.
  end

  private

  def move(creative)
    data = creative.data.deep_dup
    trigger = data["trigger"]
    config = trigger["loop"]
    if config.is_a?(Hash) && (topic_id = loop_topic_id(creative, config))
      insert_run(creative, topic_id, config.merge("trigger_topic_id" => topic_id),
                 trigger["keep_queued_dispatches"], trigger["keep_loop_recovery"])
    end
    KEYS.each { |key| trigger.delete(key) }
    data.delete("trigger") if trigger.empty?
    creative.update_columns(data: data)
  end

  def loop_topic_id(creative, config)
    topics = MigrationTopic.where(creative_id: creative.id)
    recorded = config["trigger_topic_id"]
    return topics.where(id: recorded).pick(:id) if recorded.present?

    names = config["source"] == "keep" ? %w[Main] : [ "Drop Trigger", "Main" ]
    names.each do |name|
      id = topics.where(name: name).pick(:id)
      return id if id
    end
    nil
  end

  def insert_run(creative, topic_id, config, queued, recovery)
    now = Time.current
    live = !MigrationLoopRun.where(topic_id: topic_id, archived_at: nil).exists?
    MigrationLoopRun.create!(
      topic_id: topic_id, creative_id: creative.id,
      source: %w[keep rule].include?(config["source"]) ? config["source"] : "drop_trigger",
      agent_id: config["agent_id"],
      state: config["state"].presence || "running",
      iteration: config["current_iteration"].to_i,
      max: (config["max_iterations"] || 10).to_i,
      cooldown: (config["cooldown_seconds"] || 10).to_i,
      generation: config["generation"],
      current_comment_id: config["current_comment_id"],
      goal: config["goal"],
      config: config, queued_dispatches: queued, recovery: recovery,
      archived_at: (now unless live), created_at: now, updated_at: now
    )
  end
end
