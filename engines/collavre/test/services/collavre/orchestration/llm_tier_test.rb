# frozen_string_literal: true

require "test_helper"

module Collavre
  module Orchestration
    class LlmTierTest < ActiveSupport::TestCase
      test "maps model families onto tiers" do
        {
          "claude-haiku-4-5" => :light,
          "gpt-4o-mini" => :light,
          "gemini-2.5-flash-lite" => :light,
          "gpt-4.1-nano" => :light,
          "claude-opus-4" => :deep,
          "o3" => :deep,
          "gemini-2.5-pro" => :deep,
          "o3-deep-research" => :deep,
          "claude-sonnet-4-5" => :standard,
          "paperclip/claude_local" => :standard,
          "deepseek-chat" => :standard
        }.each { |model, tier| assert_equal tier, LlmTier.for(model), model }
      end

      test "a light marker wins over a deep one" do
        assert_equal :light, LlmTier.for("o3-mini")
      end

      test "a missing model is standard" do
        assert_equal :standard, LlmTier.for(nil)
      end
    end
  end
end
