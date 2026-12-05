# frozen_string_literal: true

module Collavre
  module Orchestration
    # The conversation a routing judge reads: the triggering comment, where it
    # was posted, and the few comments before it. Every text is squished and
    # length limited here, and private comments never leave the server.
    #
    # A short follow-up ("again", "다시", "retry") means nothing on its own, so
    # when the recent window holds no substantive human request the latest one
    # further back is added as "original_request".
    #
    #   RoutingInput.new(comment).to_h
    #   # => { "message" => {...}, "topic" => "...", "creative_path" => "...", "recent_comments" => [...] }
    class RoutingInput
      MESSAGE_LIMIT = 1_500
      HISTORY_TEXT_LIMIT = 400
      NAME_LIMIT = 60
      TITLE_LIMIT = 120
      PATH_LIMIT = 160
      PATH_DEPTH_LIMIT = 4
      RECENT_LIMIT = 3
      ORIGIN_LOOKBACK = 20
      # Anything this short is a follow-up; up to FOLLOW_UP_HINT_CHARS, so is a
      # message that asks for a repeat.
      FOLLOW_UP_MAX_CHARS = 20
      FOLLOW_UP_HINT_CHARS = 80
      FOLLOW_UP_PATTERN = /\b(again|retry|redo|once more)\b|다시|재시도|한\s?번 더/i

      def self.follow_up?(text)
        text = text.to_s.squish
        text.length <= FOLLOW_UP_MAX_CHARS || (text.length <= FOLLOW_UP_HINT_CHARS && FOLLOW_UP_PATTERN.match?(text))
      end

      def initialize(comment)
        @comment = comment
      end

      def to_h
        recent = recent_comments
        input = {
          "message" => entry(@comment, MESSAGE_LIMIT),
          "topic" => @comment.topic&.name.to_s.squish.truncate(TITLE_LIMIT),
          "creative_path" => creative_path,
          "recent_comments" => recent.map { |comment| entry(comment, HISTORY_TEXT_LIMIT) }
        }
        origin = original_request(recent)
        input["original_request"] = entry(origin, HISTORY_TEXT_LIMIT) if origin
        input
      end

      private

      def entry(comment, limit)
        {
          "author" => comment.user&.name.to_s.squish.truncate(NAME_LIMIT),
          "is_agent" => comment.user&.ai_user? || false,
          "text" => comment.content.to_s.squish.truncate(limit)
        }
      end

      # Oldest first, so the judge reads them in conversation order.
      def recent_comments
        earlier.limit(RECENT_LIMIT).to_a.reverse
      end

      def original_request(recent)
        return unless self.class.follow_up?(@comment.content)
        return if recent.any? { |comment| substantive_request?(comment) }

        older = recent.first ? earlier.where(id: ...recent.first.id) : earlier
        older.limit(ORIGIN_LOOKBACK).find { |comment| substantive_request?(comment) }
      end

      def substantive_request?(comment)
        !comment.user&.ai_user? && !self.class.follow_up?(comment.content)
      end

      def earlier
        # public_only also drops comments queued for deletion (deleting_at),
        # matching what AiAgent::MessageBuilder hands the agent.
        Comment.public_only.where(creative_id: @comment.creative_id, topic_id: @comment.topic_id)
               .where(id: ...@comment.id).includes(:user).order(id: :desc)
      end

      # Nearest levels of the creative breadcrumb the comment's author can see,
      # root first, each already a plain-text label (Creative#creative_snippet).
      def creative_path
        creative = @comment.creative
        return "" unless creative

        chain = creative.self_and_ancestors.to_a.reverse
        chain = chain.select { |node| Kollavy::AccessScope.allowed?(node, @comment.user) } if @comment.user
        Creatives::OriginChainPreloader.preload(chain)
        chain.last(PATH_DEPTH_LIMIT).map(&:creative_snippet).join(" > ").truncate(PATH_LIMIT)
      end
    end
  end
end
