# frozen_string_literal: true

module Collavre
  module Orchestration
    # Coarse capability tier (:light / :standard / :deep) of an agent's model,
    # read from config/llm_tiers.yml. A heuristic over model-family names for
    # AI routing, deliberately kept out of the database: see the config file.
    module LlmTier
      CONFIG_PATH = Collavre::Engine.root.join("config/llm_tiers.yml")
      TOKEN_SEPARATOR = /[^a-z0-9.]+/

      module_function

      def for(model)
        tokens = model.to_s.downcase.split(TOKEN_SEPARATOR)
        match = config[:tiers].find { |_tier, markers| markers.intersect?(tokens) }
        match ? match.first : config[:default]
      end

      def config
        @config ||= begin
          raw = YAML.safe_load_file(CONFIG_PATH)
          tiers = raw.fetch("tiers").to_h { |tier, markers| [ tier.to_sym, Array(markers).map { |m| m.to_s.downcase } ] }
          { default: raw.fetch("default").to_sym, tiers: tiers }.freeze
        end
      end
    end
  end
end
