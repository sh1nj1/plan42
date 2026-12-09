# frozen_string_literal: true

module Collavre
  module CliProxy
    # The engine that actually ran one chat completion, as the proxy names it in
    # the response headers. RubyLLM keeps the Faraday response on the message
    # (`Message#raw`) for both streaming and non-streaming calls, and the tunnel
    # adapter fills the same Faraday headers from the relayed response head, so
    # one reader serves direct and reverse gateways alike.
    module CallRuntime
      ENGINE_HEADER = "X-Runtime-Engine"
      VERSION_HEADER = "X-Runtime-Engine-Version"

      def self.from_response(response)
        raw = response.respond_to?(:raw) ? response.raw : nil
        from_headers(raw.respond_to?(:headers) ? raw.headers : nil)
      end

      # Faraday::Utils::Headers looks names up case-insensitively; a plain Hash
      # is accepted with either spelling.
      def self.from_headers(headers)
        return {} unless headers.respond_to?(:[])

        engine = header(headers, ENGINE_HEADER)
        version = header(headers, VERSION_HEADER)
        {
          runtime_engine: (engine if RuntimeManifest.engine_name?(engine)),
          runtime_engine_version: (version if RuntimeManifest.version?(version))
        }
      end

      def self.header(headers, name)
        value = headers[name] || headers[name.downcase]
        value.is_a?(Array) ? value.first : value
      end
      private_class_method :header
    end
  end
end
