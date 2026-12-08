module Collavre
  class Comment < ApplicationRecord
    # Where each quote of a message came from, so clicking a quote can keep the
    # exact passage highlighted in its source. One anchor per quote, in the
    # order the quotes appear in the message:
    #
    #   { "kind" => "creative" | "comment", "text" => "...", "id" => 7,
    #     "ranges" => [{ "id" => 12, "start" => 3, "end" => 9, "text" => "..." }] }
    #
    # start/end are offsets into the rendered text of the source body and text
    # is what they covered; a selection that spans several creatives has one
    # range per creative. The client re-finds the text when the source changed
    # since the quote. id (optional, creative quotes) is the quoted creative
    # itself, which differs from quoted_creative_id when a message quotes
    # several creatives (e.g. two slides under their common parent).
    module QuoteAnchors
      extend ActiveSupport::Concern

      KINDS = %w[creative comment].freeze
      MAX_ANCHORS = 20
      MAX_RANGES = 50
      MAX_TEXT_LENGTH = 10_000

      def quote_anchors=(value)
        super(QuoteAnchors.normalize(value))
      end

      # What the chat needs to highlight this message's quotes in their source;
      # nil when the message quotes nothing. Messages from before anchors were
      # stored fall back to the quote target and text.
      def quote_source_payload
        return if quoted_creative_id.blank? && quoted_comment_id.blank?

        { creativeId: quoted_creative_id, commentId: quoted_comment_id,
          text: quoted_text, anchors: quote_anchors || [] }
      end

      def quoted_chat_source_ids
        ids = Array(quote_anchors).select { |anchor| anchor["kind"] == "comment" }
          .flat_map { |anchor| anchor["ranges"].pluck("id") }
        ids << quoted_comment_id if quoted_comment_id
        ids
      end

      def self.normalize(value)
        value = parse(value)
        return nil unless value.is_a?(Array)

        anchors = value.first(MAX_ANCHORS).filter_map { |anchor| normalize_anchor(anchor) }
        anchors.presence
      end

      def self.parse(value)
        return value unless value.is_a?(String)

        JSON.parse(value)
      rescue JSON::ParserError
        nil
      end

      def self.normalize_anchor(anchor)
        return unless anchor.respond_to?(:to_h)

        anchor = anchor.to_h.stringify_keys
        kind = anchor["kind"].to_s
        text = anchor["text"].to_s
        return unless KINDS.include?(kind) && text.present?

        ranges = Array(anchor["ranges"]).first(MAX_RANGES).filter_map { |range| normalize_range(range) }
        normalized = { "kind" => kind, "text" => text.first(MAX_TEXT_LENGTH), "ranges" => ranges }
        source_id = Integer(anchor["id"], exception: false) if kind == "creative"
        normalized["id"] = source_id if source_id&.positive?
        normalized
      end

      def self.normalize_range(range)
        return unless range.respond_to?(:to_h)

        range = range.to_h.stringify_keys
        id, start, finish = range.values_at("id", "start", "end").map { |v| Integer(v, exception: false) }
        return unless id&.positive? && start && finish && start >= 0 && finish > start

        normalized = { "id" => id, "start" => start, "end" => finish }
        text = range["text"]
        normalized["text"] = text.to_s.first(MAX_TEXT_LENGTH) if text.present?
        normalized
      end
    end
  end
end
