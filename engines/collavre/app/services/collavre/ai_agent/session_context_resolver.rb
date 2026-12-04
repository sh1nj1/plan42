# frozen_string_literal: true

module Collavre
  module AiAgent
    class SessionContextResolver
      # A session-backed agent keeps the conversation in its own session, so the
      # history window — and the notice about what that window left out — would
      # only repeat or misdescribe what it already holds.
      SESSION_OWNED_KINDS = [ :chat_history, HistoryNotice::KIND ].freeze
      # What an incremental turn sends: the new message and the context that
      # workflow rules added to this turn alone.
      TURN_KINDS = [ WorkflowContext::KIND, :trigger ].freeze

      def initialize(agent:, messages_data:, system_prompt:)
        @agent = agent
        @messages_data = messages_data
        @system_prompt = system_prompt
      end

      def resolve
        if @agent.supports_session? && !needs_full_context?
          incremental_payload
        else
          full_payload
        end
      end

      private

      def needs_full_context?
        @messages_data[:first_message] || @messages_data[:context_changed]
      end

      def full_payload
        msgs = @messages_data[:messages]
        msgs = msgs.reject { |m| m[:kind].in?(SESSION_OWNED_KINDS) } if @agent.supports_session?

        {
          messages: msgs,
          system_prompt: @system_prompt,
          first_message: @messages_data[:first_message],
          context_changed: @messages_data[:context_changed]
        }
      end

      def incremental_payload
        turn_only = @messages_data[:messages].select { |m| m[:kind].in?(TURN_KINDS) }

        {
          messages: turn_only,
          system_prompt: nil,
          first_message: false,
          context_changed: false
        }
      end
    end
  end
end
