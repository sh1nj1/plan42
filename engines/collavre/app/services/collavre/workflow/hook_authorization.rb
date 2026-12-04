# frozen_string_literal: true

module Collavre
  module Workflow
    # Who vouches for a rule's hook, and whether that still holds.
    #
    # A hook acts as the replying agent, so a rule in a shared context must not
    # let whoever edits that context drive another creative's agents. Saving a
    # rule through RuleSettings stamps the saver and a digest of the exact
    # payload saved. A hook runs only while the stamp matches the payload (any
    # later edit, by any path, voids it until an admin saves it again) and the
    # stamped user currently has admin on both the rule and the creative the
    # agent replied in.
    class HookAuthorization
      KEY = "workflow_rule_authorization"

      def self.stamp(data, user)
        data.merge(KEY => { "user_id" => user&.id, "digest" => digest(data["workflow_rule"]) })
      end

      def self.digest(payload)
        Digest::SHA256.hexdigest(canonical(payload.as_json).to_json)
      end

      def self.canonical(value)
        case value
        when Hash then value.sort.to_h { |key, item| [ key, canonical(item) ] }
        when Array then value.map { |item| canonical(item) }
        else value
        end
      end
      private_class_method :canonical

      def initialize(rule_creative)
        @rule_creative = rule_creative
      end

      # The user who vouches for the rule's current payload, or nil.
      def author
        data = @rule_creative&.data
        stamp = data[KEY] if data.is_a?(Hash)
        return unless stamp.is_a?(Hash) && stamp["digest"] == self.class.digest(data["workflow_rule"])

        User.find_by(id: stamp["user_id"])
      end

      def permits?(target_creative)
        user = author
        return false unless user && target_creative

        # Judged from current shares, so a revoked admin stops vouching at once.
        [ @rule_creative.id, target_creative.id ].uniq.all? do |id|
          Creatives::PermissionChecker.current_tree_allowed?(id, user, :admin)
        end
      end
    end
  end
end
