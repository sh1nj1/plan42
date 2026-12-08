# frozen_string_literal: true

# "Follow along" restarts the step-by-step guide that also starts on its own
# right after onboarding (Collavre::OnboardingNotices.register_local_agent).
Rails.application.config.to_prepare do
  Collavre::FeatureCardRegistry.register(:local_agent, {
    icon: "💻",
    title_key: "collavre.comments.empty_state.cards.local_agent.title",
    description_key: "collavre.comments.empty_state.cards.local_agent.description",
    action: { type: :follow_along, group: Collavre::OnboardingNotices::LOCAL_AGENT_GROUP,
              label_key: "collavre.comments.empty_state.cards.local_agent.action" },
    guide: true
  })
end
