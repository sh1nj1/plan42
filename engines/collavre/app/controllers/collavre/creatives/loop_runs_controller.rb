# frozen_string_literal: true

module Collavre
  module Creatives
    # The live loop of a chat topic, for the run chip in the chat header. The
    # chip controls the loop through CreativesController#trigger_action on the
    # run's creative; +automation+ refreshes the requester's own tree row,
    # which the broadcast of the change skips.
    class LoopRunsController < ApplicationController
      CONTROL_STATES = {
        "pause" => TriggerActionCommand::PAUSABLE_STATES,
        "resume" => TriggerActionCommand::RESUMABLE_STATES,
        "restart" => TriggerActionCommand::RESTARTABLE_STATES
      }.freeze

      def show
        creative = Creative.find_by(id: params[:creative_id])
        return head :not_found unless creative
        return head :forbidden unless creative.has_permission?(Current.user, :read)

        topic = creative.effective_origin(Set.new).topics.find_by(id: params[:topic_id])
        run = topic && LoopRun.live.includes(:agent, :creative, :rule).find_by(topic_id: topic.id)
        render json: {
          loop: run && loop_payload(run),
          automation: AutomationIndex.new([ creative ]).payload_for(creative)
        }
      end

      private

      def loop_payload(run)
        can_control = run.creative.has_permission?(Current.user, :write)
        AutomationIndex.loop_summary(run).merge(
          creative_id: run.creative_id,
          topic_id: run.topic_id,
          creative_title: run.creative.creative_snippet,
          rule_title: readable_rule_title(run.rule),
          actions: can_control ? actions_for(run.state) : []
        )
      end

      def actions_for(state)
        CONTROL_STATES.filter_map { |action, states| action if states.include?(state) } + [ "stop" ]
      end

      def readable_rule_title(rule)
        rule.creative_snippet if rule&.has_permission?(Current.user, :read)
      end
    end
  end
end
