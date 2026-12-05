# frozen_string_literal: true

require_relative "../../test_helper"

module CollavreGithub
  class TokenRotationTest < ActiveSupport::TestCase
    RESET_URL = "https://api.github.com/applications/client-123/token"

    setup do
      @account = create_github_account(create_user(email: "rotate@example.com"), token: "gho_old")
      @now = Time.current.change(usec: 0)
      @account.update!(token_lent_at: @now - 1.hour, token_leased_until: @now - Account::ROTATION_GRACE - 1.minute)
      @settings = { github_client_id: "client-123", github_client_secret: "secret-456" }
    end

    test "resets a due token and ends the lease" do
      stub = stub_request(:patch, RESET_URL)
        .with(basic_auth: [ "client-123", "secret-456" ], body: { access_token: "gho_old" }.to_json)
        .to_return(status: 200, body: { token: "gho_new" }.to_json, headers: { "Content-Type" => "application/json" })

      assert_equal :rotated, rotate

      assert_requested stub
      @account.reload
      assert_equal [ "gho_new", nil, nil, @now ],
                   [ @account.token, @account.token_lent_at, @account.token_leased_until, @account.token_rotated_at ]
    end

    test "uses the configured API endpoint" do
      @settings[:github_api_endpoint] = "https://ghe.example.com/api/v3/"
      stub = stub_request(:patch, "https://ghe.example.com/api/v3/applications/client-123/token")
        .to_return(status: 200, body: { token: "gho_new" }.to_json, headers: { "Content-Type" => "application/json" })

      assert_equal :rotated, rotate
      assert_requested stub
    end

    test "falls back to Rails credentials for the OAuth app" do
      @settings = {}
      credentials = { github: { client_id: "client-123", client_secret: "secret-456" } }
      stub = stub_request(:patch, RESET_URL).with(basic_auth: [ "client-123", "secret-456" ])
        .to_return(status: 200, body: { token: "gho_new" }.to_json, headers: { "Content-Type" => "application/json" })

      Rails.application.credentials.stub(:dig, ->(*path) { credentials.dig(*path) }) { assert_equal :rotated, rotate }
      assert_requested stub
    end

    test "marks the account for reconnect when GitHub no longer knows the token" do
      stub_request(:patch, RESET_URL).to_return(status: 404, body: { message: "Not Found" }.to_json,
                                                headers: { "Content-Type" => "application/json" })

      assert_equal :revoked, rotate

      @account.reload
      assert_equal [ "gho_old", nil, nil, @now ],
                   [ @account.token, @account.token_lent_at, @account.token_leased_until, @account.token_revoked_at ]
      assert @account.reconnect_required?
    end

    test "leaves the lease for a retry when GitHub fails otherwise" do
      stub_request(:patch, RESET_URL).to_return(status: 500)

      assert_raises(Octokit::InternalServerError) { rotate }
      assert_not_nil @account.reload.token_leased_until
    end

    test "skips an account whose lease was extended meanwhile" do
      Account.where(id: @account.id).update_all(token_leased_until: @now + 10.minutes)

      assert_equal :skipped, rotate
      assert_not_requested :patch, RESET_URL
    end

    test "revokes retired tokens whose lease ran out and keeps the rest" do
      @account.assign_retired_tokens([
        { "token" => "gho_due", "revoke_after" => (@now - 1.minute).iso8601 },
        { "token" => "gho_gone", "revoke_after" => @now.iso8601 },
        { "token" => "gho_flaky", "revoke_after" => @now.iso8601 },
        { "token" => "gho_later", "revoke_after" => (@now + 5.minutes).iso8601 }
      ])
      @account.save!
      due = stub_delete("gho_due", 204)
      stub_delete("gho_gone", 404)
      stub_delete("gho_flaky", 500)

      assert_equal 2, revoke_retired

      assert_requested due
      @account.reload
      assert_equal %w[gho_flaky gho_later], @account.retired_tokens.map { |entry| entry["token"] }
      assert_equal @now, @account.retired_tokens_due_at
      assert_equal "gho_old", @account.token
    end

    test "clears the retired tokens once all are revoked" do
      @account.assign_retired_tokens([ { "token" => "gho_due", "revoke_after" => @now.iso8601 } ])
      @account.save!
      stub_delete("gho_due", 204)

      assert_equal 0, revoke_retired

      @account.reload
      assert_equal [ nil, nil ], [ @account.retired_tokens, @account.retired_tokens_due_at ]
    end

    private

    def stub_delete(token, status)
      stub_request(:delete, RESET_URL).with(basic_auth: [ "client-123", "secret-456" ], body: { access_token: token }.to_json)
        .to_return(status: status, body: status == 204 ? "" : { message: "x" }.to_json,
                   headers: { "Content-Type" => "application/json" })
    end

    def revoke_retired
      Collavre::IntegrationSettings::Resolver.stub(:get, ->(key) { @settings[key] }) do
        TokenRotation.revoke_retired(@account, now: @now)
      end
    end

    def rotate
      Collavre::IntegrationSettings::Resolver.stub(:get, ->(key) { @settings[key] }) do
        TokenRotation.call(@account, now: @now)
      end
    end
  end
end
