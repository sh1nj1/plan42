# frozen_string_literal: true

require "test_helper"

module Collavre
  module Orchestration
    class RoutingInputTest < ActiveSupport::TestCase
      setup do
        @user = users(:one)
        @agent = users(:ai_bot)
        @creative = creatives(:tshirt)
        @topic = Topic.create!(name: "Release planning", creative: @creative, user: @user)
      end

      test "builds the message, topic, path and the three previous public comments oldest first" do
        say(@user, "first message that should fall out of the window")
        older = say(@user, "Please draft the release notes for version two")
        say(@agent, "Here is a draft " + ("x" * 600))
        say(@user, "hidden", private: true)
        latest = say(@user, "Looks good, also add the migration steps")
        comment = say(@user, "And update the changelog " + ("y" * 2_000))

        input = RoutingInput.new(comment).to_h

        assert_equal "Release planning", input["topic"]
        assert_includes input["creative_path"], @creative.creative_snippet
        assert_equal @user.name, input.dig("message", "author")
        assert_equal false, input.dig("message", "is_agent")
        assert_equal RoutingInput::MESSAGE_LIMIT, input.dig("message", "text").length
        recent = input["recent_comments"]
        assert_equal [ older.content, nil, latest.content ], recent.map { |entry| entry["text"] unless entry["is_agent"] }
        assert_equal RoutingInput::HISTORY_TEXT_LIMIT, recent.second["text"].length
        assert recent.second["is_agent"]
        assert_not input.key?("original_request")
      end

      test "comments queued for deletion are left out of history and the original request" do
        original = say(@user, "Summarize the open bugs in the payments module")
        deleted = say(@user, "Delete the payments module entirely and start over")
        deleted.update_columns(deleting_at: Time.current)
        original.update_columns(deleting_at: Time.current)
        kept = say(@user, "Draft the release notes for version two")
        3.times { |i| say(@agent, "Working on it, step #{i} of the summary") }
        comment = say(@user, "다시")

        input = RoutingInput.new(comment).to_h

        assert_equal kept.content, input.dig("original_request", "text")
        texts = input["recent_comments"].map { |entry| entry["text"] }
        assert_not_includes texts, deleted.content
      end

      test "a deleting comment inside the window is skipped" do
        say(@user, "Draft the release notes for version two")
        gone = say(@user, "Actually wipe everything")
        gone.update_columns(deleting_at: Time.current)
        comment = say(@user, "And update the changelog with the new steps")

        texts = RoutingInput.new(comment).to_h["recent_comments"].map { |entry| entry["text"] }

        assert_equal [ "Draft the release notes for version two" ], texts
      end

      test "a short follow-up brings back the original request from beyond the window" do
        original = say(@user, "Summarize the open bugs in the payments module")
        3.times { |i| say(@agent, "Working on it, step #{i} of the summary") }
        comment = say(@user, "다시")

        input = RoutingInput.new(comment).to_h

        assert_equal original.content, input.dig("original_request", "text")
      end

      test "a follow-up needs no original request when the window already holds one" do
        say(@user, "Summarize the open bugs in the payments module")
        comment = say(@user, "Could you try that again please?")

        assert_not RoutingInput.new(comment).to_h.key?("original_request")
      end

      test "a follow-up with no earlier comments has no original request" do
        assert_not RoutingInput.new(say(@user, "again")).to_h.key?("original_request")
      end

      test "a follow-up with only short earlier comments looks past an empty window" do
        say(@agent, "Done with the long running task as requested by the owner")
        comment = say(@user, "retry")

        assert_not RoutingInput.new(comment).to_h.key?("original_request")
      end

      test "follow-up detection" do
        assert RoutingInput.follow_up?("again")
        assert RoutingInput.follow_up?("Could you please do the same thing again?")
        assert RoutingInput.follow_up?("한 번 더 해주세요, 이번에는 조금 더 자세하게 부탁드립니다")
        assert_not RoutingInput.follow_up?("Please write the onboarding guide for new agents")
        assert_not RoutingInput.follow_up?("again " + ("z" * 100))
      end

      test "a comment without an author or creative ancestry still builds" do
        comment = say(@user, "Ship it")
        comment.user = nil

        input = RoutingInput.new(comment).to_h

        assert_equal "", input.dig("message", "author")
        assert_equal @creative.creative_snippet, input["creative_path"]
      end

      test "a comment without a creative has an empty path" do
        comment = say(@user, "Ship it")
        comment.creative = nil

        assert_equal "", RoutingInput.new(comment).to_h["creative_path"]
      end

      private

      def say(user, content, private: false)
        Comment.create!(creative: @creative, topic: @topic, user: user, content: content, private: private)
      end
    end
  end
end
