# frozen_string_literal: true

get :contexts
patch :update_contexts
# A person with write access takes a system context (e.g. the PDD template) off.
delete "system_contexts/:context_id", to: "creatives/system_contexts#destroy", as: :system_context
post :grant_context_agents, to: "creative_context_agents#create"
patch :update_metadata
get :workflow_rule, action: :workflow_rule
patch :workflow_rule, action: :update_workflow_rule
# Starting PDD makes the creative a deck with the PDD template as a system context.
post :pdd_start, to: "creatives/pdd_starts#create"
# The slide view reads a deck's approval state; approving a slide is a progress update.
get :pdd_approval, to: "creatives/pdd_approvals#show"
