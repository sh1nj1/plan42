require "test_helper"

module CollavreGithub
  class GithubPrChannelTest < ActiveSupport::TestCase
    setup do
      # NOTE: collavre_topics(:one) fixture does not exist; create inline.
      @user = Collavre::User.find_by!(email: "one@example1.com")
      @creative = Collavre::Creative.create!(description: "Test", user: @user)
      @topic = Collavre::Topic.create!(name: "T", creative: @creative, user: @user)
      @channel = GithubPrChannel.create!(
        topic: @topic,
        config: { "repo_full_name" => "owner/repo", "pr_number" => 42 }
      )
    end

    test "handle returns InjectedMessage for issue_comment.created" do
      payload = {
        "action" => "created",
        "comment" => {
          "id" => 1001,
          "body" => "please fix typo",
          "html_url" => "https://github.com/owner/repo/pull/42#issuecomment-1001",
          "user" => { "login" => "alice", "type" => "User", "id" => 7 }
        },
        "issue" => { "number" => 42, "pull_request" => {} },
        "repository" => { "full_name" => "owner/repo" }
      }

      result = @channel.handle(event: "issue_comment", payload: payload)
      assert_kind_of Collavre::Channel::InjectedMessage, result
      assert_includes result.message, "alice"
      assert_includes result.message, "please fix typo"
      assert_equal "PR #42", result.label
      assert_equal "https://github.com/owner/repo/pull/42", result.link
    end

    test "handle returns nil when action is not created" do
      payload = {
        "action" => "edited",
        "comment" => { "body" => "x", "user" => { "login" => "a", "type" => "User" } },
        "issue" => { "number" => 42, "pull_request" => {} },
        "repository" => { "full_name" => "owner/repo" }
      }
      assert_nil @channel.handle(event: "issue_comment", payload: payload)
    end

    test "handle returns nil when issue has no pull_request (plain issue)" do
      payload = {
        "action" => "created",
        "comment" => { "body" => "x", "user" => { "login" => "a", "type" => "User" } },
        "issue" => { "number" => 42 },
        "repository" => { "full_name" => "owner/repo" }
      }
      assert_nil @channel.handle(event: "issue_comment", payload: payload)
    end

    test "handle returns InjectedMessage for pull_request_review_comment.created" do
      payload = {
        "action" => "created",
        "comment" => {
          "id" => 2002,
          "body" => "rename this var",
          "path" => "app/foo.rb",
          "line" => 42,
          "html_url" => "https://github.com/owner/repo/pull/42#discussion_r2002",
          "user" => { "login" => "bob", "type" => "User", "id" => 8 }
        },
        "pull_request" => { "number" => 42 },
        "repository" => { "full_name" => "owner/repo" }
      }
      result = @channel.handle(event: "pull_request_review_comment", payload: payload)
      assert_kind_of Collavre::Channel::InjectedMessage, result
      assert_includes result.message, "bob"
      assert_includes result.message, "app/foo.rb"
      assert_includes result.message, "rename this var"
    end

    test "handle returns InjectedMessage for pull_request_review.submitted with body" do
      payload = {
        "action" => "submitted",
        "review" => {
          "id" => 3003,
          "state" => "changes_requested",
          "body" => "Overall LGTM but please address comments.",
          "html_url" => "https://github.com/owner/repo/pull/42#pullrequestreview-3003",
          "user" => { "login" => "carol", "type" => "User", "id" => 9 }
        },
        "pull_request" => { "number" => 42 },
        "repository" => { "full_name" => "owner/repo" }
      }
      result = @channel.handle(event: "pull_request_review", payload: payload)
      assert_kind_of Collavre::Channel::InjectedMessage, result
      assert_includes result.message, "carol"
      assert_includes result.message, "changes_requested"
      assert_includes result.message, "Overall LGTM"
    end

    test "handle returns nil for pull_request_review.submitted with empty body" do
      payload = {
        "action" => "submitted",
        "review" => {
          "state" => "approved",
          "body" => "",
          "user" => { "login" => "carol", "type" => "User" }
        },
        "pull_request" => { "number" => 42 },
        "repository" => { "full_name" => "owner/repo" }
      }
      assert_nil @channel.handle(event: "pull_request_review", payload: payload)
    end

    test "handle returns closing InjectedMessage on pull_request.closed (merged) without detaching and sets pr_state=merged" do
      payload = {
        "action" => "closed",
        "pull_request" => { "number" => 42, "merged" => true, "html_url" => "https://github.com/owner/repo/pull/42" },
        "repository" => { "full_name" => "owner/repo" }
      }
      result = @channel.handle(event: "pull_request", payload: payload)
      assert_kind_of Collavre::Channel::InjectedMessage, result
      assert_includes result.message, "merged"
      # Badge carries the state; the chip label itself must stay clean.
      assert_equal "PR #42", result.label
      # Detach is now performed by the webhook controller after inject_into_topic!,
      # so handle() alone must NOT detach.
      assert_predicate @channel.reload, :active?
      assert_equal "merged", @channel.pr_state
    end

    test "handle returns nil when comment author matches ignore_actor_logins" do
      @channel.update!(config: @channel.config.merge("ignore_actor_logins" => [ "my-bot" ]))
      payload = {
        "action" => "created",
        "comment" => { "body" => "noise", "user" => { "login" => "my-bot", "type" => "Bot" } },
        "issue" => { "number" => 42, "pull_request" => {} },
        "repository" => { "full_name" => "owner/repo" }
      }
      assert_nil @channel.handle(event: "issue_comment", payload: payload)
    end

    test "ensures the channel bot user exists when seeds were not run" do
      Collavre::User.where(email: Collavre::Channel::BOT_EMAIL).destroy_all

      payload = {
        "action" => "created",
        "comment" => { "id" => 999, "body" => "hi", "user" => { "login" => "alice", "type" => "User" } },
        "issue" => { "number" => 42, "pull_request" => {} },
        "repository" => { "full_name" => "owner/repo" }
      }

      result = @channel.handle(event: "issue_comment", payload: payload)
      assert_kind_of Collavre::Channel::InjectedMessage, result
      assert_equal Collavre::Channel::BOT_EMAIL, result.speaker.email
    end

    test "handle returns closing InjectedMessage on pull_request.closed (not merged) without detaching and sets pr_state=closed_without_merge" do
      payload = {
        "action" => "closed",
        "pull_request" => { "number" => 42, "merged" => false, "html_url" => "https://github.com/owner/repo/pull/42" },
        "repository" => { "full_name" => "owner/repo" }
      }
      result = @channel.handle(event: "pull_request", payload: payload)
      assert_includes result.message, "closed"
      assert_equal "PR #42", result.label
      # Detach is now performed by the webhook controller after inject_into_topic!.
      assert_predicate @channel.reload, :active?
      assert_equal "closed_without_merge", @channel.pr_state
    end

    test "pr_state defaults to open when config has no pr_state" do
      assert_equal "open", @channel.pr_state
    end

    test "pr_state= rejects values outside PR_STATES" do
      assert_raises(ArgumentError) { @channel.pr_state = "merged_" }
      assert_raises(ArgumentError) { @channel.pr_state = "" }
      assert_raises(ArgumentError) { @channel.pr_state = nil }
      # Reader stays at the safe default; no garbage written.
      assert_equal "open", @channel.pr_state
    end

    test "default_label and default_link derive from config without any webhook event" do
      fresh = GithubPrChannel.create!(
        topic: @topic,
        config: { "repo_full_name" => "owner/repo", "pr_number" => 7 }
      )
      assert_nil fresh.latest_label
      assert_nil fresh.latest_link
      assert_equal "PR #7", fresh.default_label
      assert_equal "https://github.com/owner/repo/pull/7", fresh.default_link
    end

    test "pr_state= persists each whitelisted value via the config writer" do
      CollavreGithub::GithubPrChannel::PR_STATES.each do |s|
        @channel.pr_state = s
        @channel.save!
        assert_equal s, @channel.reload.pr_state
      end
    end

    test "destroy broadcasts a channel chip refresh" do
      broadcasts = []
      callback = ->(*args, **kwargs) { broadcasts << [ args, kwargs ] }

      Collavre::CommentsPresenceChannel.stub(:broadcast_channel_chips_changed, callback) do
        @channel.destroy!
      end

      assert_equal [ [ [ @creative.id ], { topic_id: @topic.id } ] ], broadcasts
    end

    test "repository name collision preserves the active monitor" do
      canonical = GithubPrChannel.create!(
        topic: @topic,
        state: :detached,
        dismissed_at: 1.hour.ago,
        config: { "repo_full_name" => "owner/renamed", "pr_number" => 42 }
      )

      result = @channel.synchronize_repository_name!("owner/renamed")

      assert_equal @channel, result
      assert_predicate @channel.reload, :active?
      assert_nil @channel.dismissed_at
      assert_equal "owner/renamed", @channel.repo_full_name
      assert_not GithubPrChannel.exists?(canonical.id)
    end

    test "repository name collision preserves a detached visible monitor" do
      @channel.update!(state: :detached)
      canonical = GithubPrChannel.create!(
        topic: @topic,
        state: :detached,
        dismissed_at: 1.hour.ago,
        config: { "repo_full_name" => "owner/renamed", "pr_number" => 42 }
      )

      result = @channel.synchronize_repository_name!("owner/renamed")

      assert_equal @channel, result
      assert_predicate @channel.reload, :detached?
      assert_nil @channel.dismissed_at
      assert_equal "owner/renamed", @channel.repo_full_name
      assert_not GithubPrChannel.exists?(canonical.id)
    end

    test "repository name collision rolls back survivor deletion when canonical update fails" do
      canonical = GithubPrChannel.create!(
        topic: @topic,
        state: :detached,
        dismissed_at: 1.hour.ago,
        config: { "repo_full_name" => "owner/renamed", "pr_number" => 42 }
      )
      broadcasts = []
      callback = ->(*args, **kwargs) { broadcasts << [ args, kwargs ] }
      failure = ->(*) { raise ActiveRecord::RecordInvalid, @channel }

      Collavre::CommentsPresenceChannel.stub(:broadcast_channel_chips_changed, callback) do
        @channel.stub(:update!, failure) do
          assert_raises(ActiveRecord::RecordInvalid) do
            @channel.synchronize_repository_name!("owner/renamed")
          end
        end
      end

      assert GithubPrChannel.exists?(canonical.id)
      assert_equal "owner/repo", @channel.reload.repo_full_name
      assert_empty broadcasts
    end

    test "attached message adds a polling notice only on a localhost install" do
      assert_not_includes @channel.attached_message.message, I18n.t("collavre_github.channel.pr.polling_notice")

      Rails.application.config.action_mailer.stub(:default_url_options, { host: "localhost", port: 3792 }) do
        message = @channel.attached_message.message

        assert message.start_with?(I18n.t("collavre_github.channel.pr.attached_message", label: "PR #42", url: @channel.pr_url))
        assert message.end_with?(I18n.t("collavre_github.channel.pr.polling_notice"))
      end
    end
  end
end
