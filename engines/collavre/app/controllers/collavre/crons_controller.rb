# frozen_string_literal: true

module Collavre
  class CronsController < ApplicationController
    include Collavre::CreativePermissionGuard

    before_action :set_creative
    before_action :require_creative_write!

    PAUSED_VALUES = { true => true, false => false, "true" => true, "false" => false }.freeze

    def update
      task = find_recurring_task
      return head :not_found unless task

      changes = update_params
      if changes[:paused] == :invalid
        return render json: { error: t("collavre.crons.paused_invalid") }, status: :unprocessable_entity
      end
      if changes.empty? || changes.key?(:message) && changes[:message].blank?
        return render json: { error: t("collavre.crons.message_required") }, status: :unprocessable_entity
      end

      result = Tools::CronUpdateService.new.call(key: task.key, **changes)
      return render json: result, status: :unprocessable_entity if result[:error]

      render json: changes.merge(paused: result[:paused])
    end

    def destroy
      task = find_recurring_task
      return head :not_found unless task

      task.destroy!
      Crons::ChangeBroadcaster.call(@creative)
      head :no_content
    end

    private

    def set_creative
      @creative = Creative.find(params[:creative_id]).effective_origin
    end

    def update_params
      changes = {}
      changes[:message] = params[:message].to_s if params.key?(:message)
      changes[:paused] = PAUSED_VALUES.fetch(params[:paused], :invalid) if params.key?(:paused)
      changes
    end

    def recurring_tasks
      Crons::RecurringTaskIndex.for_creative_family(@creative).tasks_for(@creative.id)
    end

    def find_recurring_task
      recurring_tasks.find { |candidate| candidate.key == params[:key] }
    end
  end
end
