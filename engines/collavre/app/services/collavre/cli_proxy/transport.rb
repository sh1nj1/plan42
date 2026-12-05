# frozen_string_literal: true

module Collavre
  module CliProxy
    # How Collavre reaches a gateway: by dialing its URL (direct) or through
    # the job queue the proxy polls (reverse). Completions, the admin client and
    # the health probe all ask this, so neither side's wiring leaks into them.
    module Transport
      def self.for(gateway)
        gateway.reverse? ? Tunnel.new(gateway) : Http.new(gateway)
      end

      class Http
        def initialize(gateway)
          @gateway = gateway
        end

        def http_client(open_timeout:, read_timeout:, max_response_bytes:, request_timeout:)
          Collavre::HttpClient.new(
            open_timeout: open_timeout,
            read_timeout: read_timeout,
            endpoint_policy: (EndpointPolicy.new if pinned?),
            max_response_bytes: max_response_bytes,
            request_timeout: request_timeout
          )
        end

        # nil keeps RubyLLM's default adapter.
        def faraday_adapter
          SafeNetHttpAdapter if pinned?
        end

        # Reachability is only known by asking.
        def unreachable_reason
          nil
        end

        private

        # System administrators may target private networks, and the desktop
        # proxy is loopback by construction; everyone else is pinned to public
        # addresses.
        def pinned?
          !@gateway.owner.system_admin? && !@gateway.desktop_loopback?
        end
      end

      class Tunnel
        def initialize(gateway)
          @gateway = gateway
        end

        def http_client(open_timeout:, read_timeout:, max_response_bytes:, request_timeout:)
          GatewayTunnel::HttpClient.new(
            gateway: @gateway,
            timeout: request_timeout || (open_timeout + read_timeout),
            max_response_bytes: max_response_bytes
          )
        end

        def faraday_adapter
          GatewayTunnel::FaradayAdapter
        end

        # The proxy's polls are its heartbeat: without a recent one, relaying a
        # probe would only wait out the pickup timeout.
        def unreachable_reason
          return "Reverse tunnel gateway is not registered" unless @gateway.tunnel_registered?

          "Reverse tunnel gateway is not connected" unless @gateway.tunnel_connected?
        end
      end
    end
  end
end
