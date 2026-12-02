# frozen_string_literal: true

require "test_helper"

module Creatives
  class TypeTransitionTest < ActiveSupport::TestCase
    setup do
      @user = users(:one)
      Current.session = @user.sessions.create!
      @parent = Creative.create!(user: @user, description: "Parent", progress: 0)
      @creative = Creative.create!(user: @user, description: "Rule candidate", progress: 0, parent: @parent)
    end

    teardown { Current.reset }

    test "admins convert a childless creative into a workflow rule" do
      apply("workflow_rule")
      assert_empty @creative.errors
      assert_equal "workflow_rule", @creative.creative_type
    end

    test "workflow rules are never converted back" do
      @creative.update!(data: { "kind" => "workflow_rule" })
      %w[project inbox].push("").each do |target|
        assert_error "protected", target
      end
    end

    test "inboxes can be neither entered nor left" do
      assert_error "protected", "inbox"
      @creative.update!(data: { "kind" => "inbox" })
      assert_error "protected", "workflow_rule"
    end

    test "non-admins cannot convert into a workflow rule" do
      perform_enqueued_jobs { CreativeShare.create!(creative: @parent, user: users(:two), permission: :write) }
      @user = users(:two)
      assert_error "admin_required", "workflow_rule"
    end

    # A rule applies wherever its document is connected as context, so a writer
    # who owns a child must not plant a rule in a document others rely on.
    test "admins of the child alone cannot convert it without admin on the parent document" do
      perform_enqueued_jobs do
        CreativeShare.create!(creative: @parent, user: users(:two), permission: :write)
        CreativeShare.create!(creative: @creative, user: users(:two), permission: :admin)
      end
      @user = users(:two)
      assert @creative.has_permission?(@user, :admin)
      assert_error "admin_required", "workflow_rule"
    end

    test "rules may live under any active ordinary document, including typed and nested ones" do
      project = Creative.create!(user: @user, description: "Project", progress: 0, data: { "kind" => "project" })
      folder = Creative.create!(user: @user, description: "Folder", progress: 0, parent: project)
      [ project, folder ].each do |parent|
        candidate = Creative.create!(user: @user, description: "Candidate", progress: 0, parent:)
        apply("workflow_rule", creative: candidate)
        assert_empty candidate.errors
        assert_equal "workflow_rule", candidate.creative_type
      end
    end

    test "rules need a parent that is active and neither an inbox nor another rule" do
      root = Creative.create!(user: @user, description: "Root", progress: 0)
      assert_error "incompatible", "workflow_rule", creative: root

      inbox = Creative.inbox_for(@user)
      inboxed = Creative.create!(user: @user, description: "Inboxed", progress: 0, parent: inbox)
      assert_error "incompatible", "workflow_rule", creative: inboxed

      rule = Creative.create!(user: @user, description: "Rule", progress: 0, parent: @parent,
                              data: { "kind" => "workflow_rule" })
      under_rule = Creative.create!(user: @user, description: "Under rule", progress: 0, parent: rule)
      assert_error "incompatible", "workflow_rule", creative: under_rule

      @parent.update!(archived_at: Time.current)
      assert_error "incompatible", "workflow_rule"
    end

    test "a linked parent resolves to its origin document" do
      origin = Creative.create!(user: @user, description: "Origin", progress: 0)
      linked_parent = Creative.create!(user: @user, description: "Link", origin: origin)
      child = Creative.new(user: @user, description: "Child", progress: 0)
      child.parent = linked_parent
      child.valid?
      apply("workflow_rule", creative: child)
      assert_empty child.errors
    end

    test "documents holding rules can change type freely" do
      Creative.create!(user: @user, description: "Rule", progress: 0, parent: @parent,
                       data: { "kind" => "workflow_rule" })
      apply("project", creative: @parent)
      assert_empty @parent.errors
      assert_equal "project", @parent.creative_type
    end

    test "rule settings on a non-rule block type changes" do
      @creative.update!(data: { "workflow_rule" => { "on" => "comment_created" } })
      assert_error "data_present", "project"
    end

    test "a linked placement under an inbox cannot turn its origin into a rule" do
      linked = Creative.create!(user: @user, description: "Link", origin: @creative, parent: Creative.inbox_for(@user))
      assert_error "incompatible", "workflow_rule", placement: linked
    end

    test "creatives with children, trigger settings, or an origin cannot become rules" do
      Creative.create!(user: @user, description: "Child", progress: 0, parent: @creative)
      assert_error "incompatible", "workflow_rule"

      triggered = Creative.create!(user: @user, description: "Triggered", progress: 0, parent: @parent,
                                   data: { "trigger" => { "on_child_enter" => false } })
      assert_error "incompatible", "workflow_rule", creative: triggered

      shell = Creative.new(user: @user, description: "Shell", origin: triggered, parent: @parent)
      assert_error "incompatible", "workflow_rule", creative: shell
    end

    test "new children of an admin's creative may be created as rules" do
      rule = Creative.new(user: @user, description: "New rule", parent: @parent)
      Collavre::Creatives::TypeTransition.new(rule, "workflow_rule", @user).apply
      assert_empty rule.errors
      assert rule.workflow_rule?
    end

    private

    def apply(input, creative: @creative, placement: nil)
      Collavre::Creatives::TypeTransition.new(creative, input, @user, placement: placement).apply
    end

    def assert_error(key, input, creative: @creative, placement: nil)
      before = creative.data.deep_dup
      apply(input, creative:, placement:)
      assert_equal [ I18n.t("collavre.creatives.types.errors.#{key}") ], creative.errors[:base], "#{input.inspect} -> #{key}"
      assert_equal before, creative.data
      creative.errors.clear
    end
  end
end
