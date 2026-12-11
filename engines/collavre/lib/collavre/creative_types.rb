# frozen_string_literal: true

module Collavre
  # Registry of system creative types (`data["kind"]`). Free-form user
  # classifications ("project", "plan", ...) are not registered and get the
  # defaults: unprotected, counted toward progress, fed to prompts, no icon.
  #
  # protection:
  #   :none    - users may switch to and from the type freely
  #   :both    - the type can be neither entered nor left through type changes
  #   :one_way - admins may convert a creative INTO the type, never out of it
  #
  # Engines may register additional types from their own initializers.
  module CreativeTypes
    PROTECTIONS = %i[none both one_way].freeze

    Type = Struct.new(:key, :icon, :protection, :counts_toward_progress, :prompt_context, :editor, :label_key,
                      keyword_init: true) do
      def label
        I18n.t(label_key)
      end
    end

    @types = {}
    @mutex = Mutex.new

    class << self
      def register(key, icon: nil, protection: :none, counts_toward_progress: true, prompt_context: true,
                   editor: nil, label_key: nil)
        key = key.to_s
        protection = protection.to_sym
        raise ArgumentError, "unknown protection #{protection.inspect}" unless PROTECTIONS.include?(protection)

        type = Type.new(key: key, icon: icon, protection: protection, counts_toward_progress: counts_toward_progress,
                        prompt_context: prompt_context, editor: editor,
                        label_key: label_key || "collavre.creatives.types.#{key}").freeze
        @mutex.synchronize { @types = @types.merge(key => type).freeze }
        type
      end

      def unregister(key)
        @mutex.synchronize { @types = @types.except(key.to_s).freeze }
      end

      def find(key)
        @types[key.to_s]
      end

      def all
        @types.values
      end

      def protection(key)
        find(key)&.protection || :none
      end

      def counts_toward_progress?(key)
        type = find(key)
        type.nil? || type.counts_toward_progress
      end

      def prompt_context?(key)
        type = find(key)
        type.nil? || type.prompt_context
      end

      def icon(key)
        find(key)&.icon
      end

      def editor(key)
        find(key)&.editor
      end

      # { type_icon:, type_icon_label: } for tree rows; both nil without an icon.
      def tree_icon_payload(key)
        type = find(key)
        return { type_icon: nil, type_icon_label: nil } unless type&.icon

        { type_icon: type.icon, type_icon_label: type.label }
      end

      # Keys whose rows must not be retyped through the free-form type editor.
      def protected_types
        all.reject { |type| type.protection == :none }
      end

      # Client contract for the inline type editor: protection by key.
      def protection_map
        protected_types.to_h { |type| [ type.key, type.protection.to_s ] }
      end

      def protected_labels
        protected_types.to_h { |type| [ type.key, type.label ] }
      end
    end

    register :inbox, protection: :both
    register :workflow_rule, icon: "⚡", protection: :one_way, counts_toward_progress: false,
                             prompt_context: false, editor: :workflow_rule
    # PPT Driven Development: a deck is a creative subtree reviewed slide by
    # slide; each creative under it is a slide (see docs/features/pdd.md).
    register :deck, icon: "📽️"
    register :slide, icon: "🖼️"
    # A file an agent attached, filed under the creative it belongs to. It is
    # not a unit of work: the parent completes without it.
    register :attachment, icon: "📎", counts_toward_progress: false
    # The per-user PDD agent guide, linked to decks as a system context.
    register :pdd_template, icon: "📘", protection: :both, counts_toward_progress: false
  end
end
