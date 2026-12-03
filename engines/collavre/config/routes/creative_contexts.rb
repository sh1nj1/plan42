# frozen_string_literal: true

get :contexts
patch :update_contexts
patch :update_metadata
get :workflow_rule, action: :workflow_rule
patch :workflow_rule, action: :update_workflow_rule
