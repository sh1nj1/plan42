# frozen_string_literal: true

module Collavre
  module CliProxy
    # Records one gateway's readiness verdict on its own row, so every reader —
    # agent presence, the settings screen — answers from the database instead of
    # reaching out to the proxy on a request path.
    class HealthProbe
      # Short on purpose. `/health/ready` never blocks on a probe (the proxy
      # serves a cached snapshot and refreshes behind the response), so anything
      # slow here is the network, and a sweep must not spend the whole interval
      # waiting on one unreachable host.
      OPEN_TIMEOUT = 3
      READ_TIMEOUT = 8
      REQUEST_TIMEOUT = OPEN_TIMEOUT + READ_TIMEOUT
      MAX_RESPONSE_BYTES = 64 * 1024

      ROLLUP_STATUSES = %w[ok degraded down].freeze
      ENGINE_MODES = %w[host per-user].freeze
      ENGINE_STATES = %w[authenticated unauthenticated unknown].freeze
      ENGINE_LIMIT = 32
      ENGINE_NAME = /\A[A-Za-z0-9][A-Za-z0-9._-]{0,127}\z/
      ERROR_LIMIT = 255

      def initialize(gateway:, client: nil)
        @gateway = gateway
        @configuration_updated_at = gateway.updated_at
        @client = client || Client.new(
          gateway: gateway,
          open_timeout: OPEN_TIMEOUT,
          read_timeout: READ_TIMEOUT,
          request_timeout: REQUEST_TIMEOUT,
          max_response_bytes: MAX_RESPONSE_BYTES
        )
      end

      def call
        unreachable = Transport.for(@gateway).unreachable_reason
        return record(:unreachable, engines: {}, error: unreachable) if unreachable

        body = @client.health_ready
        raise Client::Error, "Invalid readiness response from CLI proxy" unless valid_readiness?(body)

        record(rollup(body), engines: engines_of(body), error: nil, runtime: RuntimeManifest.normalize(body["runtime"]))
      rescue Client::Error => e
        # A proxy older than the readiness split has no such route. Falling
        # straight to unreachable would report every agent on an entirely
        # healthy older gateway as offline, so ask the liveness endpoint that
        # has always existed and record what it can actually prove.
        return record_liveness_only if e.status == 404

        # A connected tunnel is itself proof of life (its polls are the
        # heartbeat); only the relayed readiness detail is missing.
        return record(:degraded, engines: {}, error: e.message) if @gateway.reverse?

        # Otherwise no verdict was obtained, whatever the cause — DNS, a refused
        # connection, a reverse proxy's error page, a body that is not JSON.
        record(:unreachable, engines: {}, error: e.message)
      end

      private

      def rollup(body)
        status = body.is_a?(Hash) ? body["status"].to_s : ""
        # An answer this Collavre has no name for is still an answer, but it is
        # not evidence the gateway can serve, so it must not read as ok.
        ROLLUP_STATUSES.include?(status) ? status.to_sym : :unknown
      end

      def valid_readiness?(body)
        return false unless body.is_a?(Hash) && body["engines"].is_a?(Hash)

        engines = body["engines"]
        valid_engine_summary?(engines) || valid_engine_detail?(engines)
      end

      def valid_engine_summary?(engines)
        ready = engines["ready"]
        total = engines["total"]
        ready.is_a?(Integer) && total.is_a?(Integer) && ready >= 0 && ready <= total
      end

      def valid_engine_detail?(engines)
        engines["mode"] == "per-user" || (engines["mode"] == "host" && engines["items"].is_a?(Hash))
      end

      def engines_of(body)
        engines = body.is_a?(Hash) ? body["engines"] : nil
        return {} unless engines.is_a?(Hash)

        normalized_engines(engines)
      end

      def record_liveness_only
        body = @client.health_live
        raise Client::Error, "Invalid liveness response from CLI proxy" unless valid_liveness?(body)

        record(
          :degraded,
          engines: {},
          error: "readiness endpoint unavailable; liveness only (proxy predates /health/ready)",
          # A proxy this old has no runtime report; the previous one, if any,
          # described something that is no longer answering.
          runtime: {}
        )
      rescue Client::Error => e
        record(:unreachable, engines: {}, error: e.message)
      end

      def valid_liveness?(body)
        return false unless body.is_a?(Hash) && body["status"] == "ok"

        body["provider"] == "claude-code-cli" || %w[gateway worker].include?(body["role"])
      end

      def normalized_engines(engines)
        result = {}
        result["mode"] = engines["mode"] if ENGINE_MODES.include?(engines["mode"])
        %w[ready total].each { |key| result[key] = engines[key] if engines[key].is_a?(Integer) && engines[key] >= 0 }
        result["items"] = normalized_items(engines["items"]) if engines["items"].is_a?(Hash)
        result
      end

      def normalized_items(items)
        items.first(ENGINE_LIMIT).each_with_object({}) do |(name, detail), result|
          state = detail["state"] if detail.is_a?(Hash)
          valid_name = name.is_a?(String) && name.match?(ENGINE_NAME)
          result[name] = { "state" => state } if valid_name && ENGINE_STATES.include?(state)
        end
      end

      # update_all, not update!: a health verdict is a denormalized cache of
      # something that lives on the proxy. Saving it normally would run the
      # gateway's workspace-reconciliation callbacks and bump updated_at on a
      # row nobody edited, once a minute, forever.
      #
      # runtime is the normalized manifest of an answer that was obtained; nil
      # means no answer was, and the last report stays as the best knowledge.
      def record(status, engines:, error:, runtime: nil)
        now = Time.current
        attributes = {
          health_status: AgentGateway.health_statuses.fetch(status.to_s),
          health_engines: engines,
          health_error: error&.to_s&.truncate(ERROR_LIMIT),
          health_checked_at: now
        }
        attributes.merge!(runtime_manifest: runtime, runtime_reported_at: (now if runtime.present?)) if runtime
        AgentGateway.where(id: @gateway.id, updated_at: @configuration_updated_at).update_all(attributes)
        status
      end
    end
  end
end
