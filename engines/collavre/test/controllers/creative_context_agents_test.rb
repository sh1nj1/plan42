# frozen_string_literal: true

require "test_helper"
require_relative "../support/workflow_creative_helper"

# A rule only applies where a creative uses it as a context, so its agents'
# access is checked when contexts are added, and the user may grant it.
class CreativeContextAgentsTest < ActionDispatch::IntegrationTest
  include WorkflowCreativeHelper

  setup do
    @user = users(:one)
    sign_in_as @user, password: "password"
    @agent = users(:ai_bot)
    @agent.update!(created_by_id: @user.id)
    @workflow = create_rule_container
    @rule = create_workflow_rule(parent: @workflow, event: "child_added",
                                 handler: { "type" => "agent", "agent_ids" => [ @agent.id ] })
    @stage = create_workflow_creative(description: "Inbox stage")
  end

  test "adding a context whose rule names an agent without feedback reports the agent" do
    add_contexts(@stage, [ @workflow.id ])

    assert_response :success
    assert_equal [ { "id" => @agent.id, "name" => @agent.display_name } ], response.parsed_body.fetch("missing_agents")
    assert_equal [ @workflow.id ], @stage.reload.context_ids
  end

  test "a rule added directly as a context is checked too" do
    add_contexts(@stage, [ @rule.id ])

    assert_equal [ @agent.id ], missing_agent_ids
  end

  test "agents that can already respond on the creative are not reported" do
    share(@stage, @agent, :feedback)

    add_contexts(@stage, [ @workflow.id ])

    assert_empty missing_agent_ids
  end

  test "only newly added contexts are checked" do
    other = create_workflow_creative(description: "Notes")
    @stage.update!(data: { "context_ids" => [ @workflow.id ] })

    add_contexts(@stage, [ @workflow.id, other.id ])
    assert_empty missing_agent_ids

    patch update_contexts_creative_path(@stage), params: { context_order: [ other.id, @workflow.id ] }, as: :json
    assert_empty missing_agent_ids
  end

  test "auto, human and invisible agents are not reported" do
    @rule.update!(data: @rule.data.deep_merge("workflow_rule" => { "handler" => { "agent_ids" => [] } }))
    create_workflow_rule(parent: @workflow, sequence: 5)
    private_agent = users(:three)
    private_agent.update!(llm_vendor: "google", searchable: false)
    create_workflow_rule(parent: @workflow, sequence: 6,
                         handler: { "type" => "agent", "agent_ids" => [ private_agent.id ] })

    add_contexts(@stage, [ @workflow.id ])

    assert_empty missing_agent_ids
  end

  test "granting shares the creative with the missing agents with feedback permission" do
    other_user_agent = users(:three)
    other_user_agent.update!(llm_vendor: "google", searchable: false)
    @stage.update!(data: { "context_ids" => [ @workflow.id ] })

    perform_enqueued_jobs do
      post grant_context_agents_creative_path(@stage), params: { agent_ids: [ @agent.id, other_user_agent.id ] }, as: :json
    end

    assert_response :success
    assert_equal [ @agent.id ], response.parsed_body.fetch("granted_ids")
    assert_equal "feedback", CreativeShare.find_by!(creative: @stage, user: @agent).permission
    assert_nil CreativeShare.find_by(creative: @stage, user: other_user_agent)
    assert @stage.reload.has_permission?(@agent, :feedback)

    patch update_contexts_creative_path(@stage), params: { context_ids: [] }, as: :json
    add_contexts(@stage, [ @workflow.id ])
    assert_empty missing_agent_ids
  end

  test "granting upgrades an existing read share" do
    share(@stage, @agent, :read)
    @stage.update!(data: { "context_ids" => [ @workflow.id ] })

    post grant_context_agents_creative_path(@stage), params: { agent_ids: [ @agent.id ] }, as: :json

    assert_equal [ @agent.id ], response.parsed_body.fetch("granted_ids")
    assert_equal "feedback", CreativeShare.find_by!(creative: @stage, user: @agent).permission
    assert_equal 1, CreativeShare.where(creative: @stage, user: @agent).count
  end

  test "agents denied on an ancestor are neither reported nor granted" do
    parent = create_workflow_creative(description: "Restricted area")
    @stage.update!(parent: parent)
    share(parent, @agent, :no_access)

    add_contexts(@stage, [ @workflow.id ])
    assert_empty missing_agent_ids

    post grant_context_agents_creative_path(@stage), params: { agent_ids: [ @agent.id ] }, as: :json
    assert_empty response.parsed_body.fetch("granted_ids")
    assert_nil CreativeShare.find_by(creative: @stage, user: @agent)

    # A closer feedback share lifts the denial, so the agent is no longer missing either.
    middle = create_workflow_creative(description: "Shared area", parent: parent)
    @stage.update!(parent: middle)
    share(middle, @agent, :feedback)
    patch update_contexts_creative_path(@stage), params: { context_ids: [] }, as: :json
    add_contexts(@stage, [ @workflow.id ])
    assert_empty missing_agent_ids
  end

  test "an ancestor share that is not a denial does not block the grant" do
    parent = create_workflow_creative(description: "Shared area")
    @stage.update!(parent: parent)
    share(parent, @agent, :read)
    share(parent, users(:three), :no_access)

    add_contexts(@stage, [ @workflow.id ])

    assert_equal [ @agent.id ], missing_agent_ids
  end

  test "granting requires admin on the creative" do
    @stage.update!(data: { "context_ids" => [ @workflow.id ] })
    share(@stage, users(:two), :write)
    sign_in_as users(:two), password: "password"

    post grant_context_agents_creative_path(@stage), params: { agent_ids: [ @agent.id ] }, as: :json

    assert_response :forbidden
    assert_nil CreativeShare.find_by(creative: @stage, user: @agent)
  end

  private

  def add_contexts(creative, ids)
    patch update_contexts_creative_path(creative), params: { context_ids: ids }, as: :json
  end

  def missing_agent_ids
    response.parsed_body.fetch("missing_agents").map { |agent| agent["id"] }
  end

  def share(creative, user, permission)
    perform_enqueued_jobs do
      CreativeShare.create!(creative: creative, user: user, permission: permission)
    end
  end
end
