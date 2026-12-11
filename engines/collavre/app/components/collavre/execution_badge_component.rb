# frozen_string_literal: true

module Collavre
  # "Codex · Build Mac (macOS · arm64)": where an agent call ran.
  class ExecutionBadgeComponent < ViewComponent::Base
    def initialize(location:)
      @location = location
    end

    attr_reader :location

    def render?
      location.present?
    end

    def title
      t("collavre.execution_location.title", location: location.detail)
    end
  end
end
