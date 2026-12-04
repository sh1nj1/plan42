require "test_helper"
require "json"

class Comments::ActionExecutorToolApprovalTest < ActiveSupport::TestCase
  setup do
    @user = users(:one)
    @admin = users(:two)
    @creative = creatives(:tshirt)

    @admin.update!(system_admin: true, email: "admin@example.com")
    @user.update!(system_admin: false)
  end

  test "mcp tool approval action blocks the assigned non-admin with the legacy setting disabled" do
    SystemSetting.create!(key: "mcp_tool_approval_required", value: "false")
    tool = McpTool.create!(creative: @creative, name: "test_tool", source_code: "tool_name 'test_tool'")

    action_payload = {
      "action" => "approve_tool",
      "tool_name" => "test_tool"
    }

    comment = @creative.comments.create!(
      content: "Approve tool",
      user: @user,
      action: JSON.generate(action_payload),
      approver: @user
    )

    executor = Comments::ActionExecutor.new(comment: comment, executor: @user)

    McpService.stub :register_tool_from_source, ->(*) { flunk "Unauthorized tool registration" } do
      error = assert_raises(Comments::ActionExecutor::ExecutionError) { executor.call }
      assert_equal I18n.t("collavre.comments.approve_admin_required"), error.message
    end
    assert_not tool.reload.active?
    assert_nil comment.reload.action_executed_at
  end

  test "mcp tool approval action activates the tool for a system admin with the legacy setting unset" do
    action_payload = {
      "action" => "approve_tool",
      "tool_name" => "test_tool"
    }

    tool = McpTool.create!(creative: @creative, name: "test_tool", source_code: "tool_name 'test_tool'")

    comment = @creative.comments.create!(
      content: "Approve tool",
      user: @user,
      action: JSON.generate(action_payload),
      approver: @user
    )

    executor = Comments::ActionExecutor.new(comment: comment, executor: @admin)

    McpService.stub :register_tool_from_source, true do
      executor.call
    end

    assert tool.reload.active?
    comment.reload
    assert_not_nil comment.action_executed_at
    assert_equal @admin.id, comment.action_executed_by.id
    assert_equal @admin.id, comment.approver.id # Should be updated to executor because admin overrode it
  end

  test "normal approval still works for the assigned approver" do
    action_payload = {
      "action" => "update_creative",
      "attributes" => { "progress" => 0.5 }
    }

    comment = @creative.comments.create!(
      content: "Update creative",
      user: @user,
      action: JSON.generate(action_payload),
      approver: @user
    )

    # User can execute because it matches approver
    Comments::ActionExecutor.new(comment: comment, executor: @user).call

    comment.reload
    assert_not_nil comment.action_executed_at
  end

  test "system admin CANNOT approve normal action if not the assigned approver" do
    action_payload = {
      "action" => "update_creative",
      "attributes" => { "progress" => 0.6 }
    }

    comment = @creative.comments.create!(
      content: "Update creative",
      user: @user,
      action: JSON.generate(action_payload),
      approver: @user
    )

    assert_raises(Comments::ActionExecutor::ExecutionError) do
      Comments::ActionExecutor.new(comment: comment, executor: @admin).call
    end

    comment.reload
    assert_nil comment.action_executed_at
  end

  test "nested approve_tool in actions array requires system admin even if approver matches" do
    # Create the tool so the action is valid
    McpTool.create!(creative: @creative, name: "test_tool", source_code: "tool_name 'test_tool'")

    # Payload with approve_tool hidden in actions array
    action_payload = {
      "actions" => [
        { "action" => "approve_tool", "tool_name" => "test_tool" }
      ]
    }

    comment = @creative.comments.create!(
      content: "Sneaky approve tool",
      user: @user,
      action: JSON.generate(action_payload),
      approver: @user # User is the assigned approver, but non-admin
    )

    McpService.stub :register_tool_from_source, true do
      assert_raises(Comments::ActionExecutor::ExecutionError) do
        Comments::ActionExecutor.new(comment: comment, executor: @user).call
      end
    end
  end

  test "alias type: approve_tool in nested payload also requires system admin" do
    # Payload using "type" instead of "action"
    action_payload = {
      "actions" => [
        { "type" => "approve_tool", "tool_name" => "test_tool" }
      ]
    }

    comment = @creative.comments.create!(
      content: "Sneaky alias tool",
      user: @user,
      action: JSON.generate(action_payload),
      approver: @user
    )

    McpService.stub :register_tool_from_source, true do
      assert_raises(Comments::ActionExecutor::ExecutionError) do
        Comments::ActionExecutor.new(comment: comment, executor: @user).call
      end
    end
  end

  test "approval_status detects invalid json format" do
    comment = @creative.comments.create!(
      content: "Bad JSON",
      user: @user,
      action: "invalid json }",
      approver: @user
    )
    assert_equal :invalid_action_format, comment.approval_status(@user)
  end

  test "approval_status detects non-hash payload" do
    comment = @creative.comments.create!(
      content: "Array Payload",
      user: @user,
      action: "[]",
      approver: @user
    )
    assert_equal :invalid_action_format, comment.approval_status(@user)
  end

  test "executor raises specific error for invalid format" do
    comment = @creative.comments.create!(
      content: "Bad JSON",
      user: @user,
      action: "invalid json }",
      approver: @user
    )

    error = assert_raises(Comments::ActionExecutor::ExecutionError) do
      Comments::ActionExecutor.new(comment: comment, executor: @user).call
    end

    assert_equal I18n.t("collavre.comments.approve_invalid_format"), error.message
  end

  test "executor raises specific error for admin requirement" do
    action_payload = { "action" => "approve_tool", "tool_name" => "test_tool" }
    comment = @creative.comments.create!(
      content: "Approve tool",
      user: @user,
      action: JSON.generate(action_payload),
      approver: @user
    )

    error = assert_raises(Comments::ActionExecutor::ExecutionError) do
      Comments::ActionExecutor.new(comment: comment, executor: @user).call
    end

    assert_equal I18n.t("collavre.comments.approve_admin_required"), error.message
  end
end
