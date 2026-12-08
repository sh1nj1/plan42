# frozen_string_literal: true

require "test_helper"

module Collavre
  module AiAgent
    # System contexts (e.g. the PDD template on a deck) reach prompts through
    # the ordinary Context Creative path, first, and a change to them makes a
    # session-backed agent receive the full context again.
    class MessageBuilderSystemContextTest < ActiveSupport::TestCase
      setup do
        @user = users(:one)
        @agent = users(:ai_bot)
        @guide = Creative.create!(description: "<p>PDD guide</p>", user: @user)
        @notes = Creative.create!(description: "<p>Team notes</p>", user: @user)
        @deck = Creative.create!(description: "<p>Deck</p>", user: @user, data: { "context_ids" => [ @notes.id ] })
        @slide = Creative.create!(description: "<p>Problem</p>", user: @user, parent: @deck)
        @comment = @slide.comments.create!(content: "Review this slide", user: @user)
      end

      test "system contexts are injected before user contexts" do
        @deck.update!(data: @deck.data.merge("system_context_ids" => [ @guide.id ]))

        assert_equal [ @guide.id, @notes.id ], injected_context_ids(build)
      end

      test "a disabled system context is not injected" do
        @deck.update!(data: @deck.data.merge("system_context_ids" => [ @guide.id ]))
        @slide.update_context_settings(disabled_context_ids: [ @guide.id ])

        assert_equal [ @notes.id ], injected_context_ids(build)
      end

      test "registering a system context on the deck flags the context as changed" do
        reply_as_agent
        assert_not build[:context_changed]

        @deck.add_system_context_id(@guide.id)
        @deck.save!

        assert build[:context_changed]
      end

      test "turning a system context off on the slide flags the context as changed" do
        @deck.update!(data: @deck.data.merge("system_context_ids" => [ @guide.id ]))
        reply_as_agent
        assert_not build[:context_changed]

        @slide.update_context_settings(disabled_context_ids: [ @guide.id ])

        assert build[:context_changed]
      end

      test "editing the system context creative flags the context as changed" do
        @deck.update!(data: @deck.data.merge("system_context_ids" => [ @guide.id ]))
        reply_as_agent

        @guide.update!(description: "<p>PDD guide v2</p>")

        assert build[:context_changed]
      end

      private

      def reply_as_agent
        @slide.comments.create!(content: "Noted", user: @agent, topic_id: @comment.topic_id)
      end

      def build
        context = { "comment" => { "id" => @comment.id, "content" => @comment.content }, "creative" => { "id" => @slide.id } }
        MessageBuilder.new(agent: @agent, context: context, original_comment: @comment).build
      end

      def injected_context_ids(result)
        result[:messages].select { |message| message[:kind] == :context_creative }
                         .map { |message| message[:parts].first[:text][/Context Creative \(id: (\d+)\)/, 1].to_i }
      end
    end
  end
end
