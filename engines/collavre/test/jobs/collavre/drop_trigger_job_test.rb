# frozen_string_literal: true

require "test_helper"

module Collavre
  # DropTriggerJob only drains jobs enqueued before Drop Trigger became a
  # child_added workflow rule.
  class DropTriggerJobTest < ActiveSupport::TestCase
    test "legacy jobs are logged and ignored" do
      parent = Creative.create!(user: users(:one), description: "Former container")
      child = Creative.create!(user: users(:one), parent: parent, description: "Child")
      logged = []

      Rails.logger.stub(:info, ->(message = nil, &) { logged << message.to_s }) do
        assert_no_difference [ "Comment.count", "Topic.count", "LoopRun.count", "Task.count" ] do
          DropTriggerJob.perform_now(parent.id, child.id)
        end
      end

      assert(logged.any? { |message| message.include?("[DropTriggerJob] Ignored legacy job for parent=#{parent.id} child=#{child.id}") })
    end
  end
end
