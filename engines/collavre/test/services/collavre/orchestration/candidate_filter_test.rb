# frozen_string_literal: true

require "test_helper"

module Collavre
  module Orchestration
    class CandidateFilterTest < ActiveSupport::TestCase
      setup do
        @owner = users(:one)
        @online = users(:ai_bot)
        @online.update_columns(endpoint_health_status: User.endpoint_health_statuses[:online],
                               endpoint_health_checked_at: Time.current)
      end

      test "keeps online agents and reports why the others were dropped" do
        offline = create_agent(llm_vendor: "google", llm_model: "gemini-2.5-flash")
        exhausted = create_agent(llm_vendor: "google", llm_model: "gemini-2.5-flash", quota_retry_exhausted: true)
        blocked = create_agent(llm_vendor: "google", llm_model: "gemini-2.5-flash", quota_blocked_until: 1.hour.from_now)

        result = CandidateFilter.new.call([ @online, offline, exhausted, blocked, @owner ])

        assert_equal [ @online ], result.kept
        assert_equal({ offline.id => :offline, exhausted.id => :quota_exhausted, blocked.id => :quota_blocked,
                       @owner.id => :not_agent }, result.rejections)
        assert_predicate result.kept, :frozen?
        assert_predicate result.rejections, :frozen?
      end

      test "an agent whose quota probe is still in flight is dropped" do
        probe = Task.create!(name: "Quota probe", agent: @online, status: "running")
        @online.update_columns(quota_retry_count: 1, quota_probe_task_id: probe.id)

        assert_equal :quota_blocked, CandidateFilter.new.rejection_reason(@online)
      end

      test "a lapsed quota window no longer blocks" do
        @online.update_columns(quota_blocked_until: 1.minute.ago)

        assert_nil CandidateFilter.new.rejection_reason(@online)
      end

      test "keeps logged-out engines eligible on a reachable gateway" do
        gateway = AgentGateway.create!(owner: @owner, name: "Filter proxy", base_url: "https://proxy.example.com",
                                       admin_key: "admin", completion_key: "completion", identity_secret: "i" * 32)
        claude = create_agent(llm_vendor: "cli_proxy", llm_model: "paperclip/claude_local", agent_gateway: gateway)
        codex = create_agent(llm_vendor: "cli_proxy", llm_model: "paperclip/codex_local", agent_gateway: gateway)
        filter = CandidateFilter.new

        assert_equal :gateway_unreachable, filter.rejection_reason(claude)

        gateway.update_columns(health_status: AgentGateway.health_statuses[:degraded], health_checked_at: Time.current,
                               health_engines: { "mode" => "host", "items" => {
                                 "claude" => { "state" => "unauthenticated" },
                                 "codex" => { "state" => "unauthenticated" }
                               } })

        assert_nil filter.rejection_reason(claude.reload)
        assert_nil filter.rejection_reason(codex.reload)
      end

      test "a Claude Channel agent is kept only while its session is live" do
        channel = create_agent(llm_vendor: "claude", llm_model: "claude-code")

        assert_equal :offline, CandidateFilter.new.rejection_reason(channel)
        assert_nil CandidateFilter.new(live_claude_agent_ids: [ channel.id ]).rejection_reason(channel)

        AgentSubscription.create!(agent: channel, token: "filter-live")

        assert_nil CandidateFilter.new.rejection_reason(channel)
      end

      private

      def create_agent(**attributes)
        User.create!(name: "Agent #{SecureRandom.hex(3)}", email: "agent-#{SecureRandom.hex(4)}@ai.local",
                     password: SecureRandom.hex(24), system_prompt: "Help", created_by_id: @owner.id, **attributes)
      end
    end
  end
end
