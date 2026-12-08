# frozen_string_literal: true

require "test_helper"

module Collavre
  module Pdd
    class TemplateTest < ActiveSupport::TestCase
      setup do
        @user = users(:one)
        Current.user = @user
      end

      teardown { Current.reset }

      test "creates a root template owned by the user, once" do
        template = Template.for(@user)

        assert_equal template, Template.for(@user)
        assert_nil template.parent_id
        assert_equal @user, template.user
        assert_equal "pdd_template", template.creative_type
        assert template.has_permission?(@user, :admin)
        assert_equal 1, Creative.where(user: @user).where("data->>'kind' = 'pdd_template'").count
      end

      test "holds the agent guide in the user's locale" do
        @user.update!(locale: "ko")
        template = Template.for(@user)

        assert_includes template.description, "PDD 템플릿"
        sections = template.children.order(:sequence, :id).reject(&:workflow_rule?)
        titles = sections.map { |child| Nokogiri::HTML.fragment(child.description).at("p").text }
        assert_equal [ "기본 구조", "슬라이드 규칙", "검토와 승인" ], titles
        assert sections.none? { |child| child.creative_type.present? }
        approval = template.children.find { |child| child.data["pdd_rule"] == "approval" }
        assert_includes approval.description, "구현을 시작할까요?"
        assert_includes approval.description, "최종 머지는 사용자가 결정합니다."
        assert_not template.counts_toward_progress?
      end

      test "the English guide lists the default structure and slide rules" do
        @user.update!(locale: "en")
        guide = ([ Template.for(@user) ] + Template.for(@user).children.to_a).map(&:description).join("\n")

        [ "Problem", "Solution", "Key decisions", "User flow", "Screens", "Data/Structure", "Edge cases",
          "Completion criteria", "Phase plan", "conclusion-style title", "At most 5 bullets", "ppt-slide",
          "data-ppt-format", "2 levels deep", "last line", "0 = in review, 1 = approved", "approval rate",
          "sets it back to 0" ].each { |text| assert_includes guide, text }
      end

      test "each user gets an own template and an archived one is replaced" do
        other = users(:two)
        mine = Template.for(@user)

        assert_not_equal mine, Template.for(other)
        mine.update_column(:archived_at, Time.current)
        assert_not_equal mine, Template.for(@user)
      end

      test "adds the approval and sync rules as workflow rules" do
        template = Template.for(@user)
        rules = template.children.select(&:workflow_rule?).index_by { |rule| rule.data["pdd_rule"] }

        assert_equal %w[approval sync], rules.keys.sort
        approval = Workflow::Rule.from(rules["approval"])
        assert_equal "creative_completed", approval.event_name
        assert_equal({ "scope" => "direct" }, approval.conditions)
        assert approval.auto?
        sync = Workflow::Rule.from(rules["sync"])
        assert_equal "github_pr_merged", sync.event_name
        assert sync.auto?
        assert_includes rules["approval"].description, "Start implementing {{deck_title}}?"
        assert_includes rules["approval"].description, "The user decides the final merge."
        assert_includes rules["sync"].description, "github_pr_diff"
        assert_equal template.description, Template.for(@user).description
        assert_equal 2, template.children.select(&:workflow_rule?).size
      end

      test "an existing template gets missing rules once and keeps edited or archived ones" do
        template = Template.for(@user)
        rule = ->(key) { template.reload.children.select { |child| child.data["pdd_rule"] == key } }
        rule.call("sync").first.update!(description: "My sync rule")
        rule.call("approval").first.destroy!

        2.times { Template.for(@user) }

        assert_equal 1, rule.call("approval").size
        assert_includes rule.call("sync").first.description, "My sync rule"
        rule.call("approval").first.update_column(:archived_at, Time.current)
        Template.for(@user)
        assert_equal 1, rule.call("approval").size
      end

      test "a metadata edit keeps the rule marker" do
        assert_includes Creative.reserved_metadata_keys, Template::RULE_MARKER
      end
    end
  end
end
