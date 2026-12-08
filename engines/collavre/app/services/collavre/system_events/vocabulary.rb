# frozen_string_literal: true

module Collavre
  module SystemEvents
    # The registry of event names orchestration can dispatch.
    module Vocabulary
      UnknownEvent = Class.new(ArgumentError)
      # A +rule_only+ event reaches agents only through a matching workflow
      # rule; ordinary routing never answers it. A +hook+ event is never
      # dispatched: every matching rule runs its hook handler instead.
      Definition = Data.define(:name, :required_keys, :sources, :rule_only, :hook) do
        def initialize(name:, required_keys:, sources:, rule_only: false, hook: false) = super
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
        "github_pr_opened" => Definition.new(
          name: "github_pr_opened", required_keys: %w[comment creative pull_request], sources: %w[github_webhook], rule_only: true
        ),
        "github_pr_closed" => Definition.new(
          name: "github_pr_closed", required_keys: %w[comment creative pull_request], sources: %w[github_webhook], rule_only: true
        ),
        "github_pr_merged" => Definition.new(
          name: "github_pr_merged", required_keys: %w[comment creative pull_request], sources: %w[github_webhook], rule_only: true
        ),
        # A creative was created under, or moved into, +parent+. The new child
        # (+creative+) is where the rule runs.
        "child_added" => Definition.new(
          name: "child_added", required_keys: %w[creative parent], sources: %w[child_added], rule_only: true
        ),
        # A creative with children reached 100% rolled-up progress
        # (+creative+), e.g. the last slide of a PDD deck was approved. The
        # completed creative is where the rule runs.
        "creative_completed" => Definition.new(
          name: "creative_completed", required_keys: %w[creative], sources: %w[creative_completed], rule_only: true
        ),
        # An agent finished a reply (+comment+). A hook event: it is never
        # routed to agents; every matching rule runs its hook handler instead
        # (Workflow::PostResponseHooks).
        "post_response" => Definition.new(
          name: "post_response", required_keys: %w[comment creative], sources: %w[agent_reply], rule_only: true, hook: true
        ),
        # A turn is about to be handed to an agent (+comment+ is its trigger).
        # A hook event: every matching rule may block it, ask before it, or
        # add context to it (Workflow::PreDispatchHooks). System screening
        # runs after it and is never a rule.
        "pre_dispatch" => Definition.new(
          name: "pre_dispatch", required_keys: %w[comment creative], sources: %w[agent_turn], rule_only: true, hook: true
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

      def self.hook?(name)
        known?(name) && fetch(name).hook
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
