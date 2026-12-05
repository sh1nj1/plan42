# frozen_string_literal: true

module Collavre
  module GatewayTunnel
    # Lets RubyLLM talk to a reverse gateway as if it were an HTTP endpoint.
    # The gateway is named by the `.invalid` origin its completion base URL
    # carries; streaming requests get the proxy's chunks through `on_data` as
    # they are uploaded.
    class FaradayAdapter < Faraday::Adapter
      HOST = /\Aagent-gateway-(\d+)\.tunnel\.invalid\z/

      Received = Struct.new(:body, :bytes)

      def call(env)
        super
        received = Received.new(+"", 0)
        head = exchange(env).perform(
          on_head: ->(response_head) { stash_head(env, response_head) },
          on_chunk: ->(data) { receive_chunk(env, received, data) }
        )
        save_response(env, head.status, received.body, head.headers)
        @app.call(env)
      rescue Error => e
        raise Faraday::TimeoutError, e.message if e.code == "tunnel_timeout"
        raise Interrupted, e.message if e.code == "tunnel_gateway_interrupted"

        raise Faraday::ConnectionFailed, e.message
      end

      private

      def exchange(env)
        Exchange.new(
          gateway: gateway_for(env.url),
          method: env.method,
          path: env.url.request_uri,
          headers: env.request_headers,
          body: env.body,
          # Faraday's timeout is a socket read timeout, not a run deadline.
          idle_timeout: env.request.read_timeout || env.request.timeout
        )
      end

      def gateway_for(url)
        id = url.host.to_s[HOST, 1]
        gateway = AgentGateway.reverse_tunnel.active.find_by(id: id) if id
        gateway || raise(Error.new("Reverse tunnel gateway is unavailable", code: "tunnel_gateway_error"))
      end

      # RubyLLM routes a chunk by the status it sees on the env, so the status
      # must be in place before the first chunk.
      def stash_head(env, head)
        env.status = head.status
        env.response_headers = Faraday::Utils::Headers.new.update(head.headers)
      end

      def receive_chunk(env, received, data)
        received.bytes += data.bytesize
        return received.body << data unless env.request.stream_response?

        env.request.on_data.call(data, received.bytes, env)
      end
    end
  end
end
