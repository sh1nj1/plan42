module Collavre
  class UserTheme < ApplicationRecord
    self.table_name = "user_themes"

    SHARE_PURPOSE = :theme_share
    CSS_KEY_PATTERN = /\A--[a-zA-Z0-9_-]+\z/
    CSS_VALUE_PATTERN = /\A[^;{}<>"'\\@]+\z/
    CSS_FUNCTION_PATTERN = /([a-zA-Z-]+)\s*\(/
    ALLOWED_CSS_FUNCTIONS = %w[rgb rgba hsl hsla hwb lab lch oklab oklch color color-mix calc var].freeze

    belongs_to :user, class_name: Collavre.configuration.user_class_name

    validates :name, presence: true
    validates :variables, presence: true

    def share_token
      signed_id(purpose: SHARE_PURPOSE)
    end

    # Returns only declarations that are safe to interpolate into CSS:
    # custom-property keys and values without declaration breakers,
    # escapes, at-rules, or functions that can load resources (e.g. url()).
    def safe_variables
      variables.to_h.select { |key, value| self.class.safe_css_declaration?(key, value) }
    end

    def self.safe_css_declaration?(key, value)
      return false unless key.is_a?(String) && value.is_a?(String)
      return false unless key.match?(CSS_KEY_PATTERN) && value.match?(CSS_VALUE_PATTERN)

      value.scan(CSS_FUNCTION_PATTERN).flatten.all? { |fn| ALLOWED_CSS_FUNCTIONS.include?(fn.downcase) }
    end

    # Returns true if the theme has a dark background (lightness < 50%)
    def dark?
      bg = variables["--surface-bg"].to_s
      return false unless bg.match?(/\A#[0-9a-fA-F]{6}\z/)

      r, g, b = bg[1..2].to_i(16), bg[3..4].to_i(16), bg[5..6].to_i(16)
      luminance = (0.299 * r + 0.587 * g + 0.114 * b) / 255.0
      luminance < 0.5
    end
  end
end
