require "test_helper"
require_relative "../support/gateway_tunnel_test_helper"

class AgentGatewaysControllerTest < ActionDispatch::IntegrationTest
  include GatewayTunnelTestHelper

  FakeProxyClient = Struct.new(:result, :error, keyword_init: true) do
    def engines
      raise error if error

      result
    end
  end

  setup do
    @owner = users(:two)
    @other = users(:three)
    @gateway = Collavre::AgentGateway.create!(
      owner: @owner,
      name: "My proxy",
      base_url: "https://proxy.example.com",
      admin_key: "admin",
      completion_key: "completion"
    )
  end

  test "owner manages gateways from user settings" do
    sign_in_as(@owner, password: "password")

    get collavre.agent_gateways_path
    assert_response :success
    assert_includes response.body, "My proxy"

    post collavre.agent_gateways_path, params: {
      agent_gateway: {
        name: "Second proxy",
        base_url: "https://second.example.com",
        admin_key: "admin-2",
        completion_key: "completion-2",
        identity_secret: "s" * 32,
        workspace_mode: "per_user",
        tenant_id: "collavre",
        active: "1"
      }
    }
    assert_redirected_to collavre.agent_gateways_path
    assert @owner.owned_agent_gateways.exists?(name: "Second proxy")
  end

  test "owner can create a gateway without a completion key" do
    sign_in_as(@owner, password: "password")

    post collavre.agent_gateways_path, params: {
      agent_gateway: {
        name: "Provisioning-only proxy",
        base_url: "https://provisioning.example.com",
        admin_key: "admin-2",
        completion_key: "",
        tenant_id: "collavre",
        workspace_mode: "shared",
        active: "1"
      }
    }

    assert_redirected_to collavre.agent_gateways_path
    assert_predicate @owner.owned_agent_gateways.find_by!(name: "Provisioning-only proxy").completion_key, :blank?
  end

  test "gateway form explains the owner-specific endpoint policy" do
    sign_in_as(@owner, password: "password")
    get collavre.new_agent_gateway_path
    assert_response :success
    assert_includes response.body, I18n.t("collavre.agent_gateways.base_url_help")
    assert_includes response.body, I18n.t("collavre.agent_gateways.completion_key_help")
    assert_select "input[name='agent_gateway[completion_key]'][required]", count: 0

    sign_out
    sign_in_as(users(:one), password: "password")
    get collavre.new_agent_gateway_path
    assert_response :success
    assert_includes response.body, I18n.t("collavre.agent_gateways.base_url_help_admin")
  end

  test "user cannot edit another user's gateway" do
    sign_in_as(@other, password: "password")
    get collavre.edit_agent_gateway_path(@gateway)
    assert_response :not_found
  end

  test "blank secret fields retain encrypted values on update" do
    sign_in_as(@owner, password: "password")
    patch collavre.agent_gateway_path(@gateway), params: {
      agent_gateway: {
        name: "Renamed",
        base_url: @gateway.base_url,
        admin_key: "",
        completion_key: "",
        identity_secret: "",
        tenant_id: "collavre",
        workspace_mode: "shared",
        active: "1"
      }
    }

    assert_redirected_to collavre.agent_gateways_path
    assert_equal "admin", @gateway.reload.admin_key
    assert_equal "completion", @gateway.completion_key
  end

  test "owner can explicitly clear an unassigned gateway completion key" do
    sign_in_as(@owner, password: "password")

    patch collavre.agent_gateway_path(@gateway), params: {
      agent_gateway: {
        name: @gateway.name,
        base_url: @gateway.base_url,
        admin_key: "",
        completion_key: "",
        clear_completion_key: "1",
        identity_secret: "",
        tenant_id: @gateway.tenant_id,
        workspace_mode: @gateway.workspace_mode,
        active: "1"
      }
    }

    assert_redirected_to collavre.agent_gateways_path
    assert_nil @gateway.reload.completion_key
  end

  test "gateway edit form offers to clear an existing completion key" do
    sign_in_as(@owner, password: "password")

    get collavre.edit_agent_gateway_path(@gateway)

    assert_response :success
    assert_select "input[type='checkbox'][name='agent_gateway[clear_completion_key]'][value='1']"
    assert_select "label[for='agent_gateway_clear_completion_key']", I18n.t("collavre.agent_gateways.clear_completion_key_label")
  end

  test "gateway edit preserves completion key removal intent after validation failure" do
    sign_in_as(@owner, password: "password")
    @gateway.update!(completion_key: "stored-completion-secret")

    patch collavre.agent_gateway_path(@gateway), params: {
      agent_gateway: {
        name: "",
        base_url: @gateway.base_url,
        admin_key: "",
        completion_key: "",
        clear_completion_key: "1",
        identity_secret: "",
        tenant_id: @gateway.tenant_id,
        workspace_mode: @gateway.workspace_mode,
        active: "1"
      }
    }

    assert_response :unprocessable_entity
    assert_select "input[type='checkbox'][name='agent_gateway[clear_completion_key]'][checked='checked']"
    assert_equal "stored-completion-secret", @gateway.reload.completion_key
    assert_not_includes response.body, "stored-completion-secret"
  end

  test "owner cannot retarget a desktop-managed gateway from settings" do
    desktop_gateway = Collavre::AgentGateway.create!(
      owner: @owner,
      name: "Desktop proxy",
      base_url: "http://127.0.0.1:34567",
      admin_key: "desktop-admin",
      completion_key: "desktop-completion",
      identity_secret: "d" * 32,
      desktop_managed: true
    )
    sign_in_as(@owner, password: "password")

    patch collavre.agent_gateway_path(desktop_gateway), params: {
      agent_gateway: {
        name: desktop_gateway.name,
        base_url: "http://127.0.0.1:45678",
        admin_key: "",
        completion_key: "",
        identity_secret: "",
        tenant_id: desktop_gateway.tenant_id,
        workspace_mode: desktop_gateway.workspace_mode,
        active: "1"
      }
    }

    assert_response :unprocessable_entity
    assert_equal "http://127.0.0.1:34567", desktop_gateway.reload.base_url
  end

  test "owner cannot replace desktop-managed credentials from settings" do
    desktop_gateway = Collavre::AgentGateway.create!(
      owner: @owner,
      name: "Desktop proxy",
      base_url: "http://127.0.0.1:34567",
      admin_key: "desktop-admin",
      completion_key: "desktop-completion",
      identity_secret: "d" * 32,
      desktop_managed: true
    )
    sign_in_as(@owner, password: "password")

    patch collavre.agent_gateway_path(desktop_gateway), params: {
      agent_gateway: {
        name: desktop_gateway.name,
        base_url: desktop_gateway.base_url,
        admin_key: "replacement-admin",
        completion_key: "replacement-completion",
        identity_secret: "r" * 32,
        tenant_id: desktop_gateway.tenant_id,
        workspace_mode: desktop_gateway.workspace_mode,
        active: "1"
      }
    }

    assert_response :unprocessable_entity
    desktop_gateway.reload
    assert_equal "desktop-admin", desktop_gateway.admin_key
    assert_equal "desktop-completion", desktop_gateway.completion_key
    assert_equal "d" * 32, desktop_gateway.identity_secret
  end

  test "owner cannot switch a desktop-managed gateway to per-user mode from settings" do
    desktop_gateway = Collavre::AgentGateway.create!(
      owner: @owner,
      name: "Desktop proxy",
      base_url: "http://127.0.0.1:34567",
      admin_key: "desktop-admin",
      completion_key: "desktop-completion",
      identity_secret: "d" * 32,
      desktop_managed: true
    )
    sign_in_as(@owner, password: "password")

    patch collavre.agent_gateway_path(desktop_gateway), params: {
      agent_gateway: {
        name: desktop_gateway.name,
        base_url: desktop_gateway.base_url,
        admin_key: "",
        completion_key: "",
        identity_secret: "",
        tenant_id: desktop_gateway.tenant_id,
        workspace_mode: "per_user",
        active: "1"
      }
    }

    assert_response :unprocessable_entity
    assert_predicate desktop_gateway.reload, :shared?
  end

  test "connection check uses completion key as mapped user key" do
    sign_in_as(@owner, password: "password")
    arguments = []
    client = FakeProxyClient.new(result: { "data" => [ { "engine" => "codex" } ] })

    Collavre::CliProxy::Client.stub(:new, ->(**kwargs) { arguments << kwargs; client }) do
      post collavre.check_agent_gateway_path(@gateway)
    end

    assert_response :success
    assert_equal true, response.parsed_body.fetch("identity_verified")
    assert_equal "completion_key", response.parsed_body.fetch("identity")
    assert_equal [ "codex" ], response.parsed_body.fetch("engines")
    assert_equal "completion", arguments.fetch(0).fetch(:user_key)
    assert_nil arguments.fetch(0)[:workspace]
  end

  test "connection check retries user identity error with an existing shared workspace" do
    workspace = create_shared_workspace
    sign_in_as(@owner, password: "password")
    arguments = []
    clients = [
      FakeProxyClient.new(
        error: Collavre::CliProxy::Client::Error.new(
          "A mapped user API key or valid signed user identity is required",
          code: "user_identity_required"
        )
      ),
      FakeProxyClient.new(result: { "data" => [ { "engine" => "claude" } ] })
    ]

    Collavre::CliProxy::Client.stub(:new, ->(**kwargs) { arguments << kwargs; clients.shift }) do
      post collavre.check_agent_gateway_path(@gateway)
    end

    assert_response :success
    assert_equal "workspace", response.parsed_body.fetch("identity")
    assert_equal [ "claude" ], response.parsed_body.fetch("engines")
    assert_equal "completion", arguments.fetch(0).fetch(:user_key)
    assert_equal workspace, arguments.fetch(1).fetch(:workspace)
    assert_nil arguments.fetch(1)[:user_key]
  end

  test "connection check uses an existing workspace directly when completion key is absent" do
    workspace = create_shared_workspace
    @gateway.update_column(:completion_key, "")
    sign_in_as(@owner, password: "password")
    arguments = []
    client = FakeProxyClient.new(result: { "data" => [ { "engine" => "claude" } ] })

    Collavre::CliProxy::Client.stub(:new, ->(**kwargs) { arguments << kwargs; client }) do
      post collavre.check_agent_gateway_path(@gateway)
    end

    assert_response :success
    assert_equal "workspace", response.parsed_body.fetch("identity")
    assert_equal [ "claude" ], response.parsed_body.fetch("engines")
    assert_equal 1, arguments.size
    assert_equal workspace, arguments.fetch(0).fetch(:workspace)
    assert_nil arguments.fetch(0)[:user_key]
  end

  test "connection check reports unverified identity without a completion key or workspace" do
    @gateway.update_column(:completion_key, "")
    sign_in_as(@owner, password: "password")
    arguments = []
    client = FakeProxyClient.new(result: { "data" => [ { "engine" => "codex" } ] })

    Collavre::CliProxy::Client.stub(:new, ->(**kwargs) { arguments << kwargs; client }) do
      post collavre.check_agent_gateway_path(@gateway)
    end

    assert_response :success
    assert_equal true, response.parsed_body.fetch("ok")
    assert_equal false, response.parsed_body.fetch("identity_verified")
    assert_equal [ "codex" ], response.parsed_body.fetch("engines")
    assert_equal 1, arguments.size
    assert_nil arguments.fetch(0)[:user_key]
    assert_nil arguments.fetch(0)[:workspace]
  end

  test "connection check distinguishes admin success when no identity can be verified" do
    sign_in_as(@owner, password: "password")
    client = FakeProxyClient.new(
      error: Collavre::CliProxy::Client::Error.new(
        "A mapped user API key or valid signed user identity is required",
        code: "user_identity_required"
      )
    )

    Collavre::CliProxy::Client.stub(:new, ->(**) { client }) do
      post collavre.check_agent_gateway_path(@gateway)
    end

    assert_response :success
    assert_equal true, response.parsed_body.fetch("ok")
    assert_equal false, response.parsed_body.fetch("identity_verified")
    assert_equal I18n.t("collavre.agent_gateways.identity_unverified"), response.parsed_body.fetch("warning")
  end

  test "per-user connection check only falls back to the current user's workspace" do
    @gateway.update!(workspace_mode: :per_user, identity_secret: "i" * 32)
    agent = create_agent
    other_workspace = create_workspace(agent: agent, user: @other, suffix: "other")
    owner_workspace = create_workspace(agent: agent, user: @owner, suffix: "owner")
    sign_in_as(@owner, password: "password")
    arguments = []
    clients = [
      FakeProxyClient.new(
        error: Collavre::CliProxy::Client::Error.new("Identity required", code: "user_identity_required")
      ),
      FakeProxyClient.new(result: { "data" => [] })
    ]

    Collavre::CliProxy::Client.stub(:new, ->(**kwargs) { arguments << kwargs; clients.shift }) do
      post collavre.check_agent_gateway_path(@gateway)
    end

    assert_response :success
    assert_equal owner_workspace, arguments.fetch(1).fetch(:workspace)
    assert_not_equal other_workspace, arguments.fetch(1).fetch(:workspace)
  end

  test "gateway cards scope connection feedback and keep management actions" do
    sign_in_as(@owner, password: "password")
    @gateway.update!(active: false)
    get collavre.agent_gateways_path

    assert_select "article.gateway-card", count: 1 do
      assert_select "h2", text: @gateway.name
      assert_select ".gateway-badge", count: 0
      assert_select ".gateway-card__heading .gateway-beacon.is-inactive[data-gateway-beacon-target='beacon'][data-gateway-id='#{@gateway.id}']" do
        assert_select ".gateway-beacon__dot[aria-hidden='true']"
        assert_select ".gateway-beacon__label", text: I18n.t("collavre.agent_gateways.beacon.inactive")
      end
      assert_select ".gateway-actions" do
        assert_select "button[data-action='gateway-check#check']"
        assert_select "[data-gateway-check-target='result'][role='status'][aria-live='polite']"
        assert_select "a[href=?]", collavre.edit_agent_gateway_path(@gateway)
        assert_select "form[action=?] input[name='_method'][value='delete']", collavre.agent_gateway_path(@gateway)
      end
    end
    assert_select "table", count: 0
  end

  test "gateway list shows a connection beacon and wires the poll" do
    sign_in_as(@owner, password: "password")
    get collavre.agent_gateways_path

    assert_select ".gateway-list[data-controller~='gateway-beacon'][data-gateway-beacon-url-value=?]",
                  collavre.agent_gateways_path(format: :json)
    assert_select ".gateway-list[data-gateway-beacon-unknown-label-value=?]", I18n.t("collavre.agent_gateways.beacon.unknown")
    assert_select ".gateway-beacon.is-unknown:not([title])", text: I18n.t("collavre.agent_gateways.beacon.unknown")

    @gateway.update_columns(health_status: 1, health_checked_at: Time.current)
    get collavre.agent_gateways_path
    assert_select ".gateway-beacon.is-online:not([title])", text: I18n.t("collavre.agent_gateways.beacon.online")
  end

  test "an offline beacon explains itself in a tooltip" do
    sign_in_as(@owner, password: "password")
    @gateway.update_columns(health_status: 4, health_checked_at: 1.minute.ago, health_error: "connection timed out")
    get collavre.agent_gateways_path

    assert_select ".gateway-beacon.is-offline", text: I18n.t("collavre.agent_gateways.beacon.offline") do |beacons|
      assert_equal "connection timed out · #{I18n.t('collavre.agent_gateways.beacon.checked_ago', time: '1 minute')}",
                   beacons.first["title"]
    end

    @gateway.update_columns(health_error: nil)
    get collavre.agent_gateways_path
    assert_select ".gateway-beacon.is-offline[title=?]", I18n.t("collavre.agent_gateways.beacon.checked_ago", time: "1 minute")
  end

  test "a dropped tunnel is offline and the tunnel line carries the reason" do
    sign_in_as(@owner, password: "password")
    reverse = create_reverse_gateway(owner: @owner)
    reverse.update_columns(tunnel_last_seen_at: 10.minutes.ago)
    get collavre.agent_gateways_path

    assert_select ".gateway-beacon.is-offline[data-gateway-id='#{reverse.id}']:not([title])"
    assert_select "[data-gateway-beacon-target='tunnelStatus'][data-gateway-id='#{reverse.id}']"
  end

  test "the list poll returns each owned gateway's beacon" do
    reverse = create_reverse_gateway(owner: @owner, name: "Reverse proxy")
    Collavre::AgentGateway.create!(owner: @other, name: "Theirs", base_url: "https://other.example.com", admin_key: "admin")
    @gateway.update_columns(health_status: 3, health_checked_at: Time.current, health_error: "engines down")
    sign_in_as(@owner, password: "password")

    get collavre.agent_gateways_path(format: :json)

    assert_response :success
    direct, tunneled = response.parsed_body
    assert_equal 2, response.parsed_body.size
    assert_equal({ "id" => @gateway.id, "state" => "offline", "label" => I18n.t("collavre.agent_gateways.beacon.offline"),
                   "tunnel_status" => nil },
                 direct.except("detail"))
    assert_match(/\Aengines down · /, direct["detail"])
    assert_equal [ reverse.id, "online", nil ], tunneled.values_at("id", "state", "detail")
    assert_match "office-1", tunneled["tunnel_status"]
  end

  test "beacon labels are translated in every supported locale" do
    %i[en ko].each do |locale|
      %w[online offline unknown inactive].each do |state|
        assert I18n.exists?("collavre.agent_gateways.beacon.#{state}", locale, fallback: false)
      end
      assert_includes I18n.t("collavre.agent_gateways.beacon.checked_ago", locale: locale, time: "X"), "X"
    end
  end

  test "gateway empty state offers an add action" do
    sign_in_as(@other, password: "password")
    get collavre.agent_gateways_path

    assert_select ".gateway-list p", text: I18n.t("collavre.agent_gateways.empty")
    assert_select "a.btn-primary[href=?]", collavre.new_agent_gateway_path
  end

  test "gateway form groups settings and never renders stored secrets" do
    sign_in_as(@owner, password: "password")
    get collavre.edit_agent_gateway_path(@gateway)

    assert_select "fieldset.gateway-form__section > legend", count: 3
    assert_select ".gateway-form__mode input[name='agent_gateway[workspace_mode]']", count: Collavre::AgentGateway.workspace_modes.size
    assert_select ".gateway-form__mode input[name='agent_gateway[connection_mode]']", count: Collavre::AgentGateway.connection_modes.size
    assert_select ".gateway-actions input[type='submit'].btn-primary"
    %w[admin_key completion_key identity_secret].each do |key|
      assert_select "input[name='agent_gateway[#{key}]']" do |inputs|
        assert inputs.all? { |input| input["value"].blank? }
      end
    end
  end

  test "creating a reverse gateway shows a one-time registration token" do
    sign_in_as(@owner, password: "password")

    post collavre.agent_gateways_path, params: {
      agent_gateway: { name: "Office", connection_mode: "reverse", base_url: "", admin_key: "admin", tenant_id: "collavre" }
    }

    assert_response :success
    gateway = @owner.owned_agent_gateways.find_by!(name: "Office")
    token = css_select("[data-testid='registration-token']").text
    assert token.start_with?("cgr_")
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_includes response.body, "COLLAVRE_REGISTRATION_TOKEN=#{token}"
    assert_equal gateway, Collavre::AgentGateway.register_tunnel(token, name: nil, version: nil)&.first
  end

  test "a reverse gateway can be created with blank keys" do
    sign_in_as(@owner, password: "password")
    get collavre.new_agent_gateway_path
    assert_select "input[name='agent_gateway[admin_key]'][required]", count: 0
    assert_select ".gateway-form__reverse-only", text: I18n.t("collavre.agent_gateways.tunnel.generated_secrets_help")

    post collavre.agent_gateways_path, params: {
      agent_gateway: { name: "Blank keys", connection_mode: "reverse", admin_key: "", completion_key: "",
                       identity_secret: "", tenant_id: "collavre" }
    }

    assert_response :success
    gateway = @owner.owned_agent_gateways.find_by!(name: "Blank keys")
    assert gateway.slice(:admin_key, :completion_key, :identity_secret).values.all?(&:present?)
    assert_not_includes response.body, gateway.admin_key
  end

  test "clearing a reverse gateway's completion key rotates it" do
    sign_in_as(@owner, password: "password")
    gateway = create_reverse_gateway(owner: @owner, connected: false)

    patch collavre.agent_gateway_path(gateway), params: {
      agent_gateway: { name: gateway.name, connection_mode: "reverse", admin_key: "", completion_key: "",
                       clear_completion_key: "1", identity_secret: "", tenant_id: gateway.tenant_id }
    }

    assert_redirected_to collavre.agent_gateways_path
    assert_equal "admin", gateway.reload.admin_key
    assert_predicate gateway.completion_key, :present?
    assert_not_equal "completion", gateway.completion_key
  end

  test "owners reissue tokens and revoke credentials for reverse gateways only" do
    sign_in_as(@owner, password: "password")
    gateway = create_reverse_gateway(owner: @owner)

    post collavre.registration_token_agent_gateway_path(gateway)
    assert_response :success
    assert_predicate gateway.reload, :tunnel_registration_pending?
    assert_predicate gateway, :tunnel_registered?, "reissuing keeps the connected proxy"

    post collavre.revoke_tunnel_agent_gateway_path(gateway)
    assert_redirected_to collavre.agent_gateways_path
    assert_not gateway.reload.tunnel_registered?
    assert_not gateway.tunnel_registration_pending?

    post collavre.registration_token_agent_gateway_path(@gateway)
    assert_redirected_to collavre.agent_gateways_path
    assert_equal I18n.t("collavre.agent_gateways.tunnel.direct_only"), flash[:alert]

    sign_out
    sign_in_as(@other, password: "password")
    post collavre.revoke_tunnel_agent_gateway_path(gateway)
    assert_response :not_found
  end

  test "Turbo form posts receive the one-time token as a stream" do
    sign_in_as(@owner, password: "password")
    gateway = create_reverse_gateway(owner: @owner)

    post collavre.registration_token_agent_gateway_path(gateway), as: :turbo_stream

    assert_response :success
    assert_equal "text/vnd.turbo-stream.html", response.media_type
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_select "turbo-stream[action='replace'][targets='.gateway-settings'] template [data-testid='registration-token']",
                  text: /\Acgr_/
    assert_select "template section[data-turbo-temporary] [data-testid='registration-token']"
  end

  test "the gateway list shows each reverse gateway's tunnel state" do
    sign_in_as(@owner, password: "password")
    connected = create_reverse_gateway(owner: @owner, name: "Connected")
    stale = create_reverse_gateway(owner: @owner, name: "Stale")
    stale.update_columns(tunnel_last_seen_at: 2.hours.ago)
    never = create_reverse_gateway(owner: @owner, name: "Never seen")
    never.update_columns(tunnel_last_seen_at: nil)
    pending = create_reverse_gateway(owner: @owner, name: "Pending", connected: false)
    pending.issue_tunnel_registration_token!
    create_reverse_gateway(owner: @owner, name: "Unregistered", connected: false)

    get collavre.agent_gateways_path

    assert_response :success
    body = response.body
    assert_includes body, I18n.t("collavre.agent_gateways.tunnel.status.connected", client: "office-1", time: "less than a minute")
    assert_includes body, I18n.t("collavre.agent_gateways.tunnel.status.disconnected", time: "about 2 hours")
    assert_includes body, I18n.t("collavre.agent_gateways.tunnel.status.disconnected", time: "-")
    assert_includes body, I18n.t("collavre.agent_gateways.tunnel.status.awaiting_registration")
    assert_includes body, I18n.t("collavre.agent_gateways.tunnel.status.unregistered")
    assert_select "form[action=?]", collavre.revoke_tunnel_agent_gateway_path(connected)
    assert_select "form[action=?]", collavre.registration_token_agent_gateway_path(connected)
  end

  private

  def create_shared_workspace
    agent = create_agent
    create_workspace(agent: agent, user: nil, suffix: "shared")
  end

  def create_agent
    Collavre::User.create!(
      name: "Gateway check agent",
      email: "gateway-check-agent-#{SecureRandom.hex(4)}@ai.local",
      password: SecureRandom.hex(24),
      system_prompt: "Help",
      llm_vendor: "cli_proxy",
      llm_model: "paperclip/codex_local",
      created_by_id: @owner.id,
      agent_gateway: @gateway
    )
  end

  def create_workspace(agent:, user:, suffix:)
    Collavre::AgentWorkspace.create!(
      agent: agent,
      user: user,
      agent_gateway: @gateway,
      proxy_credential_id: "agent-#{agent.id}-#{suffix}",
      proxy_workspace_id: "agent-#{agent.id}-#{suffix}",
      manifest_token: SecureRandom.urlsafe_base64(32),
      callback_token: SecureRandom.hex(32)
    )
  end
end
