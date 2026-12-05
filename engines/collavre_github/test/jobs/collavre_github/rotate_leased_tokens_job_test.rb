# frozen_string_literal: true

require_relative "../../test_helper"

module CollavreGithub
  class RotateLeasedTokensJobTest < ActiveJob::TestCase
    test "rotates every due account and keeps going after a failure" do
      past = Time.current - Account::ROTATION_GRACE - 1.minute
      failing = create_github_account(create_user(email: "fail@example.com"), login: "fail")
      due = create_github_account(create_user(email: "due@example.com"), login: "due")
      fresh = create_github_account(create_user(email: "fresh@example.com"), login: "fresh")
      failing.update!(token_leased_until: past)
      due.update!(token_leased_until: past)
      fresh.update!(token_leased_until: Time.current + 5.minutes)
      calls = []
      rotation = lambda do |account|
        calls << account.id
        raise Octokit::ServerError if account.id == failing.id

        :rotated
      end

      TokenRotation.stub(:call, rotation) { RotateLeasedTokensJob.perform_now }

      assert_equal [ failing.id, due.id ].sort, calls.sort
    end

    test "revokes retired tokens of every account whose retirement is due" do
      retiring = create_github_account(create_user(email: "retire@example.com"), login: "retire")
      waiting = create_github_account(create_user(email: "wait@example.com"), login: "wait")
      retiring.update!(retired_tokens_due_at: 1.minute.ago)
      waiting.update!(retired_tokens_due_at: 1.minute.from_now)
      calls = []

      TokenRotation.stub(:revoke_retired, ->(account) { calls << account.id and 0 }) do
        RotateLeasedTokensJob.perform_now
      end

      assert_equal [ retiring.id ], calls
    end
  end
end
