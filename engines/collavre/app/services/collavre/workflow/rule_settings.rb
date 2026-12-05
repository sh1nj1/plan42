# frozen_string_literal: true

module Collavre
  module Workflow
    # Stores a workflow rule's settings (`data["workflow_rule"]`). The inline
    # rule editor and the creative tools share it so both accept the same
    # payload, enforce the same placement and permissions, and return the same
    # localized errors.
    class RuleSettings
      def initialize(rule, user)
        @rule = rule
        @user = user
      end

      # A rule is configured in place: it lives directly under an active
      # ordinary document, never under the root, an inbox or another rule.
      def editable?
        parent = @rule.parent
        @rule.workflow_rule? && @rule.archived_at.nil? &&
          parent.present? && parent.archived_at.nil? && !parent.inbox? && !parent.workflow_rule?
      end

      # A rule applies wherever its document is used as context, so saving
      # needs admin on the rule and on the document that holds it. A rule
      # created in the current transaction has no permission cache entry yet;
      # it inherits its grants from the parent, so only the parent is checked
      # (as Creatives::TypeTransition does for a new record). all_readable?
      # judges from current shares on approval replay, so a stale cached admin
      # grant cannot outlive its revocation.
      def manageable?(created: false)
        ids = created ? [ @rule.parent_id ] : [ @rule.id, @rule.parent_id ]
        return false if ids.any?(&:nil?)

        Creatives::PermissionFilter.new(user: @user).all_readable?(ids, min_permission: :admin)
      end

      # Assigns the payload and validates it. Returns the errors that block a
      # save (empty when the rule parses); nothing is persisted here.
      def assign(payload)
        payload = payload.deep_stringify_keys if payload.is_a?(Hash)
        # The saver vouches for this exact payload (HookAuthorization).
        @rule.data = HookAuthorization.stamp((@rule.data || {}).merge("workflow_rule" => payload), @user)
        parsed, errors = Rule.parse(@rule, validate_liquid: true)
        parsed ? [] : errors
      end
    end
  end
end
