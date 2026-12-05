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
  end
end
