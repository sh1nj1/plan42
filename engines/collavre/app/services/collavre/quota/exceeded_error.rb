# frozen_string_literal: true

module Collavre
  module Quota
    class ExceededError < StandardError
      # The Claude CLI's subscription cap. Its wording is the signal: it has
      # shipped as "5-hour", "Fable", "weekly" and "Opus" limits, reached the
      # app through cli_proxy and generic OpenAI-compatible vendors, under
      # insufficient_quota, rate_limit_exceeded and unmapped codes, and with or
      # without a parsed response body. Matching any of those incidental parts
      # is what kept regressing, so none of them gate recognition. A transient
      # rate limit, spending cap or token/context limit is not a session cap.
      CLAUDE_SESSION_LIMIT = /
        \byou(?:['’]ve|\s+have)\s+(?:hit|reached)\s+your\s+
        (?:(?!(?:rate|spending|token|context|input|budget|credit)s?\b)[\w.-]+\s+){0,3}?limit\b
        (?:\s*[·•|-]\s*resets\s+(?<reset>[^\n]+))?
      /ix
      # Without a reset marker the wording alone is too generic to trust from
      # any provider; it also needs the Claude CLI's own context.
      CLAUDE_CONTEXT = /\bClaude\b/i
      # Older Claude CLI releases: "Claude AI usage limit reached|<epoch>".
      CLAUDE_EPOCH_LIMIT = /\bClaude(?:\s+AI)?\s+usage\s+limit\s+reached\|(?<epoch>\d{10})\b/i
      BILLING = /billing|credit balance|payment|account (?:disabled|deactivated|on hold)/i

      attr_reader :reset_at

      def initialize(reset_at: nil)
        @reset_at = reset_at
        super("Agent session quota exhausted")
      end

      # Every vendor recognizes the Claude session cap from the body message,
      # RubyLLM's provider_message (kept even when messages are redacted) or
      # the exception message when it carries a parseable "· resets" time or
      # Claude context. An ambiguous "You have reached your usage limit." counts only
      # for the cli_proxy vendor, whose only upstream is the Claude CLI.
      # A structured insufficient_quota without that text
      # counts only for the cli_proxy vendor (session_cap_only: false), whose
      # proxy maps provider_quota to it; elsewhere it is ordinary API billing.
      def self.from_response(error, session_cap_only: false)
        response = error.try(:response)
        detail = error_detail(response.try(:body))
        messages = error_messages(error, detail)
        # An explicit billing or account error in any message is terminal, even
        # when it also carries session-cap wording.
        return if messages.any? { |text| BILLING.match?(text.to_s) }

        cap = claude_session_cap(messages, trust_bare_wording: !session_cap_only) ||
          structured_quota(detail, session_cap_only)
        new(reset_at: RetryTime.parse(retry_header(response)) || cap[:reset_at]) if cap
      end

      # A structured insufficient_quota without session-cap wording; only the
      # cli_proxy vendor maps provider_quota to it.
      def self.structured_quota(detail, session_cap_only)
        return if session_cap_only || detail.nil?

        { reset_at: nil } if (detail["code"] || detail["type"]) == "insufficient_quota"
      end
      private_class_method :structured_quota

      # Scans every message before deciding, so a timed reset in one message
      # wins over an untimed match in an earlier one. Outside cli_proxy a reset
      # marker vouches for the wording only when it parses to a real reset.
      def self.claude_session_cap(messages, trust_bare_wording:)
        caps = messages.filter_map { |text| session_cap_in(text.to_s, trust_bare_wording) }
        caps.find { |cap| cap[:reset_at] } || caps.first
      end
      private_class_method :claude_session_cap

      def self.session_cap_in(text, trust_bare_wording)
        if (match = CLAUDE_SESSION_LIMIT.match(text))
          reset_at = match[:reset] && RetryTime.parse_claude_clock(match[:reset].strip)
          { reset_at: reset_at } if reset_at || trust_bare_wording || text.match?(CLAUDE_CONTEXT)
        elsif (match = CLAUDE_EPOCH_LIMIT.match(text))
          { reset_at: RetryTime.parse(Time.at(match[:epoch].to_i).httpdate) }
        end
      end
      private_class_method :session_cap_in

      def self.error_detail(body)
        body = JSON.parse(body) if body.is_a?(String)
        detail = body["error"] if body.is_a?(Hash)
        detail if detail.is_a?(Hash)
      rescue JSON::ParserError
        nil
      end
      private_class_method :error_detail

      # Body message, RubyLLM's provider_message (kept even when messages are
      # redacted) and the exception message, in that order.
      def self.error_messages(error, detail)
        provider_message = error.provider_message if error.respond_to?(:provider_message)
        [ detail&.dig("message"), provider_message, error.message ]
      end
      private_class_method :error_messages

      def self.retry_header(response)
        headers = response.headers if response.respond_to?(:headers)
        headers&.find { |key, _| key.to_s.downcase == "retry-after" }&.last
      end
    end
  end
end
