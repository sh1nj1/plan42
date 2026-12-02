# frozen_string_literal: true

module Collavre
  # Re-broadcasts creatives whose own chat contexts link one of +ids+, so their
  # automation badge reflects a changed rule tree (see Creative::AutomationReferrers).
  class AutomationReferrersRefreshJob < ApplicationJob
    queue_as :default

    def perform(ids)
      targets = Set.new(Array(ids).map(&:to_i))
      return if targets.empty?

      Creative.where("CAST(data AS TEXT) LIKE ?", "%context_ids%").find_each do |creative|
        creative.broadcast_creative_updated if creative.context_ids.any? { |id| targets.include?(id) }
      end
    end
  end
end
