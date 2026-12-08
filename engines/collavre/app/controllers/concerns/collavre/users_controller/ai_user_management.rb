module Collavre
  module UsersController::AiUserManagement
    extend ActiveSupport::Concern

    included do
      before_action :set_user_for_ai_actions, only: [ :edit_ai, :update_ai ]
      before_action :verify_ai_user, only: [ :edit_ai, :update_ai ]
      before_action :verify_ai_profile_access, only: :edit_ai
      before_action :verify_ai_user_authorization, only: :update_ai
    end

    def new_ai
      @available_tools = load_available_tools
      @llm_models = Collavre::LlmModel.suggestions
      @agent_gateways = chat_capable_agent_gateways(Current.user)

      if params[:local_agent_setup] == "1"
        @setup_gateway = @agent_gateways.find { |gateway| gateway.reverse? && gateway.id.to_s == params[:agent_gateway_id] }
      end

      if params[:copy_from].present?
        source = Collavre::User.find_by(id: params[:copy_from])
        if source&.ai_user? && source.created_by_id == Current.user.id
          @copy_source = source
          @copy_name = "#{source.name} (copy)"
        end
      end
    end

    def create_ai
      @user = Collavre::User.new(new_ai_user_attributes)
      @user.agent_conf = params[:agent_conf] if @user.respond_to?(:agent_conf=) && params[:agent_conf].present?

      saved = Collavre::User.transaction do
        next false unless @user.save

        remember_llm_model(@user)
        Collavre::Contact.ensure(user: Current.user, contact_user: @user)
        share_ai_agent_to_creative(@user, params[:creative_id])
        true
      end

      if saved
        complete_ai_creation
      else
        flash.now[:alert] = @user.errors.full_messages.to_sentence
        @available_tools = load_available_tools
        @llm_models = Collavre::LlmModel.suggestions
        @agent_gateways = chat_capable_agent_gateways(Current.user)
        render :new_ai, status: :unprocessable_entity
      end
    end

    def edit_ai
      @return_to = safe_return_to(params[:return_to].presence || request.referer)
      @read_only = !ai_profile_editable?
      @available_tools = load_available_tools
      if @read_only
        @available_tools.select! { |tool| Array(@user.tools).include?(tool[:name]) }
        return
      end

      @llm_models = Collavre::LlmModel.suggestions
      @agent_gateways = editable_agent_gateways(@user)
      @has_stored_llm_api_key = @user.llm_api_key.present?
    end

    def update_ai
      ai_params = params.require(:user).permit(:name, :system_prompt, :llm_vendor, :llm_model, :llm_api_key, :clear_llm_api_key, :gateway_url, :agent_gateway_id, :searchable, :routing_expression, :agent_conf,
                                                  :reasoning_effort, :codex_fast_mode, tools: [])
      assign_ai_gateway(ai_params)
      preserve_hidden_tools(ai_params)
      clear_llm_api_key = ActiveModel::Type::Boolean.new.cast(ai_params.delete(:clear_llm_api_key))
      @has_stored_llm_api_key = @user.llm_api_key.present?
      @clear_llm_api_key = clear_llm_api_key

      if clear_llm_api_key
        ai_params[:llm_api_key] = nil
      elsif ai_params[:llm_api_key].blank?
        ai_params.delete(:llm_api_key)
      end

      updated = Collavre::User.transaction do
        next false unless @user.update(ai_params)

        if @user.saved_change_to_llm_vendor? || @user.saved_change_to_llm_model?
          remember_llm_model(@user)
        end
        true
      end

      if updated
        redirect_to update_ai_destination, notice: I18n.t("collavre.users.update_ai.success")
      else
        render_ai_edit_failure
      end
    end

    private

    def complete_ai_creation
      owner = Current.user
      ActiveRecord.after_all_transactions_commit do
        ActiveSupport::Notifications.instrument(OnboardingNotices::AI_AGENT_CREATED, user: owner, agent: @user)
      end
      destination = if params[:local_agent_setup] == "1" && OnboardingNotices.local_agent?(@user, owner)
        local_agent_setup_path
      else
        current_user_contacts_path
      end
      redirect_to destination, notice: I18n.t("collavre.users.create_ai.success")
    end

    def new_ai_user_attributes
      {
        name: params[:name],
        email: "#{params[:ai_id].to_s.strip.downcase}@ai.local",
        password: SecureRandom.hex(36),
        system_prompt: params[:system_prompt],
        tools: Array(params[:tools]).compact_blank,
        searchable: ActiveModel::Type::Boolean.new.cast(params.fetch(:searchable, false)),
        email_verified_at: Time.current,
        created_by_id: Current.user.id,
        routing_expression: params[:routing_expression]
      }.merge(new_ai_llm_attributes)
    end

    def new_ai_llm_attributes
      {
        llm_vendor: params[:llm_vendor].presence || "google",
        llm_model: params[:llm_model],
        llm_api_key: params[:llm_api_key],
        gateway_url: params[:gateway_url],
        agent_gateway: selected_agent_gateway,
        reasoning_effort: params[:reasoning_effort],
        codex_fast_mode: ActiveModel::Type::Boolean.new.cast(params[:codex_fast_mode]) || false
      }
    end

    def current_user_contacts_path
      user_path(Current.user, tab: "contacts")
    end

    def render_ai_edit_failure
      @available_tools = load_available_tools
      @llm_models = Collavre::LlmModel.suggestions
      @agent_gateways = editable_agent_gateways(@user)
      @return_to = safe_return_to(params[:return_to])
      flash.now[:alert] = @user.errors.full_messages.to_sentence
      render :edit_ai, status: :unprocessable_entity
    end

    # Saving should land back on whatever list opened the form (the admin user
    # list, a profile's contacts tab, the org chart), not a fixed page.
    def update_ai_destination
      safe_return_to(params[:return_to]) || current_user_contacts_path
    end

    def safe_return_to(candidate)
      path = local_path_for(candidate)
      return nil if path.nil? || path.split("?").first == edit_ai_user_path(@user)

      path
    end

    def local_path_for(candidate)
      return nil if candidate.blank?

      uri = URI.parse(candidate)
      return nil if uri.host.present? && uri.host != request.host
      return nil unless uri.path.to_s.start_with?("/") && !uri.path.start_with?("//")

      [ uri.path, uri.query ].compact_blank.join("?")
    rescue URI::InvalidURIError
      nil
    end

    def remember_llm_model(user)
      Collavre::LlmModel.remember!(
        vendor: user.llm_vendor,
        name: user.llm_model,
        creator: Current.user
      )
    end

    # The tool checkboxes only list tools the editor may use. A tool restricted
    # to the agent itself (e.g. Kollavy's source tools) is invisible to the
    # admin editing it, so submitting the form would silently drop it; keep the
    # ones the editor could not have unchecked, and ignore any the editor could
    # not have checked.
    def preserve_hidden_tools(ai_params)
      return unless ai_params.key?(:tools)

      editable = load_available_tools.pluck(:name).to_set
      return ai_params.delete(:tools) if editable.empty?
      hidden = Collavre::McpToolRegistry.permission_hidden_names(Array(@user.tools), Current.user)
      submitted = Array(ai_params[:tools]).compact_blank.select { |name| editable.include?(name) }
      ai_params[:tools] = submitted | hidden
    end

    def load_available_tools
      system_names = Collavre::McpToolRegistry.system_names
      Collavre::McpService.available_tools(Current.user).map do |tool|
        text = Collavre::ToolDescription.for(tool[:name], tool[:description])
        {
          name: tool[:name],
          description: text[:summary],
          details: text[:details],
          parameters: tool[:params],
          custom: !system_names.include?(tool[:name])
        }
      end
    end

    def assign_ai_gateway(ai_params)
      effective_vendor = (ai_params[:llm_vendor].presence || @user.llm_vendor).to_s.strip.downcase
      if effective_vendor == "cli_proxy" && ai_params.key?(:agent_gateway_id)
        gateways = gateway_owner_for(@user).owned_agent_gateways
        gateway = if ai_params[:agent_gateway_id].to_s == @user.agent_gateway_id.to_s
          gateways.find_by(id: ai_params[:agent_gateway_id])
        else
          gateways.active.find_by(id: ai_params[:agent_gateway_id])
        end
        ai_params[:agent_gateway_id] = gateway&.id
      elsif effective_vendor != "cli_proxy"
        # Keep the registered manifest reachable so retained workspaces can sync Fast off.
        # The sync job detaches it after cleanup; ignore the hidden gateway field here.
        ai_params.delete(:agent_gateway_id)
      end
    end

    def selected_agent_gateway
      return unless params[:llm_vendor].to_s.strip.downcase == "cli_proxy"

      Current.user.owned_agent_gateways.active.find_by(id: params[:agent_gateway_id])
    end

    def gateway_owner_for(agent)
      agent.creator || Current.user
    end

    def editable_agent_gateways(agent)
      gateways = gateway_owner_for(agent).owned_agent_gateways
      selected_gateway = gateways.find_by(id: agent.agent_gateway_id)
      (chat_capable_agent_gateways(gateway_owner_for(agent)) + [ selected_gateway ]).compact.uniq.sort_by(&:name)
    end

    def chat_capable_agent_gateways(owner)
      owner.owned_agent_gateways.active.order(:name).select(&:chat_capable?)
    end

    def set_user_for_ai_actions
      @user = Collavre::User.find(params[:id])
    end

    def verify_ai_user
      unless @user.ai_user?
        redirect_to user_path(@user), alert: I18n.t("collavre.users.edit_ai.not_an_ai")
      end
    end

    def verify_ai_user_authorization
      allowed = ai_profile_editable?

      unless allowed
        fallback = user_path(Current.user, tab: "contacts")
        redirect_back fallback_location: fallback, alert: I18n.t("collavre.users.destroy.not_authorized")
      end
    end

    def share_ai_agent_to_creative(user, creative_id)
      return if creative_id.blank?

      creative = Collavre::Creative.find_by(id: creative_id)
      return unless creative&.has_permission?(Current.user, :admin)

      Collavre::CreativeShare.find_or_create_by!(
        creative: creative,
        user: user
      ) do |share|
        share.shared_by = Current.user
        share.permission = :feedback
      end
    end
  end
end
