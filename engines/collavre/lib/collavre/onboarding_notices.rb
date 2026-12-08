# frozen_string_literal: true

module Collavre
  # The first-run onboarding missions shown in the notice bar, in step order.
  # Each one points at the UI element that does the task (:target) and finishes
  # from the domain event that task emits (:completes_on). done_when only backfills
  # users who did the task before the mission reached them.
  module OnboardingNotices
    CREATIVE_CREATED = "creative_created.collavre"
    COMMENT_CREATED = "comment_created.collavre"
    AI_AGENT_CREATED = "ai_agent_created.collavre"
    PROXY_INSTALLED = "local_proxy_installed.collavre"
    GATEWAY_CONNECTED = "agent_gateway_connected.collavre"
    INTEGRATIONS_UPDATED = "integration_settings_updated.collavre"
    FCM_WIF_KEYS = %i[fcm_wif_audience fcm_wif_credential_source].freeze
    # The encrypted credentials paths config/fcm_configuration.rb falls back to.
    FCM_CREDENTIALS = {
      firebase_project_id: %i[firebase project_id],
      firebase_service_account_json: %i[fcm service_account_json],
      fcm_wif_audience: %i[fcm wif_audience],
      fcm_wif_credential_source: %i[fcm wif_credential_source],
      fcm_sender_id: %i[fcm sender_id],
      google_application_credentials: %i[fcm google_application_credentials]
    }.freeze

    module_function

    def register
      NoticeRegistry.register(:onboarding_first_creative,
        kind: :mission, group: :onboarding, icon: "🌱",
        target: ".new-root-creative-btn, .add-creative-btn",
        cta_path: ->(routes, _user) { routes.creatives_path },
        done_when: ->(user) { creative_created?(user) },
        completes_on: { CREATIVE_CREATED => ->(payload) { content_creation?(payload[:creative]) } })

      NoticeRegistry.register(:onboarding_sub_creative,
        kind: :mission, group: :onboarding, icon: "🌿",
        target: ".add-creative-btn",
        cta_path: method(:latest_creative_path),
        done_when: ->(user) { creative_created?(user, child: true) },
        completes_on: { CREATIVE_CREATED => ->(payload) { content_creation?(payload[:creative]) && payload[:creative].parent_id.present? } })

      NoticeRegistry.register(:onboarding_call_agent,
        kind: :mission, group: :onboarding, icon: "🌳",
        target: "[data-comments--form-target='textarea']",
        audience: method(:agent_available?),
        translation_options: ->(_user) { { agent_name: Kollavy.agent&.name } },
        allow_early_completion: true,
        cta_path: method(:agent_chat_path),
        done_when: method(:agent_called?),
        completes_on: { COMMENT_CREATED => ->(payload) { payload[:comment].mentioned_users.ai_agents.exists? } })

      register_local_agent
    end

    def register_local_agent
      register_mission(:onboarding_install_proxy, icon: "📦", target: "#local-agent-install-command",
        cta_path: ->(routes, _user) { routes.local_agent_setup_path },
        done_when: method(:gateway_connected?), completes_on: { PROXY_INSTALLED => true, GATEWAY_CONNECTED => true })
      register_mission(:onboarding_connect_gateway, icon: "🔌",
        target: "#agent_gateway_connection_mode_reverse, .gateway-token__command",
        cta_path: ->(routes, _user) { routes.new_agent_gateway_path(connection_mode: "reverse") },
        done_when: method(:gateway_connected?), completes_on: { GATEWAY_CONNECTED => true })
      register_mission(:onboarding_register_agent, icon: "🤖", target: "#create-ai-agent-submit",
        cta_path: method(:agent_registration_path), done_when: method(:local_agent_created?),
        completes_on: { AI_AGENT_CREATED => ->(payload) { local_agent?(payload[:agent], payload[:user]) } })
      register_mission(:onboarding_configure_fcm, icon: "🔔", target: "#integration-firebase",
        audience: ->(user) { user.system_admin? && !user.ai_user? },
        cta_path: ->(routes, _user) { routes.admin_integrations_path(anchor: "integration-firebase") },
        done_when: method(:fcm_configured?), completes_on: { INTEGRATIONS_UPDATED => ->(_payload) { fcm_configured? } })
    end

    def register_mission(key, **config)
      NoticeRegistry.register(key, kind: :mission, group: :onboarding, allow_early_completion: true, **config)
    end

    def gateway_connected?(user)
      user.owned_agent_gateways.reverse_tunnel.where.not(tunnel_registered_at: nil).exists?
    end

    # Opens the agent form on the gateway the user connected most recently.
    def agent_registration_path(routes, user)
      gateway = user.owned_agent_gateways.active.reverse_tunnel.where.not(tunnel_registered_at: nil)
                    .order(tunnel_registered_at: :desc).first
      routes.new_ai_users_path(agent_gateway_id: gateway&.id)
    end

    def local_agent_created?(user)
      user.created_ai_users.ai_agents.with_llm_vendors([ "cli_proxy" ])
          .where(agent_gateway_id: user.owned_agent_gateways.reverse_tunnel.select(:id)).exists?
    end

    def local_agent?(agent, user)
      gateway = agent.agent_gateway
      agent.llm_vendor == "cli_proxy" && gateway&.reverse? && gateway.owner_id == user.id
    end

    # Server push needs the project and one credential source that
    # config/fcm_configuration.rb can actually build.
    def fcm_configured?(_user = nil)
      fcm_setting(:firebase_project_id).present? && fcm_credentials_configured?
    end

    def fcm_credentials_configured?
      fcm_setting(:firebase_service_account_json).present? || fcm_wif_configured? || fcm_adc_configured?
    end

    # WIF needs an explicit audience and credential source, or the production
    # fallback that derives both from the project number (Sender ID).
    def fcm_wif_configured?
      FCM_WIF_KEYS.all? { |key| fcm_setting(key).present? } ||
        (Rails.env.production? && fcm_setting(:fcm_sender_id).present?)
    end

    def fcm_adc_configured?
      path = fcm_setting(:google_application_credentials)
      path.present? && File.exist?(path)
    end

    # Same precedence as the FCM initializer: DB/ENV settings, then credentials.
    def fcm_setting(key)
      value = IntegrationSettings::Resolver.get(key) if IntegrationSettings::Registry.instance.find(key)
      value.presence || Rails.application.credentials.dig(*FCM_CREDENTIALS.fetch(key))
    end

    def content_creation?(creative)
      !creative.inbox? && creative.origin_id.nil?
    end

    def own_creatives(user)
      Creative.where(user: user, origin_id: nil).where.not(id: Creative.inboxes.select(:id))
    end

    # Shared children inherit their parent's owner. Applied history retains the
    # actual creator. A positive revision survives pruning, so missing history
    # alone cannot establish legacy ownership. Edited legacy rows without their
    # creation evidence conservatively require the user to create content again.
    def creative_created?(user, child: false)
      history = CreativeChange.where(operation: "create").where("creative_changes.creative_id = creatives.id")
      owned = own_creatives(user).where(revision: 0).where(history.arel.exists.not)
      owned = owned.where.not(parent_id: nil) if child
      creation_history(user, child: child).exists? || owned.exists?
    end

    def creation_history(user, child:)
      changes = CreativeChange.joins(:change_set).where(operation: "create")
        .where(creative_change_sets: { user_id: user.id, status: "applied", actor_kind: "human" })
        .where(creative_id: Creative.where(origin_id: nil).where.not(id: Creative.inboxes.select(:id)).select(:id))
      changes = changes.where("creative_changes.after ->> 'parent_id' IS NOT NULL") if child
      changes
    end

    # The creative the user touched last is where the next step happens. A
    # collaborator who only works in someone else's tree owns no root, so fall
    # back to the last creative they visited and may comment on.
    def latest_creative_path(routes, user, **options)
      creative = latest_creative(user)
      creative ? routes.creative_path(creative, **options) : routes.creatives_path
    end

    def latest_creative(user)
      own_creatives(user).active.where(parent_id: nil, origin_id: nil).order(id: :desc).first || commentable_last_visit(user)
    end

    def agent_chat_path(routes, user)
      inbox = user.inbox_creative
      routes.creative_path(inbox, open_comments: true, topic_id: inbox.main_topic.id)
    end

    # Only offer the guide while Kollavy can answer in the destination Inbox.
    def agent_available?(user)
      return false if user.ai_user?

      inbox = user.inbox_creative
      agent = Kollavy.agent
      agent&.ai_user? && !inbox.archived? && inbox.has_permission?(agent, :feedback)
    end

    def commentable_last_visit(user)
      creative = user.last_visited_creative
      return if creative&.archived? || creative&.effective_origin&.archived?

      creative if creative&.has_permission?(user, :feedback)
    end

    # Use the same mention resolver as live completion, including shared trees.
    # This one-time backfill must not depend on an asynchronous agent reply.
    def agent_called?(user)
      Comment.where(user: user).where("content LIKE ?", "%@%").includes(:user, :creative)
             .find_each.any? { |comment| comment.mentioned_users.ai_agents.exists? }
    end
  end
end
