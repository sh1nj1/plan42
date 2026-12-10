# frozen_string_literal: true

module Collavre
  module CliProxy
    # Validates the `runtime` object a trusted `/health/ready` answer carries.
    #
    # The proxy is a separate deployment whose answers land in the database and
    # later in agent system prompts, so nothing is taken on trust: every field is
    # checked against the contract's allowlist and format, and anything outside
    # it is dropped. Never raises — a malformed report simply yields less.
    class RuntimeManifest
      OS_FAMILIES = %w[macos linux windows other].freeze
      OS_ARCHES = %w[arm64 x64 other].freeze
      OS_VERSION = /\A[0-9]{1,4}\z/
      MEMORY_BUCKETS = %w[<8 8-16 16-32 32-64 64-128 128+].freeze
      ENGINE_NAME = /\A[a-z0-9][a-z0-9._-]{0,31}\z/
      VERSION = /\A[0-9A-Za-z][0-9A-Za-z.+_-]{0,31}\z/
      TOOLS = %w[xcode git node python ruby docker swift java go rust].freeze
      LABEL = /\A[a-z0-9-]{1,32}\z/
      MAX_ENTRIES = 16
      GPU_MODEL = /\A[A-Za-z0-9][A-Za-z0-9 .()+_-]{0,79}\z/
      GPU_VRAM_RANGE = (1..1_048_576)
      CPU_RANGE = (1..1024)
      SLOT_LIMIT = 100_000

      def self.normalize(raw)
        new(raw).to_h
      end

      def self.engine_name?(value)
        value.is_a?(String) && value.match?(ENGINE_NAME)
      end

      def self.version?(value)
        value.is_a?(String) && value.match?(VERSION)
      end

      def initialize(raw)
        @raw = raw.is_a?(Hash) ? raw : {}
      end

      # Only reports that carried at least one usable fact are kept; a bare
      # schema number says nothing about the machine.
      def to_h
        facts = {
          "os" => os, "cpuCount" => cpu_count, "memoryGb" => memory, "engines" => engines,
          "gpus" => gpus, "tools" => tools, "labels" => labels, "slots" => slots
        }.compact_blank
        return {} if facts.empty?

        { "schema" => schema, "collectedAt" => collected_at }.compact.merge(facts)
      end

      private

      def schema
        value = @raw["schema"]
        value if value.is_a?(Integer) && value.positive?
      end

      def collected_at
        value = @raw["collectedAt"]
        Time.iso8601(value).utc.iso8601(3) if value.is_a?(String)
      rescue ArgumentError
        nil
      end

      def os
        value = @raw["os"]
        return unless value.is_a?(Hash)

        {
          "family" => (value["family"] if OS_FAMILIES.include?(value["family"])),
          "version" => (value["version"] if value["version"].is_a?(String) && value["version"].match?(OS_VERSION)),
          "arch" => (value["arch"] if OS_ARCHES.include?(value["arch"]))
        }.compact
      end

      def cpu_count
        value = @raw["cpuCount"]
        value if value.is_a?(Integer) && CPU_RANGE.cover?(value)
      end

      def memory
        value = @raw["memoryGb"]
        value if MEMORY_BUCKETS.include?(value)
      end

      def gpus
        value = @raw["gpus"]
        return [] unless value.is_a?(Array)

        value.first(MAX_ENTRIES).filter_map do |gpu|
          next unless gpu.is_a?(Hash)

          model = gpu["model"]
          next unless model.is_a?(String) && model.match?(GPU_MODEL)

          vram = gpu["vramMiB"]
          { "model" => model, "vramMiB" => (vram if vram.is_a?(Integer) && GPU_VRAM_RANGE.cover?(vram)) }.compact
        end
      end

      # A null version is a fact too: the engine is registered but not usable.
      def engines
        versions(@raw["engines"]) { |name, version| self.class.engine_name?(name) && (version.nil? || self.class.version?(version)) }
      end

      def tools
        versions(@raw["tools"]) { |name, version| TOOLS.include?(name) && self.class.version?(version) }
      end

      def versions(value, &valid)
        return {} unless value.is_a?(Hash)

        value.select(&valid).first(MAX_ENTRIES).to_h
      end

      def labels
        value = @raw["labels"]
        return [] unless value.is_a?(Array)

        value.grep(String).map { |label| label.strip.downcase }.grep(LABEL).uniq.first(MAX_ENTRIES)
      end

      def slots
        value = @raw["slots"]
        return {} unless value.is_a?(Hash)

        active = value["active"]
        max = value["max"]
        {
          "active" => (active if active.is_a?(Integer) && active.between?(0, SLOT_LIMIT)),
          "max" => (max if max.is_a?(Integer) && max.between?(1, SLOT_LIMIT))
        }.compact
      end
    end
  end
end
