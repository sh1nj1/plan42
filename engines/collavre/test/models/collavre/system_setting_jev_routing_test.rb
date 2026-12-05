# frozen_string_literal: true

require "test_helper"

module Collavre
  class SystemSettingJevRoutingTest < ActiveSupport::TestCase
    test "jev routing defaults" do
      assert_equal 0.9, SystemSetting.jev_routing_high_confidence
      assert_equal 0.5, SystemSetting.jev_routing_low_confidence
      assert_equal 500, SystemSetting.jev_routing_timeout_ms
    end

    test "configured values are read and invalid ones fall back" do
      SystemSetting.create!(key: "jev_routing_high_confidence", value: "0.8")
      SystemSetting.create!(key: "jev_routing_low_confidence", value: "0.4")
      timeout = SystemSetting.create!(key: "jev_routing_timeout_ms", value: "750")
      assert_equal 0.8, SystemSetting.jev_routing_high_confidence
      assert_equal 0.4, SystemSetting.jev_routing_low_confidence
      assert_equal 750, SystemSetting.jev_routing_timeout_ms

      { "0" => 500, "fast" => 500, "-5" => 500, "60000" => SystemSetting::MAX_JEV_ROUTING_TIMEOUT_MS }.each do |value, expected|
        timeout.update!(value: value)
        assert_equal expected, SystemSetting.jev_routing_timeout_ms
      end
    end

    test "the low threshold never exceeds the high one" do
      SystemSetting.create!(key: "jev_routing_high_confidence", value: "0.6")
      SystemSetting.create!(key: "jev_routing_low_confidence", value: "0.7")

      assert_equal 0.6, SystemSetting.jev_routing_low_confidence
    end

    test "clear_all_cache forgets the routing settings" do
      SystemSetting.jev_routing_timeout_ms
      SystemSetting.insert_all([ { key: "jev_routing_timeout_ms", value: "900" } ])
      assert_equal 500, SystemSetting.jev_routing_timeout_ms

      SystemSetting.clear_all_cache
      assert_equal 900, SystemSetting.jev_routing_timeout_ms
    end
  end
end
