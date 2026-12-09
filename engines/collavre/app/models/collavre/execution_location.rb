# frozen_string_literal: true

module Collavre
  # Where one CLI Proxy call ran, read from its own llm_usages row: the engine
  # the proxy reported in that response and the gateway the call went to.
  class ExecutionLocation
    # Product names, the same in every locale. Unknown engines show as reported.
    ENGINE_NAMES = { "claude" => "Claude", "codex" => "Codex", "codex_custom" => "Codex", "gemini" => "Gemini" }.freeze

    def self.engine_name(engine)
      ENGINE_NAMES.fetch(engine, engine)
    end

    # Where the agent call that wrote a reply comment ran: the latest call of
    # its own task, so a retry in another task shows its own location.
    def self.for_reply(comment)
      task = comment.task
      task.execution_location if task && task.agent_id == comment.user_id
    end

    # The latest call among usages, or nil when it says nothing displayable
    # (not a gateway call, or its gateway is gone and no engine was reported).
    def self.latest(usages)
      usage = usages.select(&:agent_gateway_id).max_by { |row| [ row.occurred_at, row.id ] }
      location = new(usage) if usage
      location if location&.label
    end

    attr_reader :engine_version, :gateway

    def initialize(usage)
      @engine = usage.runtime_engine
      @engine_version = usage.runtime_engine_version
      @gateway = usage.agent_gateway
    end

    def engine_name
      self.class.engine_name(@engine) if @engine
    end

    # e.g. "Codex · Build Mac (macOS · arm64)"
    def label
      [ engine_name, gateway_label(gateway&.runtime_platform) ].compact.join(" · ").presence
    end

    # The label with the engine version and the OS major version.
    def detail
      engine = [ engine_name, engine_version ].compact.join(" ").presence
      [ engine, gateway_label(gateway&.runtime_summary) ].compact.join(" · ")
    end

    private

    def gateway_label(platform)
      return unless gateway

      platform ? "#{gateway.name} (#{platform})" : gateway.name
    end
  end
end
