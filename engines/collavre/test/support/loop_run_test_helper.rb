# frozen_string_literal: true

# Seeds and reads repeat-loop state (Collavre::LoopRun rows) in tests.
module LoopRunTestHelper
  # Makes +config+ the live loop of +creative+ in +topic+ (default: the
  # config's trigger topic, else the creative's Main topic), superseding the
  # topic's previous loop. Returns the stored config.
  def seed_loop!(creative, config, topic: nil, queued_dispatches: nil, recovery: nil)
    topic_id = Collavre::LoopState.topic_id(topic) || config["trigger_topic_id"] || creative.main_topic.id
    Collavre::LoopRun.live.where(topic_id: topic_id).find_each(&:archive!)
    Collavre::LoopRun.create!(topic_id: topic_id, creative_id: creative.id, config: config,
                              queued_dispatches: queued_dispatches, recovery: recovery).config
  end

  # The live loop config of +creative+ in +topic+, or its primary loop when
  # no topic is given.
  def loop_config(creative, topic: nil)
    topic ? Collavre::LoopState.read(creative, topic: topic) : Collavre::LoopState.primary(creative)
  end

  # The live LoopRun row of +creative+ (in +topic+ when given).
  def live_loop_run(creative, topic: nil)
    scope = Collavre::LoopRun.live.where(creative_id: creative.id)
    scope = scope.where(topic_id: Collavre::LoopState.topic_id(topic)) if topic
    scope.order(:id).last
  end
end
