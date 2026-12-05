# frozen_string_literal: true

require_relative "../../test_helper"

module CollavreGithub
  class TokenRefreshingClientTest < ActiveSupport::TestCase
    setup do
      @account = create_github_account(create_user(email: "refresh@example.com"), token: "gho_old")
      @client = Client.new(@account)
    end

    test "retries once with the stored token after a rotation" do
      Account.find(@account.id).update!(token: "gho_new")
      stub_request(:get, "https://api.github.com/repos/acme/app/pulls/1")
        .with(headers: { "Authorization" => "token gho_old" }).to_return(status: 401)
      fresh = stub_request(:get, "https://api.github.com/repos/acme/app/pulls/1")
        .with(headers: { "Authorization" => "token gho_new" })
        .to_return(status: 200, body: { number: 1 }.to_json, headers: { "Content-Type" => "application/json" })

      assert_equal 1, @client.pull_request_details("acme/app", 1)[:number]
      assert_requested fresh
    end

    test "reads the stored token under the row lock rotation holds" do
      Account.find(@account.id).update!(token: "gho_new")
      stub_request(:get, "https://api.github.com/user").with(headers: { "Authorization" => "token gho_old" })
        .to_return(status: 401)
      stub_request(:get, "https://api.github.com/user").with(headers: { "Authorization" => "token gho_new" })
        .to_return(status: 200, body: { login: "me" }.to_json, headers: { "Content-Type" => "application/json" })
      relation_locks = []
      original = Account.method(:lock)
      Account.stub(:lock, ->(*args) { relation_locks << args; original.call(*args) }) do
        proxy = TokenRefreshingClient.new(Octokit::Client.new(access_token: "gho_old"), @account)
        assert_equal "me", proxy.user[:login]
      end

      assert_equal 1, relation_locks.size
    end

    test "gives up when the stored token is unchanged" do
      stub = stub_request(:get, "https://api.github.com/repos/acme/app/pulls/1").to_return(status: 401)

      assert_nil @client.pull_request_details("acme/app", 1)
      assert_requested stub, times: 1
    end

    test "gives up for an account that is gone or unsaved" do
      proxy = TokenRefreshingClient.new(Octokit::Client.new(access_token: "gho_x"), Account.new(token: "gho_x"))
      stub_request(:get, "https://api.github.com/user").to_return(status: 401)
      assert_raises(Octokit::Unauthorized) { proxy.user }

      @account.destroy!
      proxy = TokenRefreshingClient.new(Octokit::Client.new(access_token: "gho_old"), @account)
      assert_raises(Octokit::Unauthorized) { proxy.user }
      assert proxy.respond_to?(:user)
    end
  end
end
