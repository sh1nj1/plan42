# frozen_string_literal: true

module Collavre
  module Pdd
    # The user's PDD agent guide: a root-level creative of kind `pdd_template`
    # owned by the user, created on first use in the user's locale. Decks link
    # it as a system context (Creative::Deckable), so agents writing or
    # reviewing a deck read it through the ordinary context path.
    #
    # The guide lives in the root description and in one child per section,
    # leaving room for later workflow-rule children; rules stay configuration
    # and never reach prompts (docs/workflow_rule_editor.md).
    class Template
      KIND = "pdd_template"

      def self.for(user)
        new(user).find_or_create
      end

      def self.find(user)
        Creative.active.where(user_id: user.id, parent_id: nil).where("data->>'kind' = ?", KIND).order(:id).first
      end

      def initialize(user)
        @user = user
      end

      # The user row lock serializes concurrent first uses, so a user never
      # ends up with two templates.
      def find_or_create
        self.class.find(@user) || @user.with_lock { self.class.find(@user) || create }
      end

      private

      def create
        I18n.with_locale(@user.locale.presence || I18n.default_locale) do
          root = build_creative("#{I18n.t('collavre.pdd.template.title')}\n\n#{I18n.t('collavre.pdd.template.intro')}",
                                data: { "kind" => KIND })
          I18n.t("collavre.pdd.template.sections").each do |section|
            build_creative("#{section[:title]}\n\n#{section[:body]}", parent: root)
          end
          root
        end
      end

      def build_creative(markdown, parent: nil, data: {})
        Creative.create!(user: @user, parent: parent, data: data, progress: 0,
                         content_type_input: "markdown", markdown_source: markdown)
      end
    end
  end
end
