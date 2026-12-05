# frozen_string_literal: true

require_relative "../../test_helper"

module CollavreGithub
  class AccountLeaseTest < ActiveSupport::TestCase
    setup do
      @account = create_github_account(create_user(email: "lease@example.com"))
    end

    test "a lease lasts LEASE_DURATION, only ever extends, and stops at MAX_LEASE_SPAN" do
      now = Time.current.change(usec: 0)

      @account.extend_lease!(now)
      assert_equal [ now, now + Account::LEASE_DURATION ], [ @account.reload.token_lent_at, @account.token_leased_until ]
      @account.extend_lease!(now + 5.minutes)
      assert_equal now + 5.minutes + Account::LEASE_DURATION, @account.reload.token_leased_until
      @account.extend_lease!(now - 1.hour)
      assert_equal now + 5.minutes + Account::LEASE_DURATION, @account.reload.token_leased_until
      @account.extend_lease!(now + Account::MAX_LEASE_SPAN - 1.minute)
      assert_equal [ now, now + Account::MAX_LEASE_SPAN ], [ @account.reload.token_lent_at, @account.token_leased_until ]
    end

    test "a lease is exhausted at MAX_LEASE_SPAN or once rotation is due" do
      now = Time.current.change(usec: 0)
      assert_not @account.lease_exhausted?(now)

      @account.update!(token_lent_at: now - Account::MAX_LEASE_SPAN + 1.second, token_leased_until: now + 1.minute)
      assert_not @account.lease_exhausted?(now)
      assert @account.lease_exhausted?(now + 1.second)

      @account.update!(token_lent_at: now - 1.hour, token_leased_until: now - Account::ROTATION_GRACE)
      assert @account.lease_exhausted?(now)
    end

    test "a fresh token from GitHub starts with no lease" do
      @account.update!(token_lent_at: 1.hour.ago, token_leased_until: 1.minute.from_now, token_revoked_at: 1.minute.ago)
      @account.assign_fresh_token("gho_fresh")

      assert_equal [ "gho_fresh", nil, nil, nil ],
                   [ @account.token, @account.token_lent_at, @account.token_leased_until, @account.token_revoked_at ]
    end

    test "a fresh token retires the lent token until its lease and grace run out" do
      now = Time.current.change(usec: 0)
      @account.update!(token: "gho_lent", token_lent_at: now - 1.hour, token_leased_until: now + 5.minutes)

      @account.assign_fresh_token("gho_fresh")
      @account.save!

      due_at = now + 5.minutes + Account::ROTATION_GRACE
      assert_equal [ { "token" => "gho_lent", "revoke_after" => due_at.iso8601 } ], @account.reload.retired_tokens
      assert_equal due_at, @account.retired_tokens_due_at
      assert_equal [ @account ], Account.retirement_due(due_at).to_a
      assert_empty Account.retirement_due(due_at - 1.second)

      @account.update!(token_lent_at: now, token_leased_until: now + Account::LEASE_DURATION)
      @account.assign_fresh_token("gho_second")
      assert_equal %w[gho_lent gho_fresh], @account.retired_tokens.map { |entry| entry["token"] }
      assert_equal due_at, @account.retired_tokens_due_at
    end

    test "a fresh token retires nothing when the old one was never lent or is the same" do
      @account.assign_fresh_token("gho_fresh")
      assert_nil @account.retired_tokens

      @account.update!(token_lent_at: Time.current, token_leased_until: 1.minute.from_now)
      @account.assign_fresh_token("gho_fresh")
      assert_nil @account.retired_tokens
    end

    test "the same token from GitHub keeps its lease so it is still rotated on time" do
      lent_at = 1.hour.ago.change(usec: 0)
      leased_until = 1.minute.from_now.change(usec: 0)
      @account.update!(token: "gho_lent", token_lent_at: lent_at, token_leased_until: leased_until,
                       token_revoked_at: 1.minute.ago)

      @account.assign_fresh_token("gho_lent")

      assert_equal [ "gho_lent", lent_at, leased_until, nil ],
                   [ @account.token, @account.token_lent_at, @account.token_leased_until, @account.token_revoked_at ]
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
