# frozen_string_literal: true

require "test_helper"

module Collavre
  class CreativeChildAddedTest < ActiveSupport::TestCase
    teardown { ActiveJob::Base.queue_adapter = @adapter }

    setup do
      @adapter = ActiveJob::Base.queue_adapter
      ActiveJob::Base.queue_adapter = :test
      @user = users(:one)
      @context = Creative.create!(user: @user, description: "Rules")
      @root = Creative.create!(user: @user, description: "Root", data: { "context_ids" => [ @context.id ] })
      @parent = Creative.create!(user: @user, description: "Stage", parent: @root)
      clear_enqueued_jobs
    end

    test "a child created under a tree with linked context raises child_added" do
      child = Creative.create!(user: @user, description: "New", parent: @parent)

      assert_enqueued_with(job: ChildAddedJob, args: [ child.id, @parent.id ])
    end

    test "a tree linking only system contexts raises child_added" do
      deck = Creative.create!(user: @user, description: "Deck", data: { "system_context_ids" => [ @context.id ] })
      child = Creative.create!(user: @user, description: "Slide", parent: deck)

      assert_enqueued_with(job: ChildAddedJob, args: [ child.id, deck.id ])
    end

    test "a creative moved in raises child_added for its new parent" do
      loose = Creative.create!(user: @user, description: "Loose")
      clear_enqueued_jobs

      loose.update!(parent: @parent)
      assert_enqueued_with(job: ChildAddedJob, args: [ loose.id, @parent.id ])

      clear_enqueued_jobs
      loose.update!(description: "Renamed")
      loose.update!(parent: nil)
      assert_no_enqueued_jobs(only: ChildAddedJob)
    end

    test "trees without linked context, rules, inboxes and bulk imports do not raise it" do
      plain = Creative.create!(user: @user, description: "Plain")
      Creative.create!(user: @user, description: "Plain child", parent: plain)
      Creative.create!(user: @user, description: "Rule", parent: @parent, data: { "kind" => "workflow_rule" })
      Creative.create!(user: @user, description: "Inbox", parent: @parent, data: { "kind" => "inbox" })
      Creative.create!(user: @user, description: "Imported", parent: @parent, bulk_imported: true)
      MarkdownImporter.import("- one\n- two", parent: @parent, user: @user)

      assert_no_enqueued_jobs(only: ChildAddedJob)
    end

    test "a linked creative always raises it; the job resolves its origin's context" do
      origin = Creative.create!(user: @user, description: "Origin")
      plain = Creative.create!(user: @user, description: "Plain")
      clear_enqueued_jobs

      link = Creative.create!(user: @user, description: "Link", parent: plain, origin: origin)
      assert_enqueued_with(job: ChildAddedJob, args: [ link.id, plain.id ])
    end
  end
end
