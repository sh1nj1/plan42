# frozen_string_literal: true

module Collavre
  module Workflow
    class Receipt < ApplicationRecord
      self.table_name = "workflow_receipts"
      belongs_to :execution, class_name: "Collavre::Workflow::Execution"
      # Background producers whose retries must recover their first dispatch.
      PRODUCER_SOURCES = %w[drop_trigger child_added creative_completed github_webhook].freeze

      def self.identity(invocation, event_name, source)
        return unless invocation
        data = invocation.stringify_keys
        unless data["source"] == source && PRODUCER_SOURCES.include?(source) && data["job_id"].present?
          raise ArgumentError, "Invalid workflow producer invocation"
        end
        { source: source, event_name: event_name, job_id: data["job_id"] }
      end

      def self.recover(identity)
        receipt = find_by(identity) if identity
        return unless receipt
        ActiveRecord.after_all_transactions_commit { Recovery.execution(receipt.execution) }
        receipt.execution.reload.outcome
      end
    end
  end
end
