# frozen_string_literal: true

module Collavre
  module GatewayTunnel
    # Drop-in for Collavre::HttpClient over a reverse tunnel, so CliProxy::Client
    # (admin, provisioning, health) works unchanged. Tunnel failures surface as
    # HttpClient::ConnectionError, which the client already maps to
    # `proxy_unreachable`.
    class HttpClient
      Response = Struct.new(:code, :message, :body, :headers) do
        def success?
          code.between?(200, 299)
        end

        def json
          body.blank? ? nil : JSON.parse(body)
        end
      end

      def initialize(gateway:, timeout:, max_response_bytes: nil)
        @gateway = gateway
        @timeout = timeout
        @max_response_bytes = max_response_bytes
      end

      def get(url, headers: {})
        request(:get, url, nil, headers)
      end

      def post(url, body: nil, headers: {})
        request(:post, url, body, headers)
      end

      def delete(url, headers: {})
        request(:delete, url, nil, headers)
      end

      private

      def request(method, url, body, headers)
        response_body = +""
        head = Exchange.new(
          gateway: @gateway, method: method, path: URI.parse(url).request_uri,
          headers: headers, body: body, deadline: Time.current + @timeout
        ).perform(on_head: ->(_head) { }, on_chunk: ->(data) { append(response_body, data) })
        Response.new(head.status, Rack::Utils::HTTP_STATUS_CODES[head.status].to_s, response_body, head.headers)
      rescue Error => e
        raise Collavre::HttpClient::ConnectionError, e.message
      end

      def append(buffer, data)
        if @max_response_bytes && buffer.bytesize + data.bytesize > @max_response_bytes
          raise Collavre::HttpClient::ResponseTooLarge, "HTTP response exceeds #{@max_response_bytes} bytes"
        end

        buffer << data
      end
    end
  end
end
