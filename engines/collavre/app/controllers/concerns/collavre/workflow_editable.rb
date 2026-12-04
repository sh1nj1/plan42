# frozen_string_literal: true

module Collavre
  # Saves a workflow rule's settings. Rules live under ordinary documents and
  # apply wherever that document (or the rule) is connected as chat context,
  # so editing needs admin on the rule and on the document that holds it.
  module WorkflowEditable
    extend ActiveSupport::Concern

    # Settings and vocabulary for the inline rule panel. A link row shows the
    # rule it points to; the returned id is where settings are saved.
    def workflow_rule
      rule = @creative.workflow_rule? ? @creative : @creative.effective_origin(Set.new)
      return unless workflow_access?(@creative, :read) && workflow_access?(rule, :read)
      return workflow_error(:not_direct_rule) unless rule.workflow_rule?

      render json: Workflow::Editor.new(rule, Current.user).as_json
    end

    def update_workflow_rule
      return unless workflow_access?(@creative, :admin)
      return workflow_error(:not_direct_rule) unless Workflow::RuleSettings.new(@creative, Current.user).editable?
      return unless workflow_access?(@creative.parent, :admin)

      save_workflow_rule(@creative)
    end

    private

    def creative_edit_access?
      readable = Creatives::PermissionFilter.new(user: Current.user).readable_ids([ @creative.id ]).any?
      return true if readable && @creative.has_permission?(Current.user, :write)

      redirect_to @creative, alert: t("collavre.creatives.errors.no_permission")
      false
    end

    def workflow_access?(creative, permission)
      allowed = Creatives::PermissionFilter.new(user: Current.user)
        .readable_ids([ creative.id ], min_permission: permission).any?
      return true if allowed

      render json: { error: t("collavre.creatives.errors.no_permission") }, status: :forbidden
      false
    end

    def save_workflow_rule(rule)
      payload = params[:workflow_rule]
      payload = payload.to_unsafe_h if payload.is_a?(ActionController::Parameters)
      errors = Workflow::RuleSettings.new(rule, Current.user).assign(payload)
      return render json: { errors: errors }, status: :unprocessable_entity if errors.any?

      if rule.save
        render json: Workflow::Editor.new(rule, Current.user).rule_json, status: :ok
      else
        render json: { errors: rule.errors.full_messages }, status: :unprocessable_entity
      end
    end

    def workflow_error(key)
      render json: { error: t("collavre.workflow.editor.errors.#{key}") }, status: :unprocessable_entity
    end
  end
end
