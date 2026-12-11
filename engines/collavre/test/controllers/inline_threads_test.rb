# frozen_string_literal: true

require "test_helper"

# Inline threads end to end at the HTTP boundary: posting into a thread, the
# main list leaving threads out but carrying them inside their message, and
# deciding a proposed revision.
class InlineThreadsTest < ActionDispatch::IntegrationTest
  ANCHOR = "ul1/li2:0a1b2c3d"

  setup do
    @user = users(:one)
    @agent = users(:ai_bot)
    @creative = Creative.create!(user: @user, description: "Plan")
    @topic = @creative.topics.create!(name: "Plan", user: @user)
    @message = @creative.comments.create!(content: "- a\n- b", user: @agent, topic: @topic, skip_dispatch: true)
    sign_in_as @user, password: "password"
  end

  def thread_comment(**attributes)
    @creative.comments.create!({ content: "why b?", user: @user, quoted_comment: @message, inline_anchor: ANCHOR,
                                 quoted_text: "b", review_type: :question, skip_dispatch: true }.merge(attributes))
  end

  def propose(content = "- a\n- c", requester: @user)
    review = thread_comment(review_type: nil, content: "make b c", user: requester)
    reply = @creative.comments.create!(content: content, user: @agent, skip_dispatch: true, **review.inline_reply_attributes)
    @message.reload.comment_versions.create!(content: content, version_number: @message.next_version_number,
                                             review_comment: review, base_version: review.inline_base_version,
                                             proposal_comment: reply)
  end

  test "posting into a thread renders the thread comment and keeps it off the main stream" do
    assert_difference -> { @creative.comments.inline_threads.count }, 1 do
      post creative_comments_path(@creative), params: { comment: {
        content: "why b?", quoted_comment_id: @message.id, inline_anchor: ANCHOR, quoted_text: "b",
        review_type: "question"
      } }
    end

    assert_response :created
    comment = @creative.comments.inline_threads.last
    assert_equal [ @message.id, ANCHOR, @topic.id, "b" ],
                 [ comment.quoted_comment_id, comment.inline_anchor, comment.topic_id, comment.quoted_text ]
    assert_select ".inline-thread-comment#comment_#{comment.id}[data-inline-anchor='#{ANCHOR}'][data-inline-threads-target='comment']" do
      assert_select ".inline-thread-content", text: "why b?"
      assert_select ".inline-thread-mode", count: 0
    end
    assert_select ".comment-item", count: 0
  end

  test "a thread message keeps the passage it was started from and offers to show it" do
    anchors = [ { kind: "comment", text: "b", ranges: [ { id: @message.id, start: 2, end: 3, text: "b" } ] } ]
    post creative_comments_path(@creative), params: { comment: {
      content: "why b?", quoted_comment_id: @message.id, inline_anchor: ANCHOR, quoted_text: "b",
      review_type: "question", quote_anchors: anchors.to_json
    } }

    assert_response :created
    comment = @creative.comments.inline_threads.last
    assert_equal anchors.map(&:deep_stringify_keys), comment.quote_anchors
    assert_select ".inline-thread-comment.comment-has-quote-source#comment_#{comment.id}" do |elements|
      assert_equal @message.id, JSON.parse(elements.first["data-quote-source"])["commentId"]
      assert_select "button.comment-quoted-block.inline-thread-quote", text: "b"
    end
  end

  test "a message quoting a document hosts a thread; its answer's draft shows inside that thread" do
    section = Creative.create!(user: @user, description: "<p>Section</p>", parent: @creative)
    quote = @creative.comments.create!(content: "> Section", user: @user, topic: @topic, quoted_creative: section,
                                       quoted_text: "Section", skip_dispatch: true)
    task = Task.create!(agent: @agent, creative: @creative, topic_id: @topic.id, name: "Review", status: "done",
                        trigger_comment_id: quote.id)
    answer = @creative.comments.create!(content: "Done", user: @agent, task: task, skip_dispatch: true,
                                        **quote.inline_reply_attributes)
    set = Collavre::CreativeChangeSet.create!(actor_kind: "agent", origin: "tool", status: "draft", user: @agent,
                                              task: task, anchor_creative: @creative)
    set.creative_changes.create!(creative_id: section.id, operation: "update", position: 0,
                                 before: { "description" => "a" }, after: { "description" => "b" })

    get creative_comments_path(@creative, topic_id: @topic.id)

    assert_response :success
    assert_select ".comment-item#comment_#{@message.id}[data-thread-host='false']"
    assert_select ".comment-item#comment_#{quote.id}[data-thread-host='true']" do
      assert_select ".inline-thread-store #comment_#{answer.id}[data-inline-anchor='message:00000000']" do
        assert_select ".creative-quote-review[data-proposal-state='draft']"
      end
    end
    assert_select "#comment_#{answer.id}[data-action~='creative-history:applied->inline-threads#changeDecided']"
  end

  test "a malformed anchor is rejected and the anchor cannot be edited afterwards" do
    post creative_comments_path(@creative), params: { comment: { content: "x", quoted_comment_id: @message.id, inline_anchor: "nope" } }
    assert_response :unprocessable_entity

    comment = thread_comment
    patch creative_comment_path(@creative, comment), params: { comment: { content: "edited", inline_anchor: "p1:ffffffff" } }
    assert_response :success
    assert_equal [ "edited", ANCHOR ], comment.reload.values_at(:content, :inline_anchor)
  end

  test "the list leaves thread comments out and carries them inside their message" do
    question = thread_comment
    review = thread_comment(review_type: nil, content: "make b c")
    proposal = propose

    get creative_comments_path(@creative, topic_id: @topic.id)

    assert_response :success
    assert_select ".comment-item", count: 1
    assert_select "#comment_#{@message.id}[data-controller='comment inline-threads']" do
      assert_select "#inline_threads_#{@message.id}[hidden][data-inline-threads-target='store'][data-i18n]" do
        assert_select ".inline-thread-comment", count: 4
        assert_select "#comment_#{question.id} .inline-thread-delete[data-url='#{creative_comment_path(@creative, question)}']"
        assert_select "#comment_#{review.id} .inline-thread-mode", text: I18n.t("collavre.comments.review_button")
        assert_select "#comment_#{proposal.proposal_comment_id} .inline-proposal--pending" do
          assert_select "del.inline-proposal-row--removed", text: "- b"
          assert_select "ins.inline-proposal-row--added", text: "- c"
          assert_select ".inline-proposal-apply[data-url='#{apply_creative_comment_proposal_path(@creative, @message, proposal)}'][data-stale='false']"
          assert_select ".inline-proposal-reject[data-url='#{reject_creative_comment_proposal_path(@creative, @message, proposal)}']"
        end
      end
    end
    ui = JSON.parse(css_select("#inline_threads_#{@message.id}").first["data-i18n"])
    assert_equal I18n.t("collavre.comments.inline_thread.ui.ask"), ui["ask"]
  end

  test "pagination and deep links work on the main stream" do
    question = thread_comment
    later = @creative.comments.create!(content: "later", user: @user, topic: @topic, skip_dispatch: true)

    get creative_comments_path(@creative, topic_id: @topic.id, after_id: @message.id)
    assert_select ".comment-item", count: 1
    assert_select "#comment_#{later.id}"

    get creative_comments_path(@creative, around_comment_id: question.id)
    assert_equal @topic.id.to_s, response.headers["X-Topic-Id"]
    assert_select "#comment_#{@message.id}.comment-item #comment_#{question.id}.inline-thread-comment"
  end

  test "system, private and streaming messages carry no thread store" do
    @creative.comments.create!(content: "note", user: nil, topic: @topic, skip_default_user: true)

    get creative_comments_path(@creative, topic_id: @topic.id)
    assert_select ".comment-item", count: 2
    assert_select ".inline-thread-store", count: 1

    html = ApplicationController.render(partial: "collavre/comments/comment", locals: { comment: @message, streaming: true })
    assert_not_includes html, "inline-thread-store"
    assert_includes html, 'data-controller="comment"'
  end

  test "a follow-up joins the thread it names, and an edit cannot move it to another" do
    first = thread_comment
    other = thread_comment(inline_anchor: "p1:ffffffff")

    post creative_comments_path(@creative), params: { comment: {
      content: "and now?", quoted_comment_id: @message.id, inline_anchor: "ul1/li3:99999999", inline_root_id: first.id,
      quoted_text: "b, edited", review_type: "question"
    } }
    assert_response :created
    follow_up = @creative.comments.inline_threads.last
    assert_equal first.id, follow_up.inline_root_id
    assert_select ".inline-thread-comment[data-inline-root='#{first.id}'][data-inline-anchor='ul1/li3:99999999']"

    patch creative_comment_path(@creative, follow_up), params: { comment: { content: "edited", inline_root_id: other.id } }
    assert_equal [ "edited", first.id ], follow_up.reload.values_at(:content, :inline_root_id)

    post creative_comments_path(@creative), params: { comment: {
      content: "x", quoted_comment_id: @message.id, inline_anchor: ANCHOR, inline_root_id: 0, review_type: "question"
    } }
    assert_response :unprocessable_entity
  end

  test "the version navigator leaves undecided and rejected proposals to their thread" do
    pending = propose
    rejected = propose("- a\n- d")
    rejected.update!(rejected_at: Time.current)
    base = pending.base_version
    versions_path = creative_comment_versions_path(@creative, @message)

    get versions_path, headers: { "Accept" => "application/json" }
    assert_equal [ [ base.id ], 1 ], [ response.parsed_body["versions"].pluck("id"), response.parsed_body["total"] ]

    [ pending, rejected ].each do |proposal|
      post select_creative_comment_version_path(@creative, @message, proposal)
      assert_response :not_found
      delete creative_comment_version_path(@creative, @message, proposal)
      assert_response :not_found
    end
    assert_equal [ "- a\n- b", base.id ], @message.reload.values_at(:content, :selected_version_id)
    assert_equal :pending, pending.reload.proposal_state

    # One selectable version is nothing to navigate.
    get creative_comments_path(@creative, topic_id: @topic.id)
    assert_select ".inline-proposal--pending"
    assert_select ".comment-version-navigator", count: 0

    post apply_creative_comment_proposal_path(@creative, @message, pending)
    get versions_path, headers: { "Accept" => "application/json" }
    assert_equal [ base.id, pending.id ], response.parsed_body["versions"].pluck("id")

    # Deleting the selected version falls back to a selectable one, never the rejected proposal.
    delete creative_comment_version_path(@creative, @message, pending)
    assert_equal [ base.id, 1 ], response.parsed_body.values_at("selected_version_id", "total")
  end

  test "applying a proposal selects it as the message" do
    proposal = propose

    post apply_creative_comment_proposal_path(@creative, @message, proposal)

    assert_response :success
    # The answer is the message as it reads now: v2, the proposal settled.
    assert_select ".comment-item#comment_#{@message.id} .comment-version-indicator", text: "v2/2"
    assert_select ".inline-proposal--applied .inline-proposal-actions", count: 0
    assert_equal [ "- a\n- c", proposal.id ], @message.reload.values_at(:content, :selected_version_id)

    get creative_comments_path(@creative, topic_id: @topic.id)
    assert_select ".inline-proposal--applied .inline-proposal-actions", count: 0
    assert_select ".comment-version-indicator", text: "v2/2"
  end

  test "a stale proposal is applied only when forced" do
    proposal = propose
    @message.update_columns(content: "edited meanwhile")

    get creative_comments_path(@creative, topic_id: @topic.id)
    assert_select ".inline-proposal--stale .inline-proposal-warning"
    assert_select ".inline-proposal-apply[data-stale='true']"

    post apply_creative_comment_proposal_path(@creative, @message, proposal)
    assert_response :conflict
    assert_equal I18n.t("collavre.comments.inline_thread.proposal.stale"), response.parsed_body["error"]
    assert_equal "edited meanwhile", @message.reload.content

    post apply_creative_comment_proposal_path(@creative, @message, proposal), params: { force: "true" }
    assert_response :success
    assert_equal "- a\n- c", @message.reload.content
  end

  test "rejecting sets the proposal aside and blocks a later apply" do
    proposal = propose

    post reject_creative_comment_proposal_path(@creative, @message, proposal)
    assert_response :success
    assert_select ".comment-item#comment_#{@message.id} .inline-proposal--rejected"
    assert proposal.reload.rejected?

    get creative_comments_path(@creative, topic_id: @topic.id)
    assert_select ".inline-proposal--rejected .inline-proposal-actions", count: 0

    post apply_creative_comment_proposal_path(@creative, @message, proposal), params: { force: "true" }
    assert_response :conflict
    assert_equal I18n.t("collavre.comments.inline_thread.proposal.rejected"), response.parsed_body["error"]
    assert_equal "- a\n- b", @message.reload.content
  end

  # Each request loads the proposal before it takes the message's lock, so a
  # decision that lands in between must still be seen.
  def with_decision_landing_first(decision, &request)
    build = Collavre::Comments::ProposalsController.method(:new)
    racing = lambda do
      build.call.tap do |controller|
        controller.define_singleton_method(:authorize_decision!) do
          decision.call
          super()
        end
      end
    end
    Collavre::Comments::ProposalsController.stub(:new, racing, &request)
  end

  test "a reject that lands while an apply is waiting for the lock wins" do
    proposal = propose
    reject = -> { Collavre::CommentVersion.where(id: proposal.id).update_all(rejected_at: Time.current) }

    with_decision_landing_first(reject) { post apply_creative_comment_proposal_path(@creative, @message, proposal) }

    assert_response :conflict
    assert_equal I18n.t("collavre.comments.inline_thread.proposal.rejected"), response.parsed_body["error"]
    assert_equal "- a\n- b", @message.reload.content
  end

  test "an apply that lands while a reject is waiting for the lock wins" do
    proposal = propose
    apply = -> { Collavre::CommentVersion.where(id: proposal.id).update_all(applied_at: Time.current) }

    with_decision_landing_first(apply) { post reject_creative_comment_proposal_path(@creative, @message, proposal) }

    assert_response :conflict
    assert_not proposal.reload.rejected?
  end

  test "an applied proposal stays applied: it is neither rejected nor applied again" do
    proposal = propose
    post apply_creative_comment_proposal_path(@creative, @message, proposal)
    assert proposal.reload.applied?

    post reject_creative_comment_proposal_path(@creative, @message, proposal)
    assert_response :conflict
    assert_not proposal.reload.rejected?

    # The message moves on to a later version; the proposal still reads as applied.
    later = @message.comment_versions.create!(content: "later", version_number: @message.next_version_number)
    @message.update!(later.comment_attributes)
    assert_equal :applied, proposal.reload.proposal_state

    post apply_creative_comment_proposal_path(@creative, @message, proposal), params: { force: "true" }
    assert_response :conflict
    assert_equal I18n.t("collavre.comments.inline_thread.proposal.already_applied"), response.parsed_body["error"]
    assert_equal "later", @message.reload.content
  end

  test "only the requester, the author or an admin decides, and only proposals can be decided" do
    outsider = users(:two)
    CreativeShare.create!(creative: @creative, user: outsider, shared_by: @user, permission: :feedback)
    mine = propose
    plain = @message.comment_versions.create!(content: "x", version_number: @message.next_version_number)

    post apply_creative_comment_proposal_path(@creative, @message, plain)
    assert_response :not_found

    sign_in_as outsider, password: "password"
    post apply_creative_comment_proposal_path(@creative, @message, mine)
    assert_response :forbidden
    assert_equal "- a\n- b", @message.reload.content

    theirs = propose("- a\n- d", requester: outsider)
    post reject_creative_comment_proposal_path(@creative, @message, theirs)
    assert_response :success
  end

  test "an identical proposal says there is nothing to change" do
    propose(@message.content)

    get creative_comments_path(@creative, topic_id: @topic.id)

    assert_select ".inline-proposal-empty", text: I18n.t("collavre.comments.inline_thread.proposal.no_changes")
  end

  test "a long diff is cut to its hunks" do
    @message.update_columns(content: %w[a b c d e f g].join("\n"))
    propose(%w[A b c d e f G].join("\n"))

    get creative_comments_path(@creative, topic_id: @topic.id)

    assert_select ".inline-proposal-row--gap", count: 1
    assert_select ".inline-proposal-row:not(.inline-proposal-row--gap):not(del):not(ins)", count: 2
  end

  test "every string exists in both locales" do
    keys = I18n.t("collavre.comments.inline_thread", locale: :en)
    flatten = ->(hash, prefix) { hash.flat_map { |k, v| v.is_a?(Hash) ? flatten.call(v, "#{prefix}.#{k}") : "#{prefix}.#{k}" } }
    flatten.call(keys, "collavre.comments.inline_thread").each do |key|
      assert I18n.exists?(key, :ko), "missing ko: #{key}"
    end
    assert_equal flatten.call(keys, "x").sort, flatten.call(I18n.t("collavre.comments.inline_thread", locale: :ko), "x").sort
  end
end
