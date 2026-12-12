# frozen_string_literal: true

module Collavre
  module CliProxy
    # One system-prompt line telling a CLI Proxy agent what machine it runs on.
    #
    # Built only from validated manifest values; the gateway name is the one
    # free-text field, so it is reduced to a short single-line token that cannot
    # close its quotes, forge another field or start a new prompt line.
    class RuntimePrompt
      NAME_LIMIT = 64
      # Control and format characters, line breaks, quotes, backslashes and the
      # line's own field separators.
      NAME_UNSAFE = /[\p{Cc}\p{Cf}\p{Zl}\p{Zp}"'`\\;=]/

      def self.line(agent)
        new(agent.agent_gateway).line if agent&.cli_proxy_agent?
      end

      def self.sanitize_name(name)
        name.to_s.gsub(NAME_UNSAFE, " ").squish.truncate(NAME_LIMIT, omission: "")
      end

      def initialize(gateway)
        @gateway = gateway
        @runtime = gateway.runtime
      end

      def line
        reported_fields = fields
        "Execution environment: #{reported_fields.join('; ')}" if reported_fields.any?
      end

      private

      def fields
        [
          gateway_field,
          field("os", os), field("cpus", @runtime["cpuCount"]), field("memory_gb", @runtime["memoryGb"]),
          field("gpus", gpus),
          field("engines", pairs(@runtime.fetch("engines", {}).compact)),
          field("tools", pairs(@runtime.fetch("tools", {}))),
          field("labels", @runtime.fetch("labels", []).join(","))
        ].compact
      end

      def gateway_field
        name = self.class.sanitize_name(@gateway.name)
        %(gateway="#{name}") if name.present?
      end

      def field(key, value)
        "#{key}=#{value}" if value.present?
      end

      def os
        @runtime.fetch("os", {}).values_at("family", "version", "arch").compact.join(" ")
      end

      def gpus
        @runtime.fetch("gpus", []).map do |gpu|
          vram = gpu["vramMiB"]
          [ gpu["model"], ("(#{vram} MiB VRAM)" if vram) ].compact.join(" ")
        end.join(",")
      end

      def pairs(versions)
        versions.map { |name, version| "#{name} #{version}" }.join(",")
      end
    end
  end
end
