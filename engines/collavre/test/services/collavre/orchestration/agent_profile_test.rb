# frozen_string_literal: true

require "test_helper"

module Collavre
  module Orchestration
    class AgentProfileTest < ActiveSupport::TestCase
      setup do
        @agent = users(:ai_bot)
        @owner = users(:one)
      end

      test "role summary is the squished system prompt capped at 300 characters" do
        @agent.update!(system_prompt: "You  review\n\nRails   code. #{'x' * 400}")

        role = AgentProfile.for(@agent).role_summary

        assert role.start_with?("You review Rails code. x")
        assert_equal AgentProfile::ROLE_SUMMARY_LIMIT, role.length
        assert role.end_with?("...")
      end

      test "a blank system prompt yields an empty role" do
        @agent.update!(system_prompt: nil)

        assert_equal "", AgentProfile.for(@agent).role_summary
      end

      test "capabilities group tools by category, most tools first, capped at eight" do
        insert_custom_tool("my_custom_tool")
        @agent.update!(tools: %w[
          creative_retrieval_service creative_update_service creative_create_service
          topic_list topic_create cron_list collavre_source_read preview_attach
          approval_request github_pr_diff keep my_custom_tool creative_update_service
        ] + [ "" ])

        capabilities = AgentProfile.for(@agent).capabilities

        assert_equal({ category: :creative, tools: 3 }, capabilities.first)
        assert_equal({ category: :topic, tools: 2 }, capabilities.second)
        assert_equal AgentProfile::MAX_CATEGORIES, capabilities.size
        # Ties break by key, so the last of the nine single-tool groups is cut.
        assert_equal %i[approval cron custom github other preview], capabilities.drop(2).map { |c| c[:category] }
      end

      test "categories list every tool category, including those cut from capabilities" do
        insert_custom_tool("my_custom_tool")
        @agent.update!(tools: %w[
          creative_retrieval_service creative_update_service creative_create_service
          topic_list topic_create cron_list collavre_source_read preview_attach
          approval_request github_pr_diff keep my_custom_tool
        ])

        profile = AgentProfile.for(@agent)
        shown = profile.capabilities.map { |c| c[:category].to_s }

        assert_operator profile.categories.size, :>, AgentProfile::MAX_CATEGORIES
        assert_equal profile.categories.sort, profile.categories
        assert_empty shown - profile.categories
        assert_not_empty profile.categories - shown
      end

      test "an agent without tools has no capabilities" do
        @agent.update!(tools: [])

        assert_empty AgentProfile.for(@agent).capabilities
      end

      test "tool stats aggregate the last 30 days of usage per category" do
        insert_custom_tool("my_custom_tool")
        record_tool_usage("creative_retrieval_service", succeeded: true)
        record_tool_usage("creative_update_service", succeeded: false)
        record_tool_usage("creative_update_service", succeeded: true)
        record_tool_usage("my_custom_tool", succeeded: true)
        record_tool_usage("Bash", succeeded: true)
        record_tool_usage("topic_list", succeeded: true, occurred_at: 31.days.ago)
        record_tool_usage("topic_list", succeeded: true, agent: users(:channel_bot))

        stats = AgentProfile.for(@agent).tool_stats

        assert_equal [
          { category: :creative, count: 3, success_rate: 0.67 },
          { category: :custom, count: 1, success_rate: 1.0 },
          { category: :other, count: 1, success_rate: 1.0 }
        ], stats
      end

      test "recent tasks list the newest finished turns with a plain-text creative path" do
        parent = Creative.create!(user: @owner, description: "<p>Billing &amp; <b>Payments</b></p>")
        child = Creative.create!(user: @owner, parent: parent, description: "Refund flow")
        Task.create!(agent: @agent, creative: child, name: "Still running", status: "running")
        Task.create!(agent: @agent, creative: nil, name: "Orphan  task", status: "done")
        Task.create!(agent: @agent, creative: child, name: "Fix #{'y' * 100}", status: "done")

        tasks = AgentProfile.for(@agent).recent_tasks

        assert_equal 2, tasks.size
        assert_equal "Billing & Payments > Refund flow", tasks.first[:path]
        assert_equal AgentProfile::TASK_NAME_LIMIT, tasks.first[:name].length
        assert_equal({ path: "", name: "Orphan task" }, tasks.second)
      end

      test "recent task paths keep only the nearest levels" do
        node = nil
        6.times { |i| node = Creative.create!(user: @owner, parent: node, description: "Level #{i}") }
        Task.create!(agent: @agent, creative: node, name: "Deep", status: "done")

        path = AgentProfile.for(@agent).recent_tasks.first[:path]

        assert_equal "Level 2 > Level 3 > Level 4 > Level 5", path
      end

      test "tier comes from the model name" do
        assert_equal :light, AgentProfile.for(@agent).tier
      end

      test "snapshots are frozen" do
        @agent.update!(tools: %w[creative_retrieval_service])
        profile = AgentProfile.for(@agent)

        assert_predicate profile, :frozen?
        assert_predicate profile.capabilities, :frozen?
        assert_predicate profile.capabilities.first, :frozen?
        assert_predicate profile.role_summary, :frozen?
      end

      test "judge option is a compact string-keyed hash" do
        @agent.update!(name: "Review   Bot", tools: %w[creative_retrieval_service])
        record_tool_usage("creative_retrieval_service", succeeded: true)
        Task.create!(agent: @agent, creative: creatives(:tshirt), name: "Answer", status: "done")

        option = AgentProfile.for(@agent).as_judge_option

        assert_equal({
          "id" => @agent.id,
          "name" => "Review Bot",
          "role" => "You are a bot.",
          "tier" => "light",
          "capabilities" => [ "creative(1)" ],
          "tool_stats" => { "creative" => { "calls" => 1, "success_rate" => 1.0 } },
          "recent_tasks" => [ { "path" => "T-Shirt", "task" => "Answer" } ]
        }, option)
        assert_equal option, AgentProfile.for(@agent).to_prompt_hash
      end

      test "a cached snapshot is reused until the agent changes" do
        first = AgentProfile.for(@agent)
        @agent.update_columns(system_prompt: "Changed without touching updated_at")

        assert_equal first.role_summary, AgentProfile.for(@agent).role_summary

        @agent.update!(system_prompt: "Changed")

        assert_equal "Changed", AgentProfile.for(@agent).role_summary
      end

      test "finishing a task refreshes the agent's recent tasks" do
        task = Task.create!(agent: @agent, creative: creatives(:tshirt), name: "Answer", status: "running")
        assert_empty AgentProfile.for(@agent).recent_tasks

        task.update!(status: "done")

        assert_equal [ "Answer" ], AgentProfile.for(@agent).recent_tasks.map { |t| t[:name] }
      end

      test "an externally claimed completion refreshes the agent's recent tasks" do
        task = Task.create!(agent: @agent, creative: creatives(:tshirt), name: "Claimed", status: "delegated")
        assert_empty AgentProfile.for(@agent).recent_tasks

        Task.where(id: task.id).update_all(status: "done")
        task.reload.fire_completion_callbacks_after_external_claim

        assert_equal [ "Claimed" ], AgentProfile.for(@agent).recent_tasks.map { |t| t[:name] }
      end

      test "a non-terminal external claim leaves the cache alone" do
        task = Task.create!(agent: @agent, creative: creatives(:tshirt), name: "Claimed", status: "delegated")
        AgentProfile.for(@agent)

        assert_no_changes -> { Rails.cache.read("collavre/agent_profile/generation/#{@agent.id}") } do
          task.fire_completion_callbacks_after_external_claim
        end
      end

      test "an agent without a reporting gateway has no machine environment" do
        profile = AgentProfile.for(@agent)

        assert_equal({}, profile.runtime)
        assert_empty profile.runtime_features
        assert_not profile.as_judge_option.key?("machine")
      end

      test "a gateway that never reported gives its agent no machine environment" do
        connect_gateway

        assert_equal({}, AgentProfile.for(@agent).runtime)
      end

      test "a gateway agent's profile carries its machine environment" do
        connect_gateway(MANIFEST)

        profile = AgentProfile.for(@agent)

        assert_equal({ os: "macos 15 arm64", tools: { "xcode" => "16.2", "git" => "2.47.1" },
                       labels: %w[ios-build none], gpus: [ "Apple M1 Max", "RTX 4090 (24564 MiB VRAM)" ] }, profile.runtime)
        assert_equal %w[git ios-build xcode], profile.runtime_features
        assert_equal({ "os" => "macos 15 arm64", "tools" => [ "xcode 16.2", "git 2.47.1" ],
                       "labels" => %w[ios-build none], "gpus" => [ "Apple M1 Max", "RTX 4090 (24564 MiB VRAM)" ] },
                     profile.as_judge_option["machine"])
        assert_predicate profile.runtime, :frozen?
      end

      test "the machine environment leaves out what the gateway did not report" do
        connect_gateway("tools" => { "docker" => "27.4.0" })

        profile = AgentProfile.for(@agent)

        assert_equal({ tools: { "docker" => "27.4.0" } }, profile.runtime)
        assert_equal({ "tools" => [ "docker 27.4.0" ] }, profile.as_judge_option["machine"])
      end

      test "the gateway name and host never reach the profile" do
        connect_gateway(MANIFEST)

        assert_no_match(/secret-host|proxy\.example/, AgentProfile.for(@agent).as_judge_option.to_json)
      end

      test "a changed gateway report refreshes the cached snapshot" do
        gateway = connect_gateway(MANIFEST)
        assert_includes AgentProfile.for(@agent).runtime_features, "xcode"

        gateway.update_columns(runtime_manifest: { "tools" => { "docker" => "27.4.0" } })

        assert_equal %w[docker], AgentProfile.for(@agent.reload).runtime_features
      end

      test "a gateway that stops reporting clears the machine environment" do
        gateway = connect_gateway(MANIFEST)
        assert_not_empty AgentProfile.for(@agent).runtime

        gateway.update_columns(runtime_manifest: {}, runtime_reported_at: nil)

        assert_equal({}, AgentProfile.for(@agent.reload).runtime)
      end

      test "slot and timestamp churn does not rebuild the snapshot" do
        gateway = connect_gateway(MANIFEST)
        AgentProfile.for(@agent)
        @agent.update_columns(system_prompt: "Changed without touching updated_at")

        gateway.update_columns(runtime_manifest: MANIFEST.merge("slots" => { "active" => 3, "max" => 4 },
                                                                "collectedAt" => "2026-12-10T01:02:03Z"))

        assert_equal "You are a bot.", AgentProfile.for(@agent.reload).role_summary
      end

      test "an agent that left the CLI proxy vendor has no machine environment" do
        connect_gateway(MANIFEST)
        @agent.update_columns(llm_vendor: "google")

        assert_equal({}, AgentProfile.for(@agent.reload).runtime)
      end

      private

      MANIFEST = {
        "os" => { "family" => "macos", "version" => "15", "arch" => "arm64" },
        "tools" => { "xcode" => "16.2", "git" => "2.47.1" }, "labels" => %w[ios-build none],
        "gpus" => [ { "model" => "Apple M1 Max" }, { "model" => "RTX 4090", "vramMiB" => 24_564 } ],
        "engines" => { "claude" => "2.1.3" }, "slots" => { "active" => 1, "max" => 4 }
      }.freeze

      def connect_gateway(manifest = nil)
        gateway = AgentGateway.create!(owner: @owner, name: "secret-host #{SecureRandom.hex(3)}",
                                       base_url: "https://proxy.example.com", admin_key: "admin", completion_key: "completion")
        gateway.update_columns(runtime_manifest: manifest, runtime_reported_at: Time.current) if manifest
        @agent.update_columns(llm_vendor: "cli_proxy", agent_gateway_id: gateway.id)
        @agent.reload
        gateway
      end

      def insert_custom_tool(name)
        McpTool.insert!({ creative_id: creatives(:tshirt).id, name: name, source_code: "class Foo; end" })
      end

      def record_tool_usage(tool_name, succeeded:, occurred_at: 1.day.ago, agent: @agent)
        ToolUsage.create!(event_key: SecureRandom.uuid, execution_id: "exec", source: "internal",
                          requester_kind: "unknown", tool_name: tool_name, agent_id: agent.id,
                          succeeded: succeeded, occurred_at: occurred_at)
      end
    end
  end
end
