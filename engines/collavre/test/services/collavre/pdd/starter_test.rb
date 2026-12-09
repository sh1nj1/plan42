# frozen_string_literal: true

require "test_helper"

module Collavre
  module Pdd
    class StarterTest < ActiveSupport::TestCase
      setup do
        @user = users(:one)
        @user.update!(locale: "en")
        Current.user = @user
        @creative = Creative.create!(description: "Checkout redesign", user: @user)
      end

      teardown { Current.reset }

      test "turns the creative into a deck with the PDD template and kicks off the agent" do
        result = I18n.with_locale(:en) { Starter.new(@creative, @user).call }

        assert result.success?
        @creative.reload
        template = Template.find(@user)
        assert @creative.deck?
        assert_equal [ template.id ], @creative.system_context_ids
        assert_equal @creative.main_topic, result.topic

        notice, instruction = @creative.comments.where(topic: result.topic).order(:id).last(2)
        assert_nil notice.user
        assert_equal "Set up the PDD template and workflow rules. You can start the review.", notice.content
        assert_equal @user, instruction.user
        assert_includes instruction.content, "PDD template](/creatives/#{template.id})"
        assert_includes instruction.content, "current description"
      end

      test "a writer starting PDD on a shared creative links the owner's template" do
        owner = users(:two)
        shared = Creative.create!(description: "Shared idea", user: owner)
        CreativeShare.create!(creative: shared, user: @user, permission: :write)

        result = I18n.with_locale(:en) { Starter.new(shared, @user).call }

        assert result.success?
        template = Template.find(owner)
        assert_equal [ template.id ], shared.reload.system_context_ids
        instruction = shared.comments.where(topic: result.topic).order(:id).last
        assert_includes instruction.content, "PDD template](/creatives/#{template.id})"
      end

      test "posts Korean messages for a Korean user" do
        result = I18n.with_locale(:ko) { Starter.new(@creative, @user).call }

        assert_equal "PDD 템플릿과 워크플로 규칙을 설정했습니다. 검토를 시작할 수 있습니다.",
                     @creative.comments.where(topic: result.topic, user_id: nil).last.content
      end

      test "a linked placement starts PDD on its origin" do
        placement = Creative.create!(user: @user, origin: @creative)

        assert Starter.new(placement, @user).call.success?
        assert @creative.reload.deck?
        assert_equal 2, @creative.comments.count
      end

      test "refuses creatives that already are or cannot become decks" do
        { "deck" => nil, "slide" => nil, "workflow_rule" => nil, "inbox" => nil, "pdd_template" => nil }.each_key do |kind|
          @creative.update_column(:data, { "kind" => kind })
          result = I18n.with_locale(:en) { Starter.new(@creative.reload, @user).call }

          assert_not result.success?, kind
          assert_equal "PDD cannot be started on this creative.", result.error
        end
        assert_equal 0, @creative.comments.count
      end

      test "refuses archived creatives" do
        @creative.update_column(:archived_at, Time.current)

        assert_not Starter.eligible?(@creative.reload)
        assert_not Starter.new(@creative, @user).call.success?
      end

      test "re-checks eligibility after locking the creative" do
        stale = Creative.find(@creative.id)
        @creative.update_column(:data, { "kind" => "deck" })

        result = Starter.new(stale, @user).call
        assert_not result.success?
        assert_equal 0, @creative.comments.count
      end

      test "reports a rejected type change without posting" do
        @creative.update_column(:data, { "workflow_rule" => {} })

        result = I18n.with_locale(:en) { Starter.new(@creative.reload, @user).call }

        assert_not result.success?
        assert_includes result.error, "workflow rule settings"
        assert_not @creative.reload.deck?
        assert_equal 0, @creative.comments.count
      end
    end
  end
end
