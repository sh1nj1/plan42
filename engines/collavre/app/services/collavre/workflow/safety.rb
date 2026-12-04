# frozen_string_literal: true

module Collavre
  module Workflow
    # Re-read authoritative rows at every effect boundary; never re-anchor.
    class Safety
      # routing_disabled is no longer produced; it stays recognized for rows
      # persisted while workflow routing modes still existed.
      STOP_REASONS = %w[scope_changed permission_revoked routing_disabled].freeze

      def initialize(execution)
        @execution = execution
        @chain = execution.chain
        @context = execution.context
      end

      def reason
        scope_reason || invocation_reason || rule_reason
      end

      def scope_reason
        creative = Creative.active.find_by(id: @chain.creative_id)
        topic_id = @context.dig("topic", "id").to_i
        topic = Topic.find_by(id: topic_id) unless topic_id.zero?
        return "scope_changed" unless creative && (topic_id.zero? || (topic && !topic.archived? && topic.creative_id == creative.id))
        comment_reason(Comment.find_by(id: @context.dig("comment", "id"))) if comment_event?
      end

      def comment_reason(comment, topic_id: @context.dig("topic", "id").to_i)
        return "scope_changed" unless comment && comment.creative_id == @chain.creative_id && comment.topic_id.to_i == topic_id
        "permission_revoked" if comment.private? || comment.approval_action? || comment.waiting_notice?
      end

      def invocation_reason
        invocation = @context["invocation"]
        return unless invocation
        topic = Topic.find_by(id: invocation.dig("topic", "id"))
        return "scope_changed" unless Invocation.usable_topic?(topic, @chain.creative_id)
        comment_reason(Comment.find_by(id: invocation.dig("comment", "id")), topic_id: topic.id)
      end

      def owner
        source = comment_event? ? Comment.find_by(id: @context.dig("comment", "id"))&.creative : Creative.find_by(id: @chain.creative_id)
        owner = source&.user
        owner if owner && !owner.ai_user? && permitted?(owner)
      end

      def permitted?(user)
        Creatives::PermissionChecker.current_allowed?(@chain.creative_id, user, :feedback)
      end

      private

      # Events without a source comment (child_added) are anchored to their
      # creative alone. Unknown events keep requiring one.
      def comment_event?
        name = @context["event_name"]
        !SystemEvents::Vocabulary.known?(name) || SystemEvents::Vocabulary.fetch(name).required_keys.include?("comment")
      end

      def rule_reason
        "permission_revoked" unless Resolver.new(@context).reachable_rule?(@execution.rule_id)
      end
    end
  end
end
