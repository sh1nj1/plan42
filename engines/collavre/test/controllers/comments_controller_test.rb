require "test_helper"
require "json"

class CommentsControllerTest < ActionDispatch::IntegrationTest
  setup do
    Collavre::Kollavy.seed!
    @user = users(:one)
    @creative = creatives(:tshirt)
    @user.update!(email_verified_at: Time.current)
    post session_path, params: { email: @user.email, password: "password" }
  end

  test "quote destination opens the source chat after a move" do
    source = Comment.create!(creative: @creative, user: @user, content: "Original")
    reply = Comment.create!(creative: @creative, user: @user, content: "> Original", quoted_comment: source)
    path = quote_destination_creative_comment_path(@creative, reply)

    get path, params: { source_id: source.id }
    assert_response :no_content

    other_chat = Creative.create!(user: @user, description: "Other chat")
    source.update!(creative: other_chat)

    get path, params: { source_id: source.id }
    assert_response :ok
    assert_equal creatives_path(id: other_chat.id, comment_id: source.id), response.parsed_body["url"]

    get path, params: { source_id: reply.id }
    assert_response :not_found
  end

  test "quote destination checks comment visibility and creative access" do
    other_chat = Creative.create!(user: users(:two), description: "Other chat")
    source = Comment.create!(creative: other_chat, user: users(:two), content: "Original")
    reply = Comment.create!(creative: @creative, user: @user, content: "> Original", quoted_comment: source)
    path = quote_destination_creative_comment_path(@creative, reply)

    get path, params: { source_id: source.id }
    assert_response :not_found

    CreativeShare.create!(creative: other_chat, user: @user, shared_by: users(:two), permission: :read)
    source.update!(private: true)

    get path, params: { source_id: source.id }
    assert_response :not_found
  end

  private

  # Helper to ensure users(:two) has at least read access to the creative
  def grant_read_access_to_other_user(creative = @creative, user: users(:two), permission: :read)
    user.update!(email_verified_at: Time.current) unless user.email_verified_at?
    share = CreativeShare.find_by(creative: creative, user: user)
    if share
      share.update!(permission: permission) if share.permission.to_s < permission.to_s
    else
      CreativeShare.create!(creative: creative, user: user, shared_by: @user, permission: permission)
    end
  end

  public

  test "History topic renders change sets and rejects comments" do
    Collavre::Creatives::History.track(actor: @user, origin: :tool, anchor: @creative, anchor_source: :explicit) do
      @creative.update!(progress: 0.75)
    end
    history_topic = @creative.reload.history_topic

    get creative_comments_path(@creative), params: { topic_id: history_topic.id }

    assert_response :success
    assert_select ".creative-history-item", count: 1
    assert_select ".creative-history-revert, .creative-history-split", count: 0
    assert_select "details.creative-history-detail:not([open])", count: 1
    get creative_change_set_path(@creative, Collavre::CreativeChangeSet.order(:id).last)
    assert_response :success
    assert_select ".creative-history-revert", count: 1
    assert_select ".creative-history-diff > .creative-history-split", count: 1
    assert_select ".creative-history-inline, .creative-history-diff details", count: 0
    assert_select ".creative-history-split th[scope='col']", text: I18n.t("collavre.creative_history.before")
    assert_select ".creative-history-split th[scope='col']", text: I18n.t("collavre.creative_history.after")

    assert_no_difference("Comment.count") do
      post creative_comments_path(@creative),
           params: { comment: { topic_id: history_topic.id, content: "not allowed" } }, as: :json
    end
    assert_response :forbidden
    assert_equal I18n.t("collavre.creative_history.read_only"), response.parsed_body["error"]
  end

  test "History split diff escapes markdown and renders context gaps" do
    before_lines = Array.new(30) { |index| "line #{index}" }
    after_lines = before_lines.dup
    before_lines[15] = "<script>alert('before')</script>"
    after_lines[15] = "<img src=x onerror=alert('after')>"
    snapshot = Collavre::Creatives::History.snapshot(@creative).merge("content_type" => "markdown")
    change_set = Collavre::CreativeChangeSet.create!(
      anchor_creative: @creative, anchor_source: "view_root", user: @user,
      actor_kind: "human", origin: "editor", status: "applied"
    )
    change_set.creative_changes.create!(
      creative: @creative, operation: "update",
      before: snapshot.merge("markdown_source" => before_lines.join("\n")),
      after: snapshot.merge("markdown_source" => after_lines.join("\n")), position: 0
    )

    get creative_change_set_path(@creative, change_set)

    assert_response :success
    assert_select ".creative-history-diff > .creative-history-split" do
      assert_select "script, img", count: 0
      assert_select ".diff-changed td:first-child", text: before_lines[15]
      assert_select ".diff-changed td:last-child", text: after_lines[15]
      assert_select ".diff-gap td[colspan='2']", text: I18n.t("collavre.creative_history.skipped_lines", count: 12)
      assert_select ".diff-gap", count: 2
    end
  end

  test "History keeps JSON snapshots out of the distinct change set query" do
    Collavre::Creatives::History.track(actor: @user, origin: :tool, anchor: @creative) do
      @creative.update!(progress: 0.75)
    end
    history_topic = @creative.reload.history_topic
    history_queries = []
    subscriber = lambda do |_name, _start, _finish, _id, payload|
      sql = payload[:sql].to_s
      history_queries << sql if sql.include?("SELECT DISTINCT") && sql.include?('FROM "creative_change_sets"')
    end

    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
      get creative_comments_path(@creative), params: { topic_id: history_topic.id }
    end

    assert_response :success
    assert_not_empty history_queries
    history_queries.each do |query|
      assert_not_includes query, '"creative_changes"."before"'
      assert_not_includes query, '"creative_changes"."after"'
    end
  end

  test "History hides revert and restore controls from a read-only viewer" do
    Collavre::Creatives::History.track(actor: @user, origin: :tool, anchor: @creative) do
      @creative.update!(progress: 0.75)
    end
    history_topic = @creative.reload.history_topic
    viewer = users(:two)
    grant_read_access_to_other_user(@creative, user: viewer)
    delete session_path
    post session_path, params: { email: viewer.email, password: "password" }

    get creative_comments_path(@creative), params: { topic_id: history_topic.id }

    assert_response :success
    assert_select ".creative-history-item", count: 1
    assert_select ".creative-history-revert", count: 0
    assert_select ".creative-history-restore", count: 0
  end

  test "History renders approval and rejection controls for a draft" do
    snapshot = Collavre::Creatives::History.snapshot(@creative)
    draft = Collavre::CreativeChangeSet.create!(
      anchor_creative: @creative, anchor_source: "agent_topic", user: users(:ai_bot),
      actor_kind: "agent", origin: "tool", status: "draft"
    )
    draft.creative_changes.create!(
      creative: @creative, operation: "update", before: snapshot,
      after: snapshot.merge("description" => "Proposed"), position: 0
    )
    history_topic = @creative.reload.history_topic

    get creative_comments_path(@creative), params: { topic_id: history_topic.id }

    assert_response :success
    assert_select ".approve-comment-btn, .deny-comment-btn", count: 0
    get creative_change_set_path(@creative, draft)
    assert_response :success
    assert_select ".creative-history-split", count: 1
    assert_select ".approve-comment-btn[data-mode='approve']", text: I18n.t("collavre.creative_history.approve")
    assert_select ".deny-comment-btn[data-mode='reject']", text: I18n.t("collavre.creative_history.reject")
    assert_select ".creative-history-revert", count: 0
  end

  test "History hides draft actions from a read-only viewer" do
    snapshot = Collavre::Creatives::History.snapshot(@creative)
    draft = Collavre::CreativeChangeSet.create!(
      anchor_creative: @creative, anchor_source: "agent_topic", user: users(:ai_bot),
      actor_kind: "agent", origin: "tool", status: "draft"
    )
    draft.creative_changes.create!(
      creative: @creative, operation: "update", before: snapshot,
      after: snapshot.merge("description" => "Proposed"), position: 0
    )
    history_topic = @creative.reload.history_topic
    viewer = users(:two)
    grant_read_access_to_other_user(@creative, user: viewer)
    delete session_path
    post session_path, params: { email: viewer.email, password: "password" }

    get creative_comments_path(@creative), params: { topic_id: history_topic.id }

    assert_response :success
    assert_select ".approve-comment-btn", count: 0
    assert_select ".deny-comment-btn", count: 0
    assert_select ".creative-history-state", text: I18n.t("collavre.creative_history.pending_review")
  end

  test "linked Creatives use the origin History topic while preserving the linked history scope" do
    linked = Collavre::Creative.create!(user: @user, origin: @creative)
    Collavre::Creatives::History.track(actor: @user, origin: :tool, anchor: linked, anchor_source: :explicit) do
      @creative.update!(progress: 0.75)
    end
    history_topic = @creative.reload.history_topic

    assert_equal history_topic, linked.history_topic
    assert_nil linked.topics.find_by(name: Collavre::Creative::HISTORY_TOPIC_NAME)

    get creative_comments_path(linked), params: { topic_id: history_topic.id }

    assert_response :success
    assert_select ".creative-history-item", count: 1
  end

  test "History rejects a foreign private linked placement whose origin is readable" do
    foreign_parent = Collavre::Creative.create!(description: "Private", user: users(:two))
    linked = Collavre::Creative.create!(user: users(:two), parent: foreign_parent, origin: @creative)
    history_topic = @creative.history_topic

    get creative_comments_path(linked), params: { topic_id: history_topic.id }

    assert_response :forbidden
  end

  test "hard deletion is recorded without offering a lossy restore" do
    child = Collavre::Creative.create!(description: "Disposable", user: @user, parent: @creative)
    Collavre::Creatives::History.track(actor: @user, origin: :editor, anchor: @creative) { child.destroy! }
    history_topic = @creative.reload.history_topic

    get creative_comments_path(@creative), params: { topic_id: history_topic.id }

    assert_response :success
    assert_select ".creative-history-item", count: 1
    assert_select ".creative-history-revert", count: 0
    get creative_change_set_path(@creative, Collavre::CreativeChangeSet.order(:id).last)
    assert_response :success
    assert_select ".creative-history-state", text: I18n.t("collavre.creative_history.irreversible")
  end

  test "History topic paginates beyond the newest twenty change sets" do
    snapshot = Collavre::Creatives::History.snapshot(@creative)
    sets = 21.times.map do |index|
      change_set = Collavre::CreativeChangeSet.create!(
        anchor_creative: @creative, anchor_source: "explicit", user: @user,
        actor_kind: "human", origin: "editor", status: "applied", applied_at: Time.current
      )
      change_set.creative_changes.create!(
        creative: @creative, operation: "update", before: snapshot,
        after: snapshot.merge("description" => "Version #{index}"), position: 0
      )
      change_set
    end
    history_topic = @creative.reload.history_topic

    get creative_comments_path(@creative), params: { topic_id: history_topic.id }
    assert_response :success
    assert_select ".creative-history-item", count: 20
    oldest_visible_id = sets.second.id

    get creative_comments_path(@creative), params: { topic_id: history_topic.id, before_id: oldest_visible_id }
    assert_response :success
    assert_select ".creative-history-item", count: 1
    assert_select ".creative-history-list", count: 0
    assert_select ".creative-history-item[data-change-set-id='#{sets.first.id}']", count: 1

    get creative_comments_path(@creative), params: { topic_id: history_topic.id, after_id: sets.last.id }
    assert_response :success
    assert_select ".creative-history-item", count: 0
  end

  test "History pagination scans past an invisible page" do
    snapshot = Collavre::Creatives::History.snapshot(@creative)
    visible = Collavre::CreativeChangeSet.create!(
      anchor_creative: @creative, anchor_source: "explicit", user: @user,
      actor_kind: "human", origin: "editor", status: "applied", applied_at: Time.current
    )
    visible.creative_changes.create!(
      creative: @creative, operation: "update", before: snapshot,
      after: snapshot.merge("description" => "Visible history"), position: 0
    )
    foreign = Collavre::Creative.create!(description: "Foreign", user: users(:two))
    foreign_snapshot = Collavre::Creatives::History.snapshot(foreign)
    20.times do |index|
      hidden = Collavre::CreativeChangeSet.create!(
        anchor_creative: @creative, anchor_source: "explicit", user: users(:two),
        actor_kind: "human", origin: "editor", status: "applied", applied_at: Time.current
      )
      hidden.creative_changes.create!(
        creative: @creative, operation: "update", before: snapshot,
        after: snapshot, position: 0
      ).update_columns(creative_id: foreign.id, previous_parent_id: @creative.id)
      hidden.update_column(:summary, "Hidden #{index}")
    end
    history_topic = @creative.reload.history_topic

    get creative_comments_path(@creative), params: { topic_id: history_topic.id }

    assert_response :success
    assert_select ".creative-history-item", count: 1
    assert_select ".creative-history-item[data-change-set-id='#{visible.id}']", count: 1
  end

  test "merge rejects comments from different topics" do
    first_topic = @creative.topics.create!(name: "First merge topic", user: @user)
    second_topic = @creative.topics.create!(name: "Second merge topic", user: @user)
    first = @creative.comments.create!(content: "First merge comment", user: @user, topic: first_topic)
    second = @creative.comments.create!(content: "Second merge comment", user: @user, topic: second_topic)

    Collavre::MergeCommentsJob.stub(:perform_later, ->(*) { flunk("merge job should not be enqueued") }) do
      post merge_creative_comments_path(@creative), params: { comment_ids: [ first.id, second.id ] }, as: :json
    end

    assert_response :unprocessable_entity
    assert_equal I18n.t("collavre.comments.merge.same_topic_required"), response.parsed_body["error"]
  end

  test "index renders version navigator only for comments with versions" do
    with_versions = @creative.comments.create!(content: "has versions", user: @user)
    Collavre::CommentVersion.create!(comment: with_versions, content: "v1", version_number: 1)
    Collavre::CommentVersion.create!(comment: with_versions, content: "v2", version_number: 2)
    without_versions = @creative.comments.create!(content: "no versions", user: @user)

    get creative_comments_path(@creative)
    assert_response :success

    assert_includes @response.body,
                    "data-comment-version-comment-id-value=\"#{with_versions.id}\"",
                    "expected version navigator for comment WITH versions"
    assert_not_includes @response.body,
                        "data-comment-version-comment-id-value=\"#{without_versions.id}\"",
                        "expected no version navigator for comment WITHOUT versions"
  end

  test "topic-filtered index keeps legacy fallback receipts in the rendered topic" do
    reader = users(:two)
    grant_read_access_to_other_user(user: reader)
    first_topic = @creative.topics.create!(name: "First receipts", user: @user)
    second_topic = @creative.topics.create!(name: "Second receipts", user: @user)
    first = @creative.comments.create!(content: "first", user: @user, topic: first_topic)
    second = @creative.comments.create!(content: "second", user: @user, topic: second_topic)
    CommentReadPointer.create!(user: reader, creative: @creative, last_read_comment_id: second.id)

    get creative_comments_path(@creative), params: { topic_id: first_topic.id }

    assert_response :success
    assert_includes @response.body, "read_receipts_comment_#{first.id}"
    assert_includes @response.body, "data-user-id=\"#{reader.id}\""
  end

  test "convert markdown comment to sub creatives" do
    comment = @creative.comments.create!(content: "- First\n- Second", user: @user)
    assert_difference("Creative.count", 2) do
      assert_no_difference("Comment.count") do
        post convert_creative_comment_path(@creative, comment)
      end
    end
    assert_response :no_content
    @creative.reload
    titles = @creative.children.order(:id).map { |c| ActionController::Base.helpers.strip_tags(c.description).strip }
    assert_equal [ "First", "Second" ], titles

    system_comment = @creative.comments.order(:id).last
    assert_nil system_comment.user
    assert_equal @creative.main_topic.id, system_comment.topic_id
    first_child = @creative.children.order(:id).first
    expected_title = ActionController::Base.helpers.strip_tags(first_child.description).strip
    expected_message = I18n.t(
      "collavre.comments.convert_system_message",
      title: expected_title,
      url: creative_path(first_child)
    )
    assert_equal expected_message, system_comment.content
  end

  test "conversion posts the system comment in the source topic" do
    topic = @creative.topics.create!(name: "Conversion", user: @user)
    comment = @creative.comments.create!(content: "- Topic task", user: @user, topic: topic)

    main_topic = @creative.main_topic
    assert_no_difference(-> { @creative.comments.where(topic: main_topic).count }) do
      post convert_creative_comment_path(@creative, comment)
    end

    assert_response :no_content
    assert_not Comment.exists?(comment.id)
    system_comment = @creative.comments.where(topic: topic).sole
    assert_nil system_comment.user
    assert_includes system_comment.content, creative_path(@creative.children.sole)
  end

  test "creative admin can convert another user's comment" do
    other_user = users(:two)
    other_user.update!(email_verified_at: Time.current)

    shared_creative = nil
    perform_enqueued_jobs do
      shared_creative = Creative.create!(user: other_user, description: "Shared Creative", progress: 0.0)
      CreativeShare.create!(creative: shared_creative, user: @user, permission: :admin, shared_by: other_user)
    end

    comment = shared_creative.comments.create!(content: "- Shared task", user: other_user)
    creative_comment_count_before = shared_creative.comments.count

    assert_difference("Creative.count", 1) do
      perform_enqueued_jobs do
        post convert_creative_comment_path(shared_creative, comment)
      end
    end

    # Original comment destroyed, system comment added on the creative (net 0 on this creative)
    assert_equal creative_comment_count_before, shared_creative.comments.reload.count

    assert_response :no_content
    shared_creative.reload
    converted_child = shared_creative.children.order(:id).last
    assert_equal "Shared task", ActionController::Base.helpers.strip_tags(converted_child.description).strip
    assert_equal other_user.id, converted_child.user.id
  end

  test "converted creatives inherit parent creative user" do
    commenter = users(:two)
    commenter.update!(email_verified_at: Time.current)

    comment = @creative.comments.create!(content: "- Cross user task", user: commenter)
    creative_comment_count_before = @creative.comments.count

    assert_difference("Creative.count", 1) do
      post convert_creative_comment_path(@creative, comment)
    end

    # Original comment destroyed, system comment added (net 0 on this creative)
    assert_equal creative_comment_count_before, @creative.comments.reload.count

    assert_response :no_content
    child = @creative.children.order(:id).last
    assert_equal @creative.user.id, child.user.id
  end

  test "approver can execute comment action" do
    action_payload = {
      "action" => "update_creative",
      "attributes" => { "progress" => 0.9 }
    }

    comment = @creative.comments.create!(
      content: "Run action",
      user: @user,
      action: JSON.generate(action_payload),
      approver: @user
    )

    post approve_creative_comment_path(@creative, comment)

    assert_response :success
    assert_includes @response.body, I18n.t("collavre.comments.approved_label")
    comment.reload
    assert_equal action_payload, JSON.parse(comment.action)
    assert_equal @user.id, comment.approver.id
    assert_not_nil comment.action_executed_at
    assert_equal @user.id, comment.action_executed_by.id
    assert_in_delta 0.9, comment.creative.reload.progress
  end

  test "cannot execute comment action more than once" do
    action_payload = {
      "action" => "update_creative",
      "attributes" => { "progress" => 0.9 }
    }

    comment = @creative.comments.create!(
      content: "Run action",
      user: @user,
      action: JSON.generate(action_payload),
      approver: @user
    )

    post approve_creative_comment_path(@creative, comment)
    assert_response :success

    post approve_creative_comment_path(@creative, comment)

    assert_response :unprocessable_entity
    response_body = JSON.parse(@response.body)
    assert_equal I18n.t("collavre.comments.approve_already_executed"), response_body["error"]
  end

  test "non approver cannot execute comment action" do
    approver = users(:two)
    action_payload = {
      "action" => "update_creative",
      "attributes" => { "progress" => 0.9 }
    }

    comment = @creative.comments.create!(
      content: "Needs approval",
      user: @user,
      action: JSON.generate(action_payload),
      approver: approver
    )

    assert_no_changes -> { comment.reload.action } do
      post approve_creative_comment_path(@creative, comment)
      assert_response :forbidden
    end
  end

  # --- Claude Channel tool-permission decisions ---
  #
  # These reuse the approval comment UI but resolve by relaying the decision to
  # the suspended Claude Code session over the agent stream — the tool runs in
  # the remote process, never via ActionExecutor.

  def claude_channel_agent
    User.create!(
      email: "ccp_ctrl_agent@agent.collavre.local",
      name: "Claude Channel Session",
      password: "password",
      llm_vendor: "anthropic",
      llm_model: "claude-code",
      created_by_id: @user.id
    )
  end

  def claude_channel_permission_comment(request_id: "req-1")
    agent = claude_channel_agent
    payload = {
      "action" => Collavre::Comment::ClaudeChannelPermission::ACTION_TYPE,
      "request_id" => request_id,
      "tool_name" => "Bash",
      "arguments" => { "command" => "ls" }
    }
    @creative.comments.create!(
      content: "needs approval",
      user: agent,
      approver: @user,
      action: JSON.pretty_generate(payload),
      skip_default_user: true,
      skip_dispatch: true
    )
  end

  def approval_request_comment(request_id: "approval-1", question: "Deploy to production?", topic: nil)
    @creative.comments.create!(
      content: question,
      topic: topic,
      user: claude_channel_agent,
      approver: @user,
      action: JSON.pretty_generate({
        "action" => Collavre::Comment::ClaudeChannelPermission::ACTION_TYPE,
        "kind" => Collavre::Comment::ClaudeChannelPermission::KIND_APPROVAL_REQUEST,
        "request_id" => request_id,
        "question" => question
      }),
      skip_default_user: true,
      skip_dispatch: true
    )
  end

  test "approving a Claude Channel permission relays allow and does not run ActionExecutor" do
    comment = claude_channel_permission_comment(request_id: "req-allow")

    # If ActionExecutor were invoked it would raise on this unknown action type;
    # a successful 200 proves the channel branch bypassed it.
    ::Comments::ActionExecutor.stub(:new, ->(*) { raise "ActionExecutor must not run for channel permissions" }) do
      assert_broadcasts("agent:user:#{comment.user_id}", 1) do
        post approve_creative_comment_path(@creative, comment)
      end
    end

    assert_response :success
    assert_includes @response.body, I18n.t("collavre.comments.approved_label")
    comment.reload
    assert_not_nil comment.action_executed_at
    refute comment.claude_channel_permission_denied?
  end

  test "denying a Claude Channel permission relays deny and marks the comment denied" do
    comment = claude_channel_permission_comment(request_id: "req-deny")

    payload = capture_broadcasts("agent:user:#{comment.user_id}") do
      post deny_creative_comment_path(@creative, comment)
    end.first

    assert_response :success
    assert_includes @response.body, I18n.t("collavre.comments.denied_label")
    assert_equal "deny", payload["behavior"]
    assert_equal "req-deny", payload["request_id"]
    assert comment.reload.claude_channel_permission_denied?
  end

  test "a Claude Channel permission cannot be decided twice" do
    comment = claude_channel_permission_comment

    post approve_creative_comment_path(@creative, comment)
    assert_response :success

    post deny_creative_comment_path(@creative, comment)
    assert_response :unprocessable_entity
    assert_equal I18n.t("collavre.comments.approve_already_executed"), JSON.parse(@response.body)["error"]
  end

  test "non-approver cannot decide a Claude Channel permission" do
    approver = users(:two)
    approver.update!(email_verified_at: Time.current)
    comment = claude_channel_permission_comment
    comment.update!(approver: approver)

    assert_no_changes -> { comment.reload.action_executed_at } do
      post approve_creative_comment_path(@creative, comment)
      assert_response :forbidden
      post deny_creative_comment_path(@creative, comment)
      assert_response :forbidden
    end
  end

  test "deny is rejected for a non-Claude-Channel approval comment" do
    comment = @creative.comments.create!(
      content: "Run action",
      user: @user,
      action: JSON.generate({ "action" => "update_creative", "attributes" => { "progress" => 0.9 } }),
      approver: @user
    )

    post deny_creative_comment_path(@creative, comment)
    assert_response :forbidden
  end

  test "approver can execute private comment action" do
    approver = users(:two)
    approver.update!(email_verified_at: Time.current)
    grant_read_access_to_other_user(user: approver, permission: :write)

    action_payload = {
      "action" => "update_creative",
      "attributes" => { "progress" => 0.9 }
    }

    comment = @creative.comments.create!(
      content: "Needs approval",
      user: @user,
      private: true,
      action: JSON.generate(action_payload),
      approver: approver
    )

    delete session_path
    post session_path, params: { email: approver.email, password: "password" }

    post approve_creative_comment_path(@creative, comment)

    assert_response :success
    assert_not_nil comment.reload.action_executed_at
  end

  test "approver sees private comments in index" do
    other_user = users(:two)
    other_user.update!(email_verified_at: Time.current)

    comment = @creative.comments.create!(
      content: "Private for approver",
      user: other_user,
      private: true,
      approver: @user
    )

    get creative_comments_path(@creative), params: { page: 1, per_page: 10 }

    assert_response :success
    assert_includes @response.body, comment.content
  end

  test "commenters cannot set approval attributes when creating" do
    assert_difference("Comment.count", 1) do
      post creative_comments_path(@creative), params: {
        comment: {
          content: "Needs approval",
          private: false,
          action: "User.count",
          approver_id: @user.id
        }
      }
    end

    comment = @creative.comments.order(:id).last
    assert_nil comment.action
    assert_nil comment.approver_id
  end

  test "user can attach images to a comment" do
    assert_difference -> { ActiveStorage::Attachment.where(record_type: [ "Comment", "Collavre::Comment" ]).count }, 1 do
      post creative_comments_path(@creative), params: {
        comment: {
          content: "",
          images: [ fixture_file_upload(file_fixture("small.png"), "image/png") ]
        }
      }

      assert_response :created
    end

    comment = @creative.comments.order(:id).last
    assert comment.images.attached?
  end

  test "rejects non-image attachments on comments" do
    assert_no_difference [ "Comment.count", "ActiveStorage::Attachment.count", "ActiveStorage::Blob.count" ] do
      post creative_comments_path(@creative), params: {
        comment: {
          content: "",
          images: [ fixture_file_upload(file_fixture("invalid.txt"), "text/plain") ]
        }
      }

      assert_response :unprocessable_entity
    end

    errors = JSON.parse(@response.body)["errors"]
    assert_includes errors, "Images must be an image"
  end

  test "commenters cannot set approval attributes when updating" do
    comment = @creative.comments.create!(content: "Needs approval", user: @user)

    patch creative_comment_path(@creative, comment), params: {
      comment: {
        content: "Updated",
        action: "User.count",
        approver_id: @user.id
      }
    }

    comment.reload
    assert_equal "Updated", comment.content
    assert_nil comment.action
    assert_nil comment.approver_id
  end

  test "user can uncheck private checkbox when updating comment" do
    comment = @creative.comments.create!(content: "Secret", user: @user, private: true)
    assert comment.private?, "Comment should start as private"

    patch creative_comment_path(@creative, comment), params: {
      comment: {
        content: "No longer secret",
        private: "0"
      }
    }

    assert_response :success
    comment.reload
    assert_equal "No longer secret", comment.content
    assert_not comment.private?, "Comment should no longer be private after unchecking"
  end

  test "user can check private checkbox when updating comment" do
    comment = @creative.comments.create!(content: "Public", user: @user, private: false)
    assert_not comment.private?, "Comment should start as public"

    patch creative_comment_path(@creative, comment), params: {
      comment: {
        content: "Now secret",
        private: "1"
      }
    }

    assert_response :success
    comment.reload
    assert_equal "Now secret", comment.content
    assert comment.private?, "Comment should be private after checking"
  end

  test "topic update rejects a comment whose source topic moved after validation" do
    source_topic = @creative.topics.create!(name: "Update source", user: @user)
    target_topic = @creative.topics.create!(name: "Update target", user: @user)
    destination = Creative.create!(description: "Update destination", user: @user)
    comment = @creative.comments.create!(content: "Original", user: @user, topic: source_topic)
    service = Collavre::CommentMoveService.new(creative: @creative, user: @user)
    fetch_after_relocation = lambda do |_ids|
      Collavre::Topics::TopicMove.new(topic: source_topic, target_creative: destination).call
      [ comment ]
    end

    Collavre::CommentMoveService.stub(:new, ->(**) { service }) do
      service.stub(:fetch_visible_comments, fetch_after_relocation) do
        patch creative_comment_path(@creative, comment), params: {
          comment: { content: "Stale update", topic_id: target_topic.id }
        }
      end
    end

    assert_response :unprocessable_entity
    assert_equal @creative.id, comment.reload.creative_id
    assert_equal source_topic.id, comment.topic_id
    assert_equal "Original", comment.content
    assert_equal @creative.id, source_topic.reload.creative_id
  end

  test "topic update rolls back the move when another attribute is invalid" do
    source_topic = @creative.topics.create!(name: "Rollback source", user: @user)
    target_topic = @creative.topics.create!(name: "Rollback target", user: @user)
    comment = @creative.comments.create!(content: "Original", user: @user, topic: source_topic)

    patch creative_comment_path(@creative, comment), params: {
      comment: { content: "", topic_id: target_topic.id }
    }

    assert_response :unprocessable_entity
    assert_equal source_topic.id, comment.reload.topic_id
    assert_equal "Original", comment.content
  end

  test "content update rejects a comment whose topic moved before its lock" do
    source_topic = @creative.topics.create!(name: "Edit source", user: @user)
    destination = Creative.create!(description: "Edit destination", user: @user)
    comment = @creative.comments.create!(content: "Original", user: @user, topic: source_topic)
    topic_mutation = Collavre::Comments::TopicMutation.method(:call)
    mutate_after_relocation = lambda do |*args, &block|
      Collavre::Topics::TopicMove.new(topic: source_topic, target_creative: destination).call
      topic_mutation.call(*args, &block)
    end

    Collavre::Comments::TopicMutation.stub(:call, mutate_after_relocation) do
      patch creative_comment_path(@creative, comment), params: {
        comment: { content: "Stale update" }
      }
    end

    assert_response :unprocessable_entity
    assert_equal destination.id, comment.reload.creative_id
    assert_equal source_topic.id, comment.topic_id
    assert_equal "Original", comment.content
  end

  test "user can move comments to another creative" do
    target = creatives(:childless_creative)
    comment = @creative.comments.create!(content: "Move me", user: @user)

    assert_changes -> { comment.reload.creative_id }, from: @creative.id, to: target.effective_origin.id do
      post move_creative_comments_path(@creative), params: {
        comment_ids: [ comment.id ],
        target_creative_id: target.id
      }, as: :json
      assert_response :success
    end

    response_body = JSON.parse(@response.body)
    assert_equal true, response_body["success"]
  end

  test "cannot move comments without permission on target" do
    other_user = users(:two)
    other_user.update!(email_verified_at: Time.current)
    target = Creative.create!(user: other_user, description: "Restricted", progress: 0.0)
    comment = @creative.comments.create!(content: "Move me", user: @user)

    assert_no_changes -> { comment.reload.creative_id } do
      post move_creative_comments_path(@creative), params: {
        comment_ids: [ comment.id ],
        target_creative_id: target.id
      }, as: :json
      assert_response :forbidden
    end

    response_body = JSON.parse(@response.body)
    assert_equal I18n.t("collavre.comments.move_not_allowed"), response_body["error"]
  end

  test "approver can update comment action" do
    action_payload = {
      "action" => "update_creative",
      "attributes" => { "progress" => 0.5 }
    }

    comment = @creative.comments.create!(
      content: "Needs approval",
      user: @user,
      action: JSON.generate(action_payload),
      approver: @user
    )

    updated_payload = {
      "action" => "update_creative",
      "attributes" => { "progress" => 0.75 }
    }

    patch update_action_creative_comment_path(@creative, comment), params: {
      comment: { action: JSON.generate(updated_payload) }
    }

    assert_response :success
    comment.reload
    assert_equal updated_payload, JSON.parse(comment.action)
  end

  test "approver cannot update action with invalid payload" do
    action_payload = {
      "action" => "update_creative",
      "attributes" => { "progress" => 0.5 }
    }

    comment = @creative.comments.create!(
      content: "Needs approval",
      user: @user,
      action: JSON.generate(action_payload),
      approver: @user
    )

    patch update_action_creative_comment_path(@creative, comment), params: {
      comment: { action: "{ invalid json" }
    }

    assert_response :unprocessable_entity
    body = JSON.parse(@response.body)
    assert_equal I18n.t("collavre.comments.approve_invalid_format"), body["error"]
    assert_equal action_payload, JSON.parse(comment.reload.action)
  end

  test "creative admin can update action even if not the approver" do
    approver = users(:two)
    approver.update!(email_verified_at: Time.current)

    action_payload = {
      "action" => "update_creative",
      "attributes" => { "progress" => 0.5 }
    }

    comment = @creative.comments.create!(
      content: "Needs approval",
      user: approver,
      action: JSON.generate(action_payload),
      approver: approver
    )

    updated_payload = action_payload.merge("attributes" => { "progress" => 0.7 })

    patch update_action_creative_comment_path(@creative, comment), params: {
      comment: { action: JSON.generate(updated_payload) }
    }

    assert_response :success
    comment.reload
    assert_equal updated_payload, JSON.parse(comment.action)
  end

  test "non admin non approver cannot update comment action" do
    approver = users(:two)
    approver.update!(email_verified_at: Time.current)
    # Create a third user who has only read access (not admin)
    reader = users(:three)
    reader.update!(email_verified_at: Time.current)
    grant_read_access_to_other_user(@creative, user: reader, permission: :feedback)

    action_payload = {
      "action" => "update_creative",
      "attributes" => { "progress" => 0.5 }
    }

    comment = @creative.comments.create!(
      content: "Needs approval",
      user: approver,
      action: JSON.generate(action_payload),
      approver: approver
    )

    # Log in as reader (non-admin, non-approver)
    post session_path, params: { email: reader.email, password: "password" }

    patch update_action_creative_comment_path(@creative, comment), params: {
      comment: { action: JSON.generate(action_payload.merge("attributes" => { "progress" => 0.7 })) }
    }

    assert_response :forbidden
  end

  test "cannot update action after execution" do
    action_payload = {
      "action" => "update_creative",
      "attributes" => { "progress" => 0.5 }
    }

    comment = @creative.comments.create!(
      content: "Needs approval",
      user: @user,
      action: JSON.generate(action_payload),
      approver: @user,
      action_executed_at: Time.current,
      action_executed_by: @user
    )

    patch update_action_creative_comment_path(@creative, comment), params: {
      comment: { action: JSON.generate(action_payload.merge("attributes" => { "progress" => 0.8 })) }
    }

    assert_response :unprocessable_entity
    body = JSON.parse(@response.body)
    assert_equal I18n.t("collavre.comments.approve_already_executed"), body["error"]
  end

  test "comment owner can delete their own comment" do
    comment = @creative.comments.create!(content: "My comment", user: @user)

    assert_difference("Comment.count", -1) do
      delete creative_comment_path(@creative, comment)
    end

    assert_response :no_content
  end

  test "creative owner can delete any comment" do
    other_user = users(:two)
    other_user.update!(email_verified_at: Time.current)
    comment = @creative.comments.create!(content: "Other user comment", user: other_user)

    inbox = Creative.inbox_for(other_user)
    inbox_before = inbox.comments.count

    delete creative_comment_path(@creative, comment)

    assert_response :no_content

    # Verify inbox notification comment was created
    assert_equal inbox_before + 1, inbox.comments.reload.count
    inbox_comment = inbox.comments.order(:id).last
    assert_nil inbox_comment.user
    assert_includes inbox_comment.content, "Other user comment"
  end

  test "admin user can delete any comment" do
    other_user = users(:two)
    other_user.update!(email_verified_at: Time.current)

    other_creative = nil
    perform_enqueued_jobs do
      # Create a creative owned by other_user
      other_creative = Creative.create!(user: other_user, description: "Other creative", progress: 0.0)

      # Share with admin permission to @user
      CreativeShare.create!(creative: other_creative, user: @user, permission: :admin, shared_by: other_user)
    end

    # Create comment by other_user
    comment = other_creative.comments.create!(content: "Comment to delete", user: other_user)

    inbox = Creative.inbox_for(other_user)
    inbox_before = inbox.comments.count

    delete creative_comment_path(other_creative, comment)

    assert_response :no_content
    # Inbox notification comment created for the deleted comment's author
    assert_equal inbox_before + 1, inbox.comments.reload.count
  end

  test "non-owner non-admin cannot delete comment" do
    other_user = users(:two)
    other_user.update!(email_verified_at: Time.current)
    comment = @creative.comments.create!(content: "Protected comment", user: other_user)

    # Login as a different user
    third_user = User.create!(
      name: "Third User",
      email: "third@example.com",
      password: "password",
      email_verified_at: Time.current
    )
    delete session_path
    post session_path, params: { email: third_user.email, password: "password" }

    assert_no_difference("Comment.count") do
      delete creative_comment_path(@creative, comment)
    end

    assert_response :forbidden
  end

  test "deleting AI user comment does not create inbox notification" do
    ai_user = User.create!(
      name: "AI Bot",
      email: "aibot@ai.local",
      password: SecureRandom.hex(32),
      llm_vendor: "google",
      llm_model: "gemini-3-flash-preview",
      system_prompt: "I am a bot",
      email_verified_at: Time.current
    )

    comment = @creative.comments.create!(content: "AI response", user: ai_user)

    delete creative_comment_path(@creative, comment)
    assert_response :no_content
  end

  test "comment owner deleting own comment does not create inbox notification" do
    comment = @creative.comments.create!(content: "My own comment", user: @user)
    inbox = Creative.inbox_for(@user)
    inbox_before = inbox.comments.count

    delete creative_comment_path(@creative, comment)

    assert_response :no_content
    # No inbox notification for deleting own comment
    assert_equal inbox_before, inbox.comments.reload.count
  end

  test "main topic view shows all comments and renders topic links" do
    topic = @creative.topics.create!(name: "Design", user: @user)
    main_comment = @creative.comments.create!(content: "Main lane comment", user: @user)
    topic_comment = @creative.comments.create!(content: "Topic specific", user: @user, topic: topic)

    get creative_comments_path(@creative)

    assert_response :success
    assert_includes @response.body, main_comment.content
    assert_includes @response.body, topic_comment.content
    assert_includes @response.body, "comment-topic-switch"
    assert_includes @response.body, "##{topic.name}"
    assert_equal @creative.topics.active.order(:id).pluck(:id).join(","), response.headers["X-Rendered-Topic-Ids"]
    assert_equal topic_comment.id, JSON.parse(response.headers["X-Rendered-Topic-Watermarks"]).fetch(topic.id.to_s)
  end

  test "All Messages snapshot includes only topics represented in the rendered page" do
    creative = Creative.create!(user: @user, description: "Rendered topic snapshot", sequence: 9_912)
    older_topic = creative.topics.create!(name: "Older", user: @user)
    rendered_topic = creative.topics.create!(name: "Rendered", user: @user)
    older_comment = Comment.create!(creative: creative, topic: older_topic, user: users(:two), content: "older unread")
    20.times do |index|
      Comment.create!(creative: creative, topic: rendered_topic, user: users(:two), content: "rendered #{index}")
    end

    get creative_comments_path(creative)

    assert_response :success
    assert_not_includes @response.body, older_comment.content
    assert_equal rendered_topic.id.to_s, response.headers["X-Rendered-Topic-Ids"]
    assert_equal(
      { rendered_topic.id.to_s => creative.comments.where(topic: rendered_topic).maximum(:id) },
      JSON.parse(response.headers["X-Rendered-Topic-Watermarks"])
    )
  end

  test "All Messages serializes legacy topic-less comments without sorting nil topic ids" do
    creative = Creative.create!(user: @user, description: "Legacy Main snapshot", sequence: 9_913)
    topic = creative.topics.create!(name: "Topic", user: @user)
    legacy_comment = Comment.create!(creative: creative, user: users(:two), content: "legacy")
    legacy_comment.update_column(:topic_id, nil)
    topic_comment = Comment.create!(creative: creative, topic: topic, user: users(:two), content: "topic")

    get creative_comments_path(creative)

    assert_response :success
    assert_equal topic.id.to_s, response.headers["X-Rendered-Topic-Ids"]
    assert_equal(
      { "_legacy" => legacy_comment.id, topic.id.to_s => topic_comment.id },
      JSON.parse(response.headers["X-Rendered-Topic-Watermarks"])
    )
  end

  test "topic view hides topic links and filters comments" do
    topic = @creative.topics.create!(name: "Design", user: @user)
    other_comment = @creative.comments.create!(content: "Main lane comment", user: @user)
    topic_comment = @creative.comments.create!(content: "Topic specific", user: @user, topic: topic)

    get creative_comments_path(@creative), params: { topic_id: topic.id }

    assert_response :success
    assert_includes @response.body, topic_comment.content
    assert_not_includes @response.body, other_comment.content
    assert_not_includes @response.body, "comment-topic-switch"
  end

  # Archiving a topic hides it from the topic strip; it does not close the
  # conversation. The topic bar links straight to an archived topic, so these
  # two tests pin the read and write paths the frontend depends on.
  test "topic view shows comments of an archived topic when it is selected explicitly" do
    topic = @creative.topics.create!(name: "Design", user: @user)
    archived_comment = @creative.comments.create!(content: "Archived lane comment", user: @user, topic: topic)
    topic.update!(archived_at: Time.current)

    get creative_comments_path(@creative), params: { topic_id: topic.id }

    assert_response :success
    assert_includes @response.body, archived_comment.content
  end

  test "posting a comment to an archived topic is accepted" do
    topic = @creative.topics.create!(name: "Design", user: @user)
    topic.update!(archived_at: Time.current)

    assert_difference("Comment.count", 1) do
      post creative_comments_path(@creative),
           params: { comment: { content: "Still writing here", topic_id: topic.id } }
    end

    assert_equal topic.id, Comment.order(:id).last.topic_id
  end

  test "the main view keeps hiding comments that live in an archived topic" do
    topic = @creative.topics.create!(name: "Design", user: @user)
    archived_comment = @creative.comments.create!(content: "Archived lane comment", user: @user, topic: topic)
    topic.update!(archived_at: Time.current)

    get creative_comments_path(@creative)

    assert_response :success
    assert_not_includes @response.body, archived_comment.content
  end


  test "approve returns 422 for missing action" do
    comment = @creative.comments.create!(content: "No action", user: @user, approver: @user)
    post approve_creative_comment_path(@creative, comment)
    assert_response :unprocessable_entity
    assert_equal I18n.t("collavre.comments.approve_missing_action"), JSON.parse(@response.body)["error"]
  end

  test "approve returns 422 for missing approver" do
    action_payload = { "action" => "update_creative", "attributes" => { "progress" => 0.5 } }
    comment = @creative.comments.create!(
      content: "No approver",
      user: @user,
      action: JSON.generate(action_payload),
      approver: nil
    )
    post approve_creative_comment_path(@creative, comment)
    assert_response :unprocessable_entity
    assert_equal I18n.t("collavre.comments.approve_missing_approver"), JSON.parse(@response.body)["error"]
  end

  test "approve returns 403 with specific message when admin approval required" do
    non_admin = users(:two)
    non_admin.update!(email_verified_at: Time.current)
    grant_read_access_to_other_user(user: non_admin)

    # Sign in as non-admin
    delete session_path
    post session_path, params: { email: non_admin.email, password: "password" }

    action_payload = { "action" => "approve_tool", "tool_name" => "test_tool" }
    comment = @creative.comments.create!(
      content: "Approve tool",
      user: @user,
      action: JSON.generate(action_payload),
      approver: non_admin
    )

    # non_admin is not system admin
    post approve_creative_comment_path(@creative, comment)
    assert_response :forbidden
    assert_equal I18n.t("collavre.comments.approve_admin_required"), JSON.parse(@response.body)["error"]
  end

  test "approver can update action even if current action is invalid" do
    comment = @creative.comments.create!(
      content: "Broken action",
      user: @user,
      action: "invalid json }",
      approver: @user
    )

    new_payload = { "action" => "update_creative", "attributes" => { "progress" => 0.5 } }

    patch update_action_creative_comment_path(@creative, comment), params: {
      comment: { action: JSON.generate(new_payload) }
    }

    assert_response :success
    comment.reload
    assert_equal new_payload, JSON.parse(comment.action)
  end


  test "non-approver receives 403 (not 422) for blank action payload" do
    non_approver = users(:two)
    non_approver.update!(email_verified_at: Time.current)
    grant_read_access_to_other_user(user: non_approver)

    comment = @creative.comments.create!(
      content: "Needs approval",
      user: @user,
      action: JSON.generate({ "action" => "update_creative", "attributes" => { "progress" => 0.5 } }),
      approver: @user
    )

    # Sign in as non-approver
    delete session_path
    post session_path, params: { email: non_approver.email, password: "password" }

    # Send blank action - should fail usage check FIRST (return 403), instead of 422
    patch update_action_creative_comment_path(@creative, comment), params: {
      comment: { action: "" }
    }

    assert_response :forbidden
    assert_equal I18n.t("collavre.comments.approve_not_allowed"), JSON.parse(@response.body)["error"]

    # Restore session
    delete session_path
    post session_path, params: { email: @user.email, password: "password" }
  end

  test "approve action performs authz check before content validation" do
    non_approver = users(:two)
    non_approver.update!(email_verified_at: Time.current)
    grant_read_access_to_other_user(user: non_approver)

    # Comment with NO action (invalid state usually, but possible via direct DB creation or bugs)
    comment = @creative.comments.create!(
      content: "No action",
      user: @user,
      action: nil,
      approver: @user
    )

    # Sign in as non-approver
    delete session_path
    post session_path, params: { email: non_approver.email, password: "password" }

    # Try to approve - should get 403 (Not Allowed), NOT 422 (Missing Action)
    post approve_creative_comment_path(@creative, comment)

    assert_response :forbidden
    assert_equal I18n.t("collavre.comments.approve_not_allowed"), JSON.parse(@response.body)["error"]

    # Restore session
    delete session_path
    post session_path, params: { email: @user.email, password: "password" }
  end

  test "non-approver receives 403 (not 422) for invalid action payload" do
    non_approver = users(:two)
    non_approver.update!(email_verified_at: Time.current)
    grant_read_access_to_other_user(user: non_approver)

    comment = @creative.comments.create!(
      content: "Needs approval",
      user: @user,
      action: JSON.generate({ "action" => "update_creative", "attributes" => { "progress" => 0.5 } }),
      approver: @user
    )

    # Sign in as non-approver
    delete session_path
    post session_path, params: { email: non_approver.email, password: "password" }

    # Send invalid JSON - should fail usage check FIRST (return 403), instead of 422
    patch update_action_creative_comment_path(@creative, comment), params: {
      comment: { action: "invalid json }" }
    }

    assert_response :forbidden
    assert_equal I18n.t("collavre.comments.approve_not_allowed"), JSON.parse(@response.body)["error"]

    # Restore session
    delete session_path
    post session_path, params: { email: @user.email, password: "password" }
  end

  test "non-approver cannot repair invalid action" do
    non_approver = users(:two)
    non_approver.update!(email_verified_at: Time.current)
    grant_read_access_to_other_user(user: non_approver)

    comment = @creative.comments.create!(
      content: "Broken action",
      user: @user,
      action: "invalid json }",
      approver: @user
    )

    # Sign in as non-approver
    delete session_path
    post session_path, params: { email: non_approver.email, password: "password" }

    # Attempt to repair with valid JSON
    new_payload = { "action" => "update_creative", "attributes" => { "progress" => 0.5 } }
    patch update_action_creative_comment_path(@creative, comment), params: {
      comment: { action: JSON.generate(new_payload) }
    }

    assert_response :forbidden

    # Restore session
    delete session_path
    post session_path, params: { email: @user.email, password: "password" }
  end

  test "commands returns static calendar command" do
    get commands_creative_comments_path(@creative), headers: { "Accept" => "application/json" }

    assert_response :success
    json = JSON.parse(response.body)

    calendar_command = json.find { |cmd| cmd["name"] == "calendar" }
    assert_not_nil calendar_command, "Calendar command should be present"
    assert_equal "/calendar", calendar_command["label"]
    assert_includes calendar_command["aliases"], "/cal"
  end

  test "commands returns system MCP tools" do
    skip "RailsMcpEngine not available" unless defined?(RailsMcpEngine)

    get commands_creative_comments_path(@creative), headers: { "Accept" => "application/json" }

    assert_response :success
    json = JSON.parse(response.body)

    # creative_retrieval_service is a system tool, should be included
    retrieval_tool = json.find { |cmd| cmd["name"] == "creative_retrieval_service" }
    assert_not_nil retrieval_tool, "System tool creative_retrieval_service should be present"
    assert_equal "/creative_retrieval_service", retrieval_tool["label"]
  end

  test "commands excludes dynamic tools user does not have permission for" do
    skip "RailsMcpEngine not available" unless defined?(RailsMcpEngine)

    # Create a tool owned by another user
    other_user = users(:two)
    other_creative = Creative.create!(user: other_user, description: "Other user's creative")
    McpTool.create!(creative: other_creative, name: "private_test_tool", source_code: "class Foo; end", approved_at: Time.current)

    mock_tools = [ { name: "private_test_tool", description: "Private tool" } ]
    Collavre::McpService.stub(:available_tools, ->(user) { Collavre::McpService.filter_tools(mock_tools, user) }) do
      get commands_creative_comments_path(@creative), headers: { "Accept" => "application/json" }
    end

    assert_response :success
    json = JSON.parse(response.body)

    # Should not include the private tool
    private_tool = json.find { |cmd| cmd["name"] == "private_test_tool" }
    assert_nil private_tool, "Private tool should not be present for unauthorized user"
  end

  test "commands includes dynamic tools user has write permission for" do
    skip "RailsMcpEngine not available" unless defined?(RailsMcpEngine)

    # Create a tool owned by the current user
    my_creative = Creative.create!(user: @user, description: "My creative")
    McpTool.create!(creative: my_creative, name: "my_test_tool", source_code: "class Foo; end", approved_at: Time.current)

    # Stub available_tools to return a tool list that includes the user's tool
    mock_tools = [
      { name: "creative_retrieval_service", description: "System tool" },
      { name: "my_test_tool", description: "User's tool" }
    ]

    Collavre::McpService.stub(:available_tools, ->(user) { Collavre::McpService.filter_tools(mock_tools, user) }) do
      get commands_creative_comments_path(@creative), headers: { "Accept" => "application/json" }
    end

    assert_response :success
    json = JSON.parse(response.body)

    # Should include the user's own tool
    my_tool = json.find { |cmd| cmd["name"] == "my_test_tool" }
    assert_not_nil my_tool, "User's own tool should be present"
  end

  test "commands excludes unapproved dynamic tools even when user has write permission" do
    skip "RailsMcpEngine not available" unless defined?(RailsMcpEngine)

    my_creative = Creative.create!(user: @user, description: "My creative")
    McpTool.create!(creative: my_creative, name: "unapproved_test_tool", source_code: "class Foo; end")
    mock_tools = [ { name: "unapproved_test_tool", description: "Unapproved tool" } ]

    Collavre::McpService.stub(:available_tools, ->(user) { Collavre::McpService.filter_tools(mock_tools, user) }) do
      get commands_creative_comments_path(@creative), headers: { "Accept" => "application/json" }
    end

    assert_response :success
    unapproved_tool = response.parsed_body.find { |cmd| cmd["name"] == "unapproved_test_tool" }
    assert_nil unapproved_tool, "Unapproved tool should not be present even for its owner"
  end

  test "commands requires read permission on creative" do
    other_user = users(:two)
    other_user.update!(email_verified_at: Time.current)
    private_creative = Creative.create!(user: other_user, description: "Private")

    get commands_creative_comments_path(private_creative), headers: { "Accept" => "application/json" }

    assert_response :forbidden
  end

  test "participants returns permission flags for admin" do
    get participants_creative_comments_path(@creative), headers: { "Accept" => "application/json" }
    assert_response :success
    data = JSON.parse(response.body)
    assert data.key?("users"), "Response should include users array"
    assert data.key?("can_share"), "Response should include can_share flag"
    assert data.key?("can_comment"), "Response should include can_comment flag"
    assert data.key?("has_access"), "Response should include has_access flag"
    assert_equal true, data["can_share"]
    assert_equal true, data["can_comment"]
    assert_equal true, data["has_access"]
    assert_kind_of Array, data["users"]
    participant = data["users"].find { |u| u["id"] == @user.id }
    assert_not_nil participant
    assert_equal user_path(@user), participant["profile_url"]
  end

  test "participants returns correct permission flags for non-admin shared user" do
    other = users(:two)
    other.update!(email_verified_at: Time.current)
    grant_read_access_to_other_user(user: other, permission: :feedback)

    # Login as the shared user
    post session_path, params: { email: other.email, password: "password" }

    get participants_creative_comments_path(@creative), headers: { "Accept" => "application/json" }
    assert_response :success
    data = JSON.parse(response.body)
    assert_equal false, data["can_share"]
    assert_equal true, data["can_comment"]
    assert_equal true, data["has_access"]
  end

  test "participants excludes read-only shared users" do
    other = users(:two)
    other.update!(email_verified_at: Time.current)
    grant_read_access_to_other_user(user: other, permission: :read)

    get participants_creative_comments_path(@creative), headers: { "Accept" => "application/json" }

    assert_response :success
    data = JSON.parse(response.body)
    refute data["users"].any? { |u| u["id"] == other.id }
  end

  test "participants shows a signed-out CLI agent as online when its gateway is ready" do
    gateway = Collavre::AgentGateway.create!(
      owner: @user, name: "Participants proxy", base_url: "https://proxy.example.com",
      admin_key: "admin", completion_key: "completion"
    )
    agent = Collavre::User.create!(
      name: "CLI Agent", email: "cli-participants@ai.local", password: SecureRandom.hex(24),
      system_prompt: "Help", llm_vendor: "cli_proxy", llm_model: "paperclip/codex_local",
      created_by_id: @user.id, agent_gateway: gateway
    )
    Collavre::CreativeShare.create!(creative: @creative, user: agent, permission: :feedback)

    get participants_creative_comments_path(@creative), headers: { "Accept" => "application/json" }
    assert_response :success
    assert_equal false, participant_json(agent)["agent_online"], "an unprobed gateway proves nothing"

    gateway.update_columns(
      health_status: Collavre::AgentGateway.health_statuses[:degraded],
      health_checked_at: Time.current,
      health_engines: { "mode" => "host", "items" => { "codex" => { "state" => "unauthenticated" } } }
    )

    get participants_creative_comments_path(@creative), headers: { "Accept" => "application/json" }
    assert_equal true, participant_json(agent)["agent_online"]
    assert_equal false, participant_json(@user)["agent_online"],
                 "a human's presence is chat presence, and does not travel here"
  end

  test "participants reports quota recovery until the agent clears its block" do
    agent = users(:ai_bot)
    Collavre::CreativeShare.create!(creative: @creative, user: agent, permission: :feedback)
    retry_at = 1.hour.from_now.change(usec: 0)
    probe = Collavre::Task.create!(name: "Quota probe", agent: agent, status: "suspended")
    agent.update_columns(quota_probe_task_id: probe.id)

    [
      [ { quota_retry_count: 1, quota_blocked_until: retry_at }, { "retry_at" => retry_at.iso8601(3), "exhausted" => false } ],
      [ { quota_retry_count: 2, quota_blocked_until: retry_at + 1.hour }, { "retry_at" => (retry_at + 1.hour).iso8601(3), "exhausted" => false } ],
      [ { quota_retry_count: 2, quota_blocked_until: retry_at - 2.hours }, { "retry_at" => (retry_at - 2.hours).iso8601(3), "exhausted" => false } ],
      [ { quota_retry_count: 4, quota_blocked_until: nil, quota_retry_exhausted: true }, { "retry_at" => nil, "exhausted" => true } ],
      [ { quota_retry_count: 0, quota_blocked_until: nil, quota_retry_exhausted: false }, nil ]
    ].each do |attributes, quota|
      agent.update_columns(attributes)
      get participants_creative_comments_path(@creative), headers: { "Accept" => "application/json" }

      assert_response :success
      assert_nil participant_json(@user)["agent_quota"]
      if quota
        assert_equal quota, participant_json(agent)["agent_quota"]
        assert_equal "offline", participant_json(agent)["agent_health_status"]
        assert_equal false, participant_json(agent)["agent_online"]
      else
        assert_nil participant_json(agent)["agent_quota"]
      end
    end
  end

  test "participants shows a connected agent after its last quota probe is cancelled and the window expires" do
    agent = users(:ai_bot)
    agent.update!(llm_vendor: "anthropic", llm_model: "claude-code")
    Collavre::CreativeShare.create!(creative: @creative, user: agent, permission: :feedback)
    subscription = Collavre::AgentSubscription.create!(agent: agent, token: "quota-cancelled-participants")
    probe = Collavre::Task.create!(name: "Quota probe", agent: agent, status: "suspended")
    agent.update!(quota_probe_task_id: probe.id, quota_retry_count: 1, quota_blocked_until: 10.seconds.from_now)
    probe.cancel_if_active!

    get participants_creative_comments_path(@creative), as: :json
    assert_response :success
    assert_equal false, participant_json(agent)["agent_online"]
    assert participant_json(agent)["agent_quota"]

    travel 11.seconds do
      get participants_creative_comments_path(@creative), as: :json
      assert_response :success
      assert_equal true, participant_json(agent)["agent_online"]
      assert_nil participant_json(agent)["agent_quota"]

      subscription.destroy!
      get participants_creative_comments_path(@creative), as: :json
      assert_response :success
      assert_equal false, participant_json(agent)["agent_online"]
      assert_nil participant_json(agent)["agent_quota"]
    end
  end

  test "participants exposes endpoint health errors independently from dispatch" do
    agent = Collavre::User.create!(
      name: "OpenAI Agent", email: "openai-participants@ai.local", password: SecureRandom.hex(24),
      system_prompt: "Help", llm_vendor: "openai", llm_model: "gpt-test", created_by_id: @user.id
    )
    Collavre::CreativeShare.create!(creative: @creative, user: agent, permission: :feedback)
    agent.update_columns(
      endpoint_health_status: 3,
      endpoint_health_checked_at: Time.current,
      endpoint_health_error: "RuntimeError: checker failed"
    )

    get participants_creative_comments_path(@creative), headers: { "Accept" => "application/json" }

    health = participant_json(agent)
    assert_equal false, health["agent_online"]
    assert_equal "check_error", health["agent_health_status"]
    assert_nil participant_json(@user)["agent_health_status"]

    agent.update_columns(endpoint_health_status: 1, endpoint_health_checked_at: Time.current)
    get participants_creative_comments_path(@creative), headers: { "Accept" => "application/json" }
    assert_equal "online", participant_json(agent)["agent_health_status"]
    assert_equal true, participant_json(agent)["agent_online"]
  end

  test "participants batches Claude Channel subscription liveness" do
    agents = 2.times.map do |index|
      agent = Collavre::User.create!(
        name: "Claude Agent #{index}", email: "claude-participants-#{index}@ai.local",
        password: SecureRandom.hex(24), system_prompt: "Help", llm_vendor: "anthropic",
        llm_model: "claude-code", created_by_id: @user.id
      )
      Collavre::CreativeShare.create!(creative: @creative, user: agent, permission: :feedback)
      agent
    end
    Collavre::AgentSubscription.create!(agent: agents.first, token: "live-participants")

    subscription_queries = []
    subscriber = lambda do |_name, _start, _finish, _id, payload|
      subscription_queries << payload[:sql] if payload[:sql].include?('FROM "agent_subscriptions"')
    end
    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
      get participants_creative_comments_path(@creative), headers: { "Accept" => "application/json" }
    end

    assert_response :success
    assert_equal [ true, false ], agents.map { |agent| participant_json(agent)["agent_online"] }
    assert_equal 1, subscription_queries.size, subscription_queries.join("\n")
  end

  test "participants disables caching" do
    get participants_creative_comments_path(@creative), headers: { "Accept" => "application/json" }

    assert_response :success
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_equal "no-cache", response.headers["Pragma"]
    assert_equal "0", response.headers["Expires"]
  end

  test "empty chat and Inbox Main hide Kollavy until it is provisioned" do
    Collavre::Kollavy.agent.destroy!
    inbox = Creative.inbox_for(@user)

    [ [ @creative, nil ], [ inbox, inbox.main_topic.id ] ].each do |creative, topic_id|
      get creative_comments_path(creative), params: { topic_id: topic_id }

      assert_response :success
      assert_not_includes @response.body, %(data-key="kollavy")
      assert_includes @response.body, %(data-key="mention_agent")
    end
  end

  test "index shows feature discovery cards when there are no comments" do
    get creative_comments_path(@creative)

    assert_response :success
    assert_includes @response.body, 'id="no-comments"'
    assert_includes @response.body, I18n.t("collavre.comments.empty_state.title")
    %w[kollavy mention_agent slash_command chat_context automation_trigger topic_management add_user local_agent].each do |key|
      assert_includes @response.body, %(data-key="#{key}")
    end
    assert_not_includes @response.body, %(data-key="inbox_notifications")
  end

  test "index shows notification guidance for an empty inbox System topic" do
    inbox = Creative.inbox_for(@user)
    system_topic = inbox.system_topic

    get creative_comments_path(inbox), params: { topic_id: system_topic.id }

    assert_response :success
    assert_includes @response.body, I18n.t("collavre.comments.empty_state.inbox_system_title")
    %w[inbox_notifications inbox_reply inbox_source].each do |key|
      assert_includes @response.body, %(data-key="#{key}")
      assert_includes @response.body, %(href="/features/#{key}?locale=en")
    end
    assert_not_includes @response.body, %(data-key="mention_agent")
    assert_not_includes @response.body, I18n.t("collavre.comments.empty_state.title")
  end

  test "index uses the notification-specific minimal state when System cards are dismissed" do
    inbox = Creative.inbox_for(@user)
    system_topic = inbox.system_topic
    @user.update!(dismissed_notices: %w[inbox_notifications inbox_reply inbox_source])

    get creative_comments_path(inbox), params: { topic_id: system_topic.id }

    assert_response :success
    assert_includes @response.body,
                    ERB::Util.html_escape(I18n.t("collavre.comments.empty_state.inbox_system_minimal_prompt"))
    assert_not_includes @response.body, "feature-card-grid"
    assert_not_includes @response.body, I18n.t("collavre.comments.empty_state.minimal_prompt")
  end

  test "index keeps regular guidance in non-System inbox topics" do
    inbox = Creative.inbox_for(@user)
    main_topic = inbox.main_topic

    get creative_comments_path(inbox), params: { topic_id: main_topic.id }

    assert_response :success
    assert_includes @response.body, %(data-key="mention_agent")
    assert_includes @response.body, %(data-key="kollavy")
    assert_select "a.feature-card-guide-link[href=?]", "/features/kollavy?locale=#{I18n.locale}"
    assert_not_includes @response.body, %(data-key="inbox_notifications")
  end

  test "create does not execute slash commands in the inbox System topic" do
    inbox = Creative.inbox_for(@user)
    system_topic = inbox.system_topic
    2.times do |index|
      inbox.comments.create!(
        topic: system_topic,
        content: "System notification #{index}",
        user: nil,
        skip_default_user: true
      )
    end

    ::Comments::CommandProcessor.stub(:new, ->(*) { flunk("System comments must skip command processing") }) do
      post creative_comments_path(inbox), params: {
        comment: { content: "/compress", topic_id: system_topic.id }
      }
    end

    assert_response :created
    assert_equal "/compress", inbox.comments.order(:id).last.content
  end

  test "create saves plain comments without building the MCP command list" do
    ::Comments::McpCommandBuilder.stub(:new, ->(**) { flunk("Plain comments must not build MCP commands") }) do
      assert_difference -> { @creative.comments.count }, 1 do
        post creative_comments_path(@creative), params: { comment: { content: "Just a regular comment" } }
      end
    end

    assert_response :created
    comment = @creative.comments.order(:id).last
    assert_equal "Just a regular comment", comment.content
    assert_not comment.skip_dispatch
  end

  test "create still runs slash commands with leading whitespace" do
    assert_difference -> { Topic.where(creative: @creative, name: "Slash Topic").count }, 1 do
      post creative_comments_path(@creative), params: { comment: { content: %(  /topic "Slash Topic") } }
    end

    assert_response :created
    comment = @creative.comments.order(:id).last
    assert_includes comment.content, %(/topic "Slash Topic")
    assert_includes comment.content, I18n.t("collavre.comments.topic_command.created", name: "Slash Topic")
  end

  # Phase 1 shipped the cards with the guide link suppressed because no page
  # existed to link to. Now that /features/:key is routed, every card carries it.
  test "index links each feature card to its public guide page" do
    get creative_comments_path(@creative)

    assert_response :success
    assert_includes @response.body, I18n.t("collavre.comments.empty_state.learn_more")
    %w[kollavy mention_agent slash_command chat_context automation_trigger topic_management add_user local_agent].each do |key|
      assert_includes @response.body, %(href="/features/#{key}?locale=en"),
                      "expected the #{key} card to link its guide in the active locale"
    end
  end

  test "index keeps the engine mount prefix in feature guide links" do
    get creative_comments_path(@creative), env: { "SCRIPT_NAME" => "/collavre" }

    assert_response :success
    %w[kollavy mention_agent slash_command chat_context automation_trigger topic_management add_user local_agent].each do |key|
      assert_includes @response.body, %(href="/collavre/features/#{key}?locale=en"),
                      "expected the #{key} card guide to retain the mount prefix"
    end
  end

  test "index hides dismissed feature cards but keeps the rest" do
    @user.update!(dismissed_notices: [ "slash_command" ])

    get creative_comments_path(@creative)

    assert_response :success
    assert_not_includes @response.body, %(data-key="slash_command")
    assert_includes @response.body, %(data-key="add_user")
  end

  test "index shows the minimal empty state once every card is dismissed" do
    @user.update!(dismissed_notices: %w[kollavy mention_agent slash_command chat_context automation_trigger topic_management add_user local_agent])

    get creative_comments_path(@creative)

    assert_response :success
    assert_includes @response.body, I18n.t("collavre.comments.empty_state.minimal_prompt")
    assert_not_includes @response.body, "feature-card-grid"
  end

  test "index hides the add_user card for a user without admin permission" do
    non_admin = users(:two)
    grant_read_access_to_other_user(user: non_admin, permission: :feedback)
    delete session_path
    post session_path, params: { email: non_admin.email, password: "password" }

    get creative_comments_path(@creative)

    assert_response :success
    assert_not_includes @response.body, %(data-key="add_user")
    assert_includes @response.body, %(data-key="slash_command")
  end

  test "index hides the slash_command card for a user without feedback permission" do
    read_only = users(:two)
    grant_read_access_to_other_user(user: read_only, permission: :read)
    delete session_path
    post session_path, params: { email: read_only.email, password: "password" }

    get creative_comments_path(@creative)

    assert_response :success
    assert_not_includes @response.body, %(data-key="slash_command")
    assert_includes @response.body, %(data-key="topic_management")
  end

  test "index hides the slash_command card for an archived creative even for the owner" do
    @creative.update!(archived_at: Time.current)

    get creative_comments_path(@creative)

    assert_response :success
    assert_not_includes @response.body, %(data-key="slash_command")
    assert_includes @response.body, %(data-key="topic_management")
  end

  test "index shows a no-results message instead of feature cards when a search has no matches" do
    get creative_comments_path(@creative), params: { search: "no such comment exists" }

    assert_response :success
    assert_includes @response.body, 'id="no-search-results"'
    assert_includes @response.body, I18n.t("collavre.comments.empty_state.no_search_results")
    assert_not_includes @response.body, 'id="no-comments"'
  end

  test "index shows feature cards for an empty topic in an existing conversation" do
    @creative.comments.create!(content: "Main lane comment", user: @user)
    empty_topic = @creative.topics.create!(name: "Fresh", user: @user)

    get creative_comments_path(@creative), params: { topic_id: empty_topic.id }

    assert_response :success
    assert_includes @response.body, 'id="no-comments"'
    assert_includes @response.body, I18n.t("collavre.comments.empty_state.title")
    assert_includes @response.body, %(data-key="mention_agent")
    assert_includes @response.body, %(data-key="kollavy")
    assert_select "a.feature-card-guide-link[href=?]", "/features/kollavy?locale=#{I18n.locale}"
  end

  test "index still shows feature cards for an empty topic when the creative has no comments at all" do
    empty_topic = @creative.topics.create!(name: "Fresh", user: @user)

    get creative_comments_path(@creative), params: { topic_id: empty_topic.id }

    assert_response :success
    assert_includes @response.body, 'id="no-comments"'
    assert_includes @response.body, %(data-key="mention_agent")
    assert_includes @response.body, %(data-key="kollavy")
    assert_select "a.feature-card-guide-link[href=?]", "/features/kollavy?locale=#{I18n.locale}"
  end

  # A comment from another participant arrives as a Turbo Stream append into
  # #comments-list and never reaches comments--form#removePlaceholder, so every
  # empty-list state has to clear itself via comments--placeholder.
  test "index wires the discovery cards to the placeholder controller" do
    get creative_comments_path(@creative)

    assert_response :success
    assert_includes @response.body, %(data-controller="comments--feature-cards comments--placeholder")
  end

  test "the PC agent card offers a follow-along button that restarts its guide" do
    get creative_comments_path(@creative)

    assert_response :success
    assert_select ".feature-card[data-key=local_agent] a.feature-card-action[href=?][data-turbo-method=post]",
                  collavre.onboarding_replay_path(group: :local_agent),
                  text: I18n.t("collavre.comments.empty_state.cards.local_agent.action")

    get creative_comments_path(@creative), env: { "SCRIPT_NAME" => "/collavre" }
    assert_select "a.feature-card-action[href=?]", "/collavre/onboarding_replay?group=local_agent"
  end

  test "index wires the no-results message to the placeholder controller" do
    get creative_comments_path(@creative), params: { search: "no such comment exists" }

    assert_response :success
    assert_includes @response.body,
                    %(<div id="no-search-results" class="comments-placeholder" data-controller="comments--placeholder">)
  end

  test "index wires empty-topic feature cards to the placeholder controller" do
    @creative.comments.create!(content: "Main lane comment", user: @user)
    empty_topic = @creative.topics.create!(name: "Fresh", user: @user)

    get creative_comments_path(@creative), params: { topic_id: empty_topic.id }

    assert_response :success
    assert_includes @response.body, 'data-controller="comments--feature-cards comments--placeholder"'
  end

  def participant_json(user)
    JSON.parse(response.body).fetch("users").find { |entry| entry["id"] == user.id }
  end

  test "deciding an agent-initiated approval request relays the reason and the decider" do
    comment = approval_request_comment(request_id: "approval-deny")

    payload = capture_broadcasts("agent:user:#{comment.user_id}") do
      post deny_creative_comment_path(@creative, comment), params: { reason: "  too risky  " }
    end.first

    assert_response :success
    assert_equal "deny", payload["behavior"]
    assert_equal "too risky", payload["reason"]
    assert_equal @user.id, payload["decided_by"]
    assert_equal @user.display_name, payload["decided_by_name"]
    # the decided comment shows the reason in place of the reason box
    assert_includes @response.body, "too risky"
    assert_equal "too risky", comment.reload.claude_channel_permission_reason
  end

  test "an undecided approval request renders the reason box for the approver" do
    topic = @creative.topics.create!(name: "Approval topic", user: @user)
    approval_request_comment(request_id: "approval-pending", topic: topic)

    get creative_comments_path(@creative), params: { topic_id: topic.id }

    assert_response :success
    assert_select "[data-approval-reason]", count: 1
  end

  test "a reason posted against a relayed tool prompt is ignored" do
    comment = claude_channel_permission_comment(request_id: "req-no-reason")

    payload = capture_broadcasts("agent:user:#{comment.user_id}") do
      post approve_creative_comment_path(@creative, comment), params: { reason: "ignored" }
    end.first

    assert_response :success
    assert_equal %w[type request_id behavior agent_id].sort, payload.keys.sort
    assert_nil comment.reload.claude_channel_permission_reason
  end
end
