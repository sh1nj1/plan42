# frozen_string_literal: true

require "test_helper"

module Collavre
  module AiAgent
    class PromptBudgetTest < ActiveSupport::TestCase
      setup do
        @agent = users(:ai_bot)
      end

      def entry(kind, text, **extra)
        { role: "user", kind: kind, parts: [ { text: text } ] }.merge(extra)
      end

      def limit!(chars)
        @agent.update!(agent_conf: { "context" => { "max_prompt_chars" => chars } }.to_json)
      end

      def total(messages)
        messages.sum { |m| m[:parts].sum { |p| p[:text].to_s.length } }
      end

      test "leaves a prompt under the default cap alone" do
        messages = [ entry(:creative_context, "a" * 1_000), entry(:trigger, "hi") ]

        assert_equal messages.deep_dup, PromptBudget.enforce!(messages, @agent)
      end

      test "sheds the oldest history first, then later linked and context creatives" do
        limit!(80)
        messages = [
          entry(:creative_context, "Creative Path: Root (id: 1)\n# Root"),
          entry(:context_creative, "c1" * 10), entry(:context_creative, "c2" * 10),
          entry(:referenced_creative, "r" * 20),
          entry(:chat_history, "h" * 20, comment_id: 1), entry(:chat_history, "h" * 20, comment_id: 2),
          entry(:trigger, "now")
        ]

        result = PromptBudget.enforce!(messages, @agent)

        assert_equal [ :creative_context, :context_creative, :context_creative, :trigger ], result.map { |m| m[:kind] }
        assert_operator total(result), :<=, 80

        limit!(60)
        result = PromptBudget.enforce!(result, @agent)
        assert_equal [ "c1" * 10 ], result.select { |m| m[:kind] == :context_creative }.map { |m| m.dig(:parts, 0, :text) }
      end

      test "removes identical history entries one at a time" do
        limit!(25)
        messages = [ entry(:chat_history, "same" * 5), entry(:chat_history, "same" * 5), entry(:trigger, "now") ]

        assert_equal 2, PromptBudget.enforce!(messages, @agent).size
      end

      test "reduces the current creative to its path when context alone is over the cap" do
        limit!(60)
        messages = [
          entry(:creative_context, "Creative Path: Root (id: 1)\nTopic: Main (id: 2)\n# Root\n#{'x' * 500}"),
          entry(:trigger, "now")
        ]

        result = PromptBudget.enforce!(messages, @agent)

        assert_equal "Creative Path: Root (id: 1)\nTopic: Main (id: 2)", result.first.dig(:parts, 0, :text)
      end

      test "cuts the largest trigger text part as a last resort and keeps images" do
        limit!(100)
        trigger = { role: "user", kind: :trigger, parts: [ { text: "Task id" }, { text: "t" * 500 }, { image: :blob } ] }

        result = PromptBudget.enforce!([ trigger ], @agent)

        parts = result.first[:parts]
        assert_equal "Task id", parts.first[:text]
        assert_includes parts[1][:text], "Message truncated to fit the context budget"
        assert_equal :blob, parts.last[:image]
        assert_equal 100, total(result)
      end

      test "bounds a long breadcrumb while retaining the current request" do
        limit!(500)
        messages = [ entry(:creative_context, "Creative Path: #{'x' * 600}"), entry(:trigger, "cancel the earlier request") ]

        result = PromptBudget.enforce!(messages, @agent)

        assert_equal "cancel the earlier request", result.last.dig(:parts, 0, :text)
        assert_equal 500, total(result)
      end

      test "preserves the anchor instead of an oversized merged prefix" do
        limit!(100)
        trigger = entry(:trigger, "old request " * 100 + "cancel the earlier request")
        trigger[:parts].first[:anchor_offset] = 1200
        trigger[:parts].unshift(text: "Task id")

        result = PromptBudget.enforce!([ trigger ], @agent)

        assert_equal "cancel the earlier request", result.first.dig(:parts, 1, :text)
        assert_equal "Task id", result.first.dig(:parts, 0, :text)
        assert_equal 0, result.first[:parts][1][:anchor_offset]
      end

      test "bounds multiple trigger text parts and a note larger than the cap" do
        limit!(5)
        trigger = entry(:trigger, "a" * 100)
        trigger[:parts] << { text: "b" * 100 }
        trigger[:parts] << { image: :blob }

        result = PromptBudget.enforce!([ trigger ], @agent)

        assert_equal 5, total(result)
        assert_equal :blob, result.first[:parts].last[:image]
      end

      test "bounds multipart retained context without changing images" do
        limit!(10)
        context = entry(:creative_context, "Creative Path: Root")
        context[:parts] += [ { image: :blob }, { text: "extra" * 100 } ]

        result = PromptBudget.enforce!([ context, entry(:trigger, "now") ], @agent)

        assert_equal 10, total(result)
        assert_equal :blob, result.first[:parts][1][:image]
        assert_equal "now", result.last.dig(:parts, 0, :text)
      end

      test "negative limits become zero" do
        limit!(-1)
        messages = [ entry(:creative_context, "Creative Path: Root"), entry(:trigger, "request") ]

        assert_equal 0, total(PromptBudget.enforce!(messages, @agent))
      end

      test "bounds other retained text even with an image only trigger" do
        limit!(5)
        image_only = { role: "user", kind: :trigger, parts: [ { image: :blob } ] }
        messages = [ entry(:chat_history, "h" * 20), entry(:system_note, "s" * 20), image_only ]

        result = PromptBudget.enforce!(messages, @agent)

        assert_equal [ :system_note, :trigger ], result.map { |m| m[:kind] }
        assert_equal "s" * 5, result.first.dig(:parts, 0, :text)
      end

      def tracked_history(notice, *ids)
        ids.map { |id| notice.track(entry(:chat_history, "h#{id}" * 30, comment_id: id), id) }
      end

      test "shed history is counted on a notice inserted where history began" do
        limit!(90)
        notice = HistoryNotice.new(topic_id: nil)
        history = tracked_history(notice, 7, 8, 9)
        messages = [ entry(:creative_context, "Creative Path: x"), *history, entry(:trigger, "now") ]

        result = I18n.with_locale(:en) { PromptBudget.enforce!(messages, @agent, history_notice: notice) }

        assert_equal 3, notice.omitted_count
        assert_equal %i[creative_context history_notice trigger], result.map { |m| m[:kind] }
        assert_includes result[1].dig(:parts, 0, :text), "3 earlier comments omitted"
        assert_operator total(result), :<=, 90
      end

      test "an existing notice is updated in place and never shed as history" do
        notice = HistoryNotice.new(topic_id: 5)
        I18n.with_locale(:en) { notice.omit([ 3 ]) }
        history = tracked_history(notice, 7, 8)
        messages = [ notice.message, *history, entry(:trigger, "now") ]
        # Room for the notice (3 chars longer once plural), one 60-char entry and the trigger.
        limit!(notice.message.dig(:parts, 0, :text).length + 70)

        result = I18n.with_locale(:en) { PromptBudget.enforce!(messages, @agent, history_notice: notice) }

        assert_equal [ :history_notice, :chat_history, :trigger ], result.map { |m| m[:kind] }
        assert_equal 8, result[1][:comment_id]
        assert_equal 2, notice.omitted_count
        assert_includes result.first.dig(:parts, 0, :text), "2 earlier comments omitted"
        assert_includes result.first.dig(:parts, 0, :text), "max_message_id=7"
      end

      test "shedding an entry the notice never tracked adds no count and no empty notice" do
        limit!(10)
        notice = HistoryNotice.new(topic_id: nil)
        messages = [ entry(:chat_history, "untracked" * 5), entry(:trigger, "now") ]

        result = PromptBudget.enforce!(messages, @agent, history_notice: notice)

        assert_equal [ :trigger ], result.map { |m| m[:kind] }
        assert_equal 0, notice.omitted_count
      end

      test "a notice that still does not fit is dropped whole, never cut" do
        limit!(10)
        notice = HistoryNotice.new(topic_id: nil)
        messages = [ *tracked_history(notice, 1), entry(:trigger, "now") ]

        result = I18n.with_locale(:en) { PromptBudget.enforce!(messages, @agent, history_notice: notice) }

        assert_equal [ :trigger ], result.map { |m| m[:kind] }
        assert_equal 1, notice.omitted_count
      end
    end
  end
end
