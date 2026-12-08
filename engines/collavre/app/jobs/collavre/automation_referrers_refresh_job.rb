# frozen_string_literal: true

module Collavre
  # Re-broadcasts creatives whose own chat contexts link one of +ids+, so their
  # automation badge reflects a changed rule tree (see Creative::AutomationReferrers).
  class AutomationReferrersRefreshJob < ApplicationJob
    queue_as :default

    def perform(ids, within: nil)
      targets = Set.new(Array(ids).map(&:to_i))
      return if targets.empty?

      candidates(within).find_each do |creative|
        creative.broadcast_creative_updated if creative.linked_context_ids.any? { |id| targets.include?(id) }
      end
    end

    private

    def candidates(within)
      scope = Creative.where("CAST(data AS TEXT) LIKE ?", "%context_ids%")
      return scope if within.nil?

      scope.joins("INNER JOIN creative_hierarchies h ON h.descendant_id = creatives.id")
           .where("h.ancestor_id = ? AND h.generations > 0", within)
    end
  end
end
