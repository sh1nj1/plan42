# frozen_string_literal: true

module Collavre
  module SystemEvents
    # The registry of event names orchestration can dispatch.
    module Vocabulary
      UnknownEvent = Class.new(ArgumentError)
      # A +rule_only+ event reaches agents only through a matching workflow
      # rule; ordinary routing never answers it.
      Definition = Data.define(:name, :required_keys, :sources, :rule_only) do
        def initialize(name:, required_keys:, sources:, rule_only: false) = super
      end

      EVENTS = {
        "comment_created" => Definition.new(
          name: "comment_created",
          required_keys: %w[comment creative],
          sources: %w[comment_callback cron a2a drop_trigger trigger_restart workflow]
        ),
        "workflow_step_completed" => Definition.new(
          name: "workflow_step_completed", required_keys: %w[comment creative workflow], sources: %w[workflow]
        ),
        # A creative was created under, or moved into, +parent+. The new child
        # (+creative+) is where the rule runs.
        "child_added" => Definition.new(
          name: "child_added", required_keys: %w[creative parent], sources: %w[child_added], rule_only: true
        )
      }.freeze

      def self.names
        EVENTS.keys
      end

      def self.known?(name)
        EVENTS.key?(name.to_s)
      end

      def self.rule_only?(name)
        known?(name) && fetch(name).rule_only
      end

      def self.fetch(name)
        EVENTS.fetch(name.to_s) do
          raise UnknownEvent,
            "Unknown system event #{name.inspect}. Known events: #{names.join(', ')}"
        end
      end

      # Required keys are advisory. The dispatcher warns rather than refusing
      # a malformed payload, preserving the behavior of existing callers.
      def self.missing_keys(name, payload)
        return [] unless known?(name)

        payload ||= {}
        fetch(name).required_keys.reject do |key|
          !payload[key].nil? || !payload[key.to_sym].nil?
        end
      end
    end
  end
end
