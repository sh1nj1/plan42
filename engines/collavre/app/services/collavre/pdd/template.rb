# frozen_string_literal: true

module Collavre
  module Pdd
    # The user's PDD agent guide: a root-level creative of kind `pdd_template`
    # owned by the user, created on first use in the user's locale. Decks link
    # it as a system context (Creative::Deckable), so agents writing or
    # reviewing a deck read it through the ordinary context path.
    #
    # The guide lives in the root description and in one child per section.
    # Two workflow-rule children automate the deck's life cycle: approval
    # (creative_completed on the deck itself) and sync (github_pr_merged).
    # Rules stay configuration and never reach prompts
    # (docs/workflow_rule_editor.md).
    class Template
      KIND = "pdd_template"
      # Marks the rules this class added, so each is added once per template
      # (existing templates get them on next use) and user edits are kept.
      RULE_MARKER = "pdd_rule"
      AUTO_AGENT = { "type" => "agent", "agent_ids" => [] }.freeze
      RULES = {
        "approval" => { "on" => "creative_completed", "when" => { "scope" => "direct" }, "handler" => AUTO_AGENT },
        "sync" => { "on" => "github_pr_merged", "handler" => AUTO_AGENT }
      }.freeze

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
        template = self.class.find(@user) || @user.with_lock { self.class.find(@user) || create }
        ensure_rules(template)
        template
      end

      private

      def create
        in_locale do
          root = build_creative("#{I18n.t('collavre.pdd.template.title')}\n\n#{I18n.t('collavre.pdd.template.intro')}",
                                data: { "kind" => KIND })
          I18n.t("collavre.pdd.template.sections").each do |section|
            build_creative("#{section[:title]}\n\n#{section[:body]}", parent: root)
          end
          root
        end
      end

      # Archived rules count as present: the user turned them off.
      def ensure_rules(template)
        return if missing_rules(template).empty?

        template.with_lock do
          missing = missing_rules(template)
          in_locale { missing.each { |key| build_rule(template, key) } }
        end
      end

      def missing_rules(template)
        RULES.keys - template.children.pluck(:data).filter_map { |data| data[RULE_MARKER] if data.is_a?(Hash) }
      end

      def build_rule(template, key)
        build_creative(I18n.t("collavre.pdd.rules.#{key}"), parent: template,
                       data: { "kind" => "workflow_rule", "workflow_rule" => RULES.fetch(key).deep_dup, RULE_MARKER => key })
      end

      def in_locale(&)
        I18n.with_locale(@user.locale.presence || I18n.default_locale, &)
      end

      def build_creative(markdown, parent: nil, data: {})
        Creative.create!(user: @user, parent: parent, data: data, progress: 0,
                         content_type_input: "markdown", markdown_source: markdown)
      end
    end
  end
end
