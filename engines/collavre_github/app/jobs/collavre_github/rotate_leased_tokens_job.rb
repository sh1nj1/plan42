# frozen_string_literal: true

module CollavreGithub
  # Resets every GitHub token whose lease to local git / gh has run out
  # (Account.rotation_due). A failure on one account is logged and retried on
  # the next run; it does not stop the others.
  class RotateLeasedTokensJob < ApplicationJob
    queue_as :default

    def perform
      CollavreGithub::Account.rotation_due.find_each do |account|
        result = CollavreGithub::TokenRotation.call(account)
        Rails.logger.info("[CollavreGithub::RotateLeasedTokensJob] account=#{account.id} #{result}")
      rescue Octokit::Error, Faraday::Error => e
        Rails.logger.warn("[CollavreGithub::RotateLeasedTokensJob] account=#{account.id} failed: #{e.class}")
      end
    end
  end
end
