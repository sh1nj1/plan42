# frozen_string_literal: true

module Collavre
  module Workflow
    # A post_response hook's claim on one (rule, reply) pair and its outcome.
    # Inserting the row is the claim (unique on rule_id + comment_id): a run
    # left "running" by a crash is never retried, so a tool's side effects
    # happen at most once per reply.
    class HookRun < ApplicationRecord
      self.table_name = "workflow_hook_runs"

      STATUSES = %w[running done failed].freeze

      belongs_to :comment, class_name: "Collavre::Comment"

      validates :status, inclusion: { in: STATUSES }

      # The claimed run, or nil when another job already holds the pair.
      def self.claim(rule_id:, comment_id:)
        create!(rule_id: rule_id, comment_id: comment_id)
      rescue ActiveRecord::RecordNotUnique
        nil
      end
    end
  end
end
