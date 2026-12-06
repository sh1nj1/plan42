# frozen_string_literal: true

module Collavre
  module Comments
    class Participants
      def initialize(creative, view_context)
        @creative = creative
        @view_context = view_context
      end

      def as_json
        users = ([ @creative.user ].compact + @creative.all_shared_users(:feedback).map(&:user)).uniq
        # Agent liveness reads gateway health, so load it once for the whole strip.
        ActiveRecord::Associations::Preloader.new(records: users, associations: :agent_gateway).call
        live_claude_agent_ids = live_claude_agent_ids_for(users)
        users.map { |user| participant_json(user, live_claude_agent_ids) }
      end

      private

      def participant_json(user, live_claude_agent_ids)
        quota = participant_quota(user)
        liveness = quota ? :offline : participant_liveness(user, live_claude_agent_ids)
        @view_context.user_json(user, email: true, ai_user: true).merge(
          profile_url: @view_context.user_path(user),
          agent_online: liveness == :online,
          agent_health_status: user.ai_user? ? liveness : nil,
          agent_quota: quota
        )
      end

      def participant_liveness(user, live_claude_agent_ids)
        # A reachable gateway can prompt the participant to sign in from chat.
        return :online if user.cli_proxy_agent? && user.agent_gateway.health_reachable?

        user.agent_liveness_status(live_claude_agent_ids:)
      end

      def participant_quota(user)
        return unless user.ai_user? && Quota::Recovery.blocked?(user)

        { retry_at: user.quota_blocked_until, exhausted: user.quota_retry_exhausted? }
      end

      def live_claude_agent_ids_for(users)
        agent_ids = users.filter_map { |user| user.id if user.claude_channel_agent? }
        AgentSubscription.live.where(agent_id: agent_ids).distinct.pluck(:agent_id)
      end
    end
  end
end
