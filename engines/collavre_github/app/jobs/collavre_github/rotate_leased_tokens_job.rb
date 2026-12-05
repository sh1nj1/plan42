# frozen_string_literal: true

module CollavreGithub
  # Resets every GitHub token whose lease to local git / gh has run out
  # (Account.rotation_due), and revokes lent tokens a new OAuth login replaced
  # once their lease has run out (Account.retirement_due). A failure on one
  # account is logged and retried on the next run; it does not stop the others.
  class RotateLeasedTokensJob < ApplicationJob
    queue_as :default

    def perform
      each_account(CollavreGithub::Account.rotation_due) { |account| CollavreGithub::TokenRotation.call(account) }
      each_account(CollavreGithub::Account.retirement_due) do |account|
        "#{CollavreGithub::TokenRotation.revoke_retired(account)} retired token(s) left"
      end
    end

    private

    def each_account(scope)
      scope.find_each do |account|
        result = yield account
        Rails.logger.info("[CollavreGithub::RotateLeasedTokensJob] account=#{account.id} #{result}")
      rescue Octokit::Error, Faraday::Error => e
        Rails.logger.warn("[CollavreGithub::RotateLeasedTokensJob] account=#{account.id} failed: #{e.class}")
      end
    end
  end
end
