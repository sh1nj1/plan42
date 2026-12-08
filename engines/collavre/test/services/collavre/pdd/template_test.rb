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
        titles = template.children.order(:sequence, :id).map { |child| Nokogiri::HTML.fragment(child.description).at("p").text }
        assert_equal [ "기본 구조", "슬라이드 규칙", "검토와 승인" ], titles
        assert template.children.none? { |child| child.creative_type.present? }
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
    end
  end
end
