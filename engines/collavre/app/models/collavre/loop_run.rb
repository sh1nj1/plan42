# frozen_string_literal: true

module Collavre
  # One repeat loop (`/keep`, the keep MCP tool, Drop Trigger, rule
  # `run.until_done`) running in one topic. Only LoopState reads or writes
  # these rows.
  #
  # +config+ is the loop's string-keyed config Hash (see TriggerLoopConfig) and
  # is authoritative; the typed columns mirror it on every save so runs can be
  # queried and displayed without parsing JSON. A topic has at most one live
  # (non-archived) run; archived runs are history and keep the topic's keep
  # generations monotonic.
  class LoopRun < ApplicationRecord
    self.table_name = "collavre_loop_runs"

    SOURCES = %w[keep rule drop_trigger].freeze
    # Drop Trigger loops carry no "source" in their config.
    DEFAULT_SOURCE = "drop_trigger"

    belongs_to :topic, class_name: "Collavre::Topic"
    belongs_to :creative, class_name: "Collavre::Creative"
    belongs_to :rule, class_name: "Collavre::Creative", optional: true
    belongs_to :agent, class_name: Collavre.configuration.user_class_name, optional: true

    scope :live, -> { where(archived_at: nil) }

    before_validation :mirror_config
    # Loop state used to live in creative data, so every loop write broadcast
    # `creative:updated`; open loop controls refresh on that event.
    after_commit :broadcast_creative_updated
    # The topic sidebar marks a topic whose loop is in progress (⚡ for "#").
    after_commit :broadcast_topic_loop
    validates :source, inclusion: { in: SOURCES }
    validates :state, presence: true

    def archive!
      update!(archived_at: Time.current)
    end

    private

    def broadcast_creative_updated
      Creative.find_by(id: creative_id)&.broadcast_creative_updated
    end

    # Sends the topic's current live run rather than this row: superseding a run
    # archives one row and creates another in the same transaction, and their
    # callbacks run in no particular order.
    def broadcast_topic_loop
      topic = Topic.find_by(id: topic_id)
      return unless topic

      current = LoopRun.live.find_by(topic_id: topic_id)
      TopicsChannel.broadcast_to(topic.creative.effective_origin,
        action: "updated", topic: { id: topic_id, loop: Topics::Serializer.loop_json(current) })
    end

    def mirror_config
      config = self.config ||= {}
      self.source = SOURCES.include?(config["source"]) ? config["source"] : DEFAULT_SOURCE
      self.state = config["state"].presence || "running"
      self.iteration = config["current_iteration"].to_i
      self.max = (config["max_iterations"] || LoopState::DEFAULT_MAX_ITERATIONS).to_i
      self.cooldown = (config["cooldown_seconds"] || LoopState::DEFAULT_COOLDOWN_SECONDS).to_i
      self.generation = config["generation"]
      self.current_comment_id = config["current_comment_id"]
      self.goal = config["goal"]
      self.agent_id = config["agent_id"]
      self.rule_id = config["rule_id"]
    end
  end
end
