# frozen_string_literal: true

require "test_helper"

module Collavre
  module Topics
    class TopicDestroyTest < ActiveSupport::TestCase
      test "deleting a topic ends its loop and preserves trigger settings" do
        source = creatives(:tshirt)
        source.update!(data: { "trigger" => { "enabled" => true } })
        %w[keep drop_trigger].each do |kind|
          topic = source.topics.create!(name: "Loop #{kind}", user: users(:one))
          seed_loop!(source, { "source" => (kind if kind == "keep"), "state" => "running", "trigger_topic_id" => topic.id }.compact)

          TopicDestroy.new(topic: topic, source_creative: source).call

          assert_nil loop_config(source, topic: topic.id)
          assert_equal 0, LoopRun.where(topic_id: topic.id).count
          assert_equal({ "trigger" => { "enabled" => true } }, source.reload.data)
          assert_not source.keep_loop?(topic: topic.id)
        end
      end

      test "deleting another topic preserves keep and drop loops" do
        source = creatives(:tshirt)
        %w[keep drop].each do |kind|
          loop_topic = source.topics.create!(name: "Loop #{kind}", user: users(:one))
          topic = source.topics.create!(name: "Delete #{kind}", user: users(:one))
          config = seed_loop!(source, { "source" => kind, "state" => "running", "trigger_topic_id" => loop_topic.id })
          TopicDestroy.new(topic: topic, source_creative: source).call
          assert_equal config, loop_config(source, topic: loop_topic)
        end
      end

      test "rejects deletion when the topic moved before its lock" do
        user = users(:one)
        source = Creative.create!(description: "Source", user: user)
        destination = Creative.create!(description: "Destination", user: user)
        topic = source.topics.create!(name: "Moving", user: user)
        destroy = TopicDestroy.new(topic: topic, source_creative: source)

        TopicMove.new(topic: topic, target_creative: destination).call

        error = assert_raises(TopicMove::SourceChangedError) { destroy.call }

        assert_equal I18n.t("collavre.topics.move.source_changed"), error.message
        assert_equal destination.id, topic.reload.creative_id
      end

      test "locks the topic before destroying it" do
        user = users(:one)
        source = Creative.create!(description: "Source", user: user)
        topic = source.topics.create!(name: "Delete", user: user)
        calls = []
        lock_topic = -> { calls << :topic_lock }
        destroy_topic = -> { calls << :destroy; true }

        topic.stub(:lock!, lock_topic) do
          topic.stub(:destroy!, destroy_topic) do
            TopicDestroy.new(topic: topic, source_creative: source).call
          end
        end

        assert_equal %i[topic_lock destroy], calls
      end
    end
  end
end
