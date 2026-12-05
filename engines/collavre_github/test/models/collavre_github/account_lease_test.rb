# frozen_string_literal: true

require_relative "../../test_helper"

module CollavreGithub
  class AccountLeaseTest < ActiveSupport::TestCase
    setup do
      @account = create_github_account(create_user(email: "lease@example.com"))
    end

    test "a lease lasts LEASE_DURATION and only ever extends" do
      now = Time.current.change(usec: 0)

      assert_equal now + Account::LEASE_DURATION, @account.lease_token!(now)
      assert_equal now + Account::LEASE_DURATION, @account.reload.token_leased_until
      assert_equal now + 5.minutes + Account::LEASE_DURATION, @account.lease_token!(now + 5.minutes)
      assert_equal now + 5.minutes + Account::LEASE_DURATION, @account.lease_token!(now - 1.hour)
    end

    test "rotation is due ROTATION_GRACE after the lease ends" do
      now = Time.current.change(usec: 0)
      @account.update!(token_leased_until: now - Account::ROTATION_GRACE)
      other = create_github_account(create_user(email: "lease2@example.com"), login: "other")
      other.update!(token_leased_until: now - Account::ROTATION_GRACE + 1.second)

      assert @account.rotation_due?(now)
      assert_not other.rotation_due?(now)
      assert_equal [ @account ], Account.rotation_due(now).to_a

      @account.update!(token_leased_until: nil)
      assert_not @account.rotation_due?(now)
      assert_empty Account.rotation_due(now)
    end

    test "a revoked token requires a reconnect" do
      assert_not @account.reconnect_required?

      @account.update!(token_revoked_at: Time.current)
      assert @account.reconnect_required?
    end
  end
end
