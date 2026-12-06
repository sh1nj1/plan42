require "test_helper"

class UsersControllerTest < ActionDispatch::IntegrationTest
  setup do
    @admin = users(:one)
    @regular_user = users(:two)
  end

  test "non admin cannot access user index" do
    sign_in_as(@regular_user, password: "password")

    get collavre.users_path
    get collavre.users_path
    assert_response :not_found
  end

  test "system admin can access user index" do
    sign_in_as(@admin, password: "password")

    get collavre.users_path
    assert_response :success
    assert_includes response.body, @regular_user.email
  end

  test "non admin cannot grant system admin" do
    sign_in_as(@regular_user, password: "password")

    patch collavre.grant_system_admin_user_path(@regular_user)

    patch collavre.grant_system_admin_user_path(@regular_user)

    assert_response :not_found
    assert_not @regular_user.reload.system_admin?
  end

  test "non admin cannot revoke system admin" do
    sign_in_as(@regular_user, password: "password")

    patch collavre.revoke_system_admin_user_path(@admin)

    patch collavre.revoke_system_admin_user_path(@admin)

    assert_response :not_found
    assert @admin.reload.system_admin?
  end

  test "system admin can grant system admin" do
    sign_in_as(@admin, password: "password")

    refute @regular_user.system_admin?

    patch collavre.grant_system_admin_user_path(@regular_user)

    assert_redirected_to collavre.users_path
    follow_redirect!
    assert_equal I18n.t("collavre.users.system_admin.granted"), flash[:notice]
    assert @regular_user.reload.system_admin?
  end

  test "system admin can revoke system admin" do
    sign_in_as(@admin, password: "password")

    @regular_user.update!(system_admin: true)

    patch collavre.revoke_system_admin_user_path(@regular_user)

    assert_redirected_to collavre.users_path
    follow_redirect!
    assert_equal I18n.t("collavre.users.system_admin.revoked"), flash[:notice]
    refute @regular_user.reload.system_admin?
  end

  test "system admin row actions preserve and clamp the user page" do
    sign_in_as(@admin, password: "password")
    (20 - User.count).times do |index|
      User.create!(email: "page-filler-#{index}@example.com", password: "password", name: "Page Filler #{index}")
    end
    target = User.create!(email: "page-target@example.com", password: "password", name: "Page Target")
    final_target = User.create!(email: "final-page-target@example.com", password: "password", name: "Final Page Target")
    page_two = collavre.users_path(page: 2)

    patch collavre.grant_system_admin_user_path(target, page: 2)
    assert_redirected_to page_two
    patch collavre.revoke_system_admin_user_path(target, page: 2)
    assert_redirected_to page_two
    patch collavre.lock_user_path(target, page: 2)
    assert_redirected_to page_two
    patch collavre.unlock_user_path(target, page: 2)
    assert_redirected_to page_two

    delete collavre.user_path(target, page: 2)
    assert_redirected_to page_two
    delete collavre.user_path(final_target, page: 2)
    assert_redirected_to collavre.users_path
  end

  test "system admin cannot delete themselves" do
    sign_in_as(@admin, password: "password")

    assert_no_difference("User.count") do
      delete collavre.user_path(@admin)
    end

    assert_redirected_to collavre.users_path
    follow_redirect!
    assert_equal I18n.t("collavre.users.destroy.cannot_delete_self"), flash[:alert]
  end

  test "system admin can delete a user and all associated data" do
    sign_in_as(@admin, password: "password")

    user_to_delete = @regular_user
    creative = Creative.create!(user: user_to_delete, description: "Test creative")
    comment = Comment.create!(creative: creative, user: user_to_delete, content: "Test comment")
    pointer = CommentReadPointer.create!(user: user_to_delete, creative: creative, last_read_comment: comment)
    expanded_state = UserCreativePreference.create!(user: user_to_delete, creative: creative, expanded_status: { creative.id => true })
    share = CreativeShare.create!(creative: creative, user: user_to_delete, permission: :read)
    calendar_event = CalendarEvent.create!(
      user: user_to_delete,
      creative: creative,
      google_event_id: "evt-123",
      start_time: Time.current,
      end_time: 1.hour.from_now
    )
    device = Device.create!(
      user: user_to_delete,
      client_id: "client-#{SecureRandom.uuid}",
      device_type: :web,
      fcm_token: "fcm-#{SecureRandom.uuid}"
    )
    email = Email.create!(user: user_to_delete, email: user_to_delete.email, subject: "Test", event: :invitation)

    invitation = Invitation.create!(inviter: user_to_delete, creative: creative, permission: :read)
    plan_creative = Creative.create!(user: user_to_delete, description: "Sample Plan")
    plan = Plan.create!(owner: user_to_delete, creative: plan_creative, target_date: Date.current)
    tag = Tag.create!(label: plan, creative_id: creative.id)
    session = user_to_delete.sessions.create!(user_agent: "TestAgent", ip_address: "127.0.0.1")

    delete_called = false
    fake_calendar_service = Object.new
    fake_calendar_service.define_singleton_method(:delete_event) do |event_id|
      delete_called = true if event_id == "evt-123"
      true
    end

    Collavre::GoogleCalendarService.stub :new, ->(**_) { fake_calendar_service } do
      assert_difference("User.count", -1) do
        delete collavre.user_path(user_to_delete)
      end
    end

    assert delete_called, "Expected delete_event to be called"

    assert_redirected_to collavre.users_path
    follow_redirect!
    assert_equal I18n.t("collavre.users.destroy.success"), flash[:notice]

    refute User.exists?(user_to_delete.id)
    refute Creative.exists?(creative.id)
    refute Comment.exists?(comment.id)
    refute CommentReadPointer.exists?(pointer.id)
    refute UserCreativePreference.exists?(expanded_state.id)
    refute CreativeShare.exists?(share.id)
    refute CalendarEvent.exists?(calendar_event.id)
    refute Device.exists?(device.id)
    refute Email.exists?(email.id)
    refute Invitation.exists?(invitation.id)
    refute Plan.exists?(plan.id)
    refute Tag.exists?(tag.id)
    refute Session.exists?(session.id)
  end

  test "ai user creator can delete their ai user without being admin" do
    sign_in_as(@regular_user, password: "password")

    ai_user = User.create!(
      name: "MyBot",
      email: "mybot@ai.local",
      password: "password",
      llm_vendor: "google",
      llm_model: "gemini-3-flash-preview",
      system_prompt: "You are a bot.",
      created_by_id: @regular_user.id,
      email_verified_at: Time.current
    )

    assert_difference("User.count", -1) do
      delete collavre.user_path(ai_user)
    end

    assert_redirected_to collavre.user_path(@regular_user, tab: "contacts")
    follow_redirect!
    assert_equal I18n.t("collavre.users.destroy.success"), flash[:notice]
  end

  test "non creator non admin cannot delete ai user" do
    sign_in_as(@regular_user, password: "password")

    creator = User.create!(
      email: "creator@example.com",
      password: "password",
      password_confirmation: "password",
      name: "Creator"
    )

    ai_user = User.create!(
      name: "MyBot",
      email: "mybot2@ai.local",
      password: "password",
      llm_vendor: "google",
      llm_model: "gemini-3-flash-preview",
      system_prompt: "You are a bot.",
      created_by_id: creator.id,
      email_verified_at: Time.current
    )

    assert_no_difference("User.count") do
      delete collavre.user_path(ai_user)
    end

    assert_redirected_to collavre.user_path(@regular_user, tab: "contacts")
    follow_redirect!
    assert_equal I18n.t("collavre.users.destroy.not_authorized"), flash[:alert]
  end

  test "destroying user with hierarchical creatives succeeds (closure_tree leaf-first)" do
    sign_in_as(@admin, password: "password")

    target_user = User.create!(
      name: "DeleteMe",
      email: "deleteme@example.com",
      password: "password",
      email_verified_at: Time.current
    )
    ai_agent = User.create!(
      name: "AgentToDelete",
      email: "agent-delete@ai.local",
      password: "password",
      llm_vendor: "google",
      llm_model: "gemini-3-flash-preview",
      system_prompt: "Bot",
      created_by_id: target_user.id,
      email_verified_at: Time.current
    )

    root = Creative.create!(user: target_user, description: "Root")
    child = Creative.create!(user: target_user, description: "Child", parent: root)
    grandchild = Creative.create!(user: target_user, description: "Grandchild", parent: child)
    root2 = Creative.create!(user: target_user, description: "Root2")
    _linked = Creative.create!(user: target_user, parent: root2, origin_id: child.id)

    assert_difference("User.count", -2) do
      delete collavre.user_path(ai_agent)
      delete collavre.user_path(target_user)
    end

    assert_equal 0, Creative.where(user_id: target_user.id).count
  end

  test "unassigned AI agents appear in org chart, regular users do not" do
    sign_in_as(@admin, password: "password")

    # Create an unassigned AI agent owned by admin
    ai_agent = User.create!(
      name: "UnassignedBot",
      email: "unassigned-bot@ai.local",
      password: "password",
      llm_vendor: "google",
      llm_model: "gemini-3-flash-preview",
      system_prompt: "You are a bot.",
      created_by_id: @admin.id,
      email_verified_at: Time.current
    )

    # Create a regular unassigned contact (should NOT appear)
    regular_user = User.create!(
      email: "regular-unassigned@example.com",
      password: "password",
      password_confirmation: "password",
      name: "Regular Unassigned"
    )
    Collavre::Contact.ensure(user: @admin, contact_user: regular_user)

    get collavre.user_path(@admin, tab: "contacts", contacts_view: "org_chart")
    assert_response :success

    assert_includes response.body, ai_agent.email,
                    "Admin should see unassigned AI agent in org chart"
    assert_includes response.body, ai_agent.name,
                    "Admin should see unassigned AI agent's name in org chart"
    refute_includes response.body, regular_user.email,
                    "Regular unassigned contact should NOT appear in org chart"
  end

  test "keep agent search excludes humans and agents without feedback before limiting" do
    sign_in_as(@regular_user, password: "password")
    creative = Creative.create!(user: @regular_user, description: "Keep search")
    agents = %w[Denied Readonly Eligible].map do |name|
      User.create!(email: "keep-#{name.downcase}@example.com", name: "Keep #{name}",
                   password: "password", llm_vendor: "openai", searchable: true)
    end
    denied, readonly, eligible = agents
    CreativeShare.create!(creative: creative, user: readonly, permission: :read)
    CreativeShare.create!(creative: creative, user: eligible, permission: :feedback)
    @admin.update!(name: "Keep Human", searchable: true)
    CreativeShare.create!(creative: creative, user: @admin, permission: :feedback)

    get collavre.search_users_path, params: { q: "Keep", creative_id: creative.id, scope: "keep_agents", limit: 1 }
    assert_response :success
    assert_equal [ eligible.id ], response.parsed_body.map { |u| u["id"] }

    get collavre.search_users_path, params: { q: "Keep", creative_id: creative.id }
    assert_response :success
    assert_includes response.parsed_body.map { |u| u["id"] }, denied.id
    assert_includes response.parsed_body.map { |u| u["id"] }, @admin.id
  end

  test "keep picker excludes ambiguous and unparseable names before limiting" do
    sign_in_as(@regular_user, password: "password")
    creative = Creative.create!(user: @regular_user, description: "Keep identity")
    names = [ "Keep Duplicate", "keep duplicate", "Keep Colon:Agent", "Keep Valid Agent" ]
    agents = names.each_with_index.map do |name, index|
      agent = User.create!(email: "keep-identity-#{index}@example.com", name: name,
                           password: "password", llm_vendor: "openai", searchable: true)
      CreativeShare.create!(creative: creative, user: agent, permission: :feedback)
      agent
    end

    get collavre.search_users_path, params: { q: "Keep", creative_id: creative.id, scope: "keep_agents", limit: 1 }
    assert_response :success
    assert_equal [ agents.last.id ], response.parsed_body.map { |u| u["id"] }

    get collavre.search_users_path, params: { q: "Keep", creative_id: creative.id }
    assert_includes response.parsed_body.map { |u| u["id"] }, agents.first.id
    assert_includes response.parsed_body.map { |u| u["id"] }, agents[2].id
  end

  test "keep agent eligibility is filtered in SQL before the result limit" do
    creative = Creative.create!(user: @regular_user, description: "SQL picker")
    agent = users(:ai_bot)
    CreativeShare.create!(creative: creative, user: agent, permission: :feedback)
    scope = Collavre::Creatives::KeepAgentScope.new(creative)
    queries = []
    capture = ->(*args) { queries << args.last[:sql] if args.last[:sql].match?(/SELECT/i) }
    result = nil
    ActiveRecord::Base.uncached do
      ActiveSupport::Notifications.subscribed(capture, "sql.active_record") do
        result = scope.apply(User.ai_agents).limit(1).pluck(:id)
      end
    end
    assert_equal [ agent.id ], result
    assert_equal 2, queries.size
    assert_match(/LIMIT/, queries.last)
    assert_match(/IN \(SELECT/, queries.last)

    creative.update!(user: agent)
    CreativeSharesCache.where(creative: creative, user: agent).update_all(permission: :no_access)
    assert_includes Collavre::Creatives::KeepAgentScope.new(creative).apply(User.ai_agents).pluck(:id), agent.id
  end

  test "keep agent search honors inherited linked public and denied permissions" do
    sign_in_as(@regular_user, password: "password")
    origin = Creative.create!(user: @regular_user, description: "Origin")
    child = Creative.create!(user: @regular_user, parent: origin, description: "Child")
    linked = Creative.create!(user: @regular_user, origin: child)
    agent = User.create!(email: "keep-private@example.com", name: "Keep Private",
                         password: "password", llm_vendor: "openai", searchable: false)
    CreativeShare.create!(creative: origin, user: agent, permission: :feedback)

    get collavre.search_users_path, params: { q: "Keep Private", creative_id: linked.id, scope: "keep_agents" }
    assert_response :success
    assert_equal [ agent.id ], response.parsed_body.map { |u| u["id"] }

    public_creative = Creative.create!(user: @regular_user, description: "Public")
    CreativeShare.create!(creative: public_creative, permission: :feedback)
    agent.update!(searchable: true)
    get collavre.search_users_path, params: { q: "Keep Private", creative_id: public_creative.id, scope: "keep_agents" }
    assert_equal [ agent.id ], response.parsed_body.map { |u| u["id"] }

    CreativeShare.create!(creative: public_creative, user: agent, permission: :no_access)
    get collavre.search_users_path, params: { q: "Keep Private", creative_id: public_creative.id, scope: "keep_agents" }
    assert_empty response.parsed_body
  end

  test "keep agent search requires a readable creative context" do
    sign_in_as(@regular_user, password: "password")
    get collavre.search_users_path, params: { q: "Keep", scope: "keep_agents" }
    assert_response :success
    assert_empty response.parsed_body

    get collavre.search_users_path, params: { q: "Keep", creative_id: -1, scope: "keep_agents" }
    assert_response :success
    assert_empty response.parsed_body

    creative = Creative.create!(user: @admin, description: "Private")
    get collavre.search_users_path, params: { q: "Keep", creative_id: creative.id, scope: "keep_agents" }
    assert_response :forbidden
  end

  test "mention search includes feedback permitted users even if not searchable" do
    sign_in_as(@regular_user, password: "password")

    creative = Creative.create!(user: @regular_user, description: "Searchable creative")
    permitted = User.create!(
      email: "feedback@example.com",
      password: "password",
      password_confirmation: "password",
      name: "Feedback User",
      searchable: false
    )
    impostor = User.create!(
      email: "feedback-impostor@example.com",
      password: "password",
      password_confirmation: "password",
      name: "Feedback Impostor",
      searchable: false
    )
    CreativeShare.create!(creative: creative, user: permitted, permission: :feedback)

    get collavre.search_users_path, params: { q: "feedback", creative_id: creative.id }
    assert_response :success
    results = JSON.parse(response.body)

    emails = results.map { |u| u["email"] }
    assert_includes emails, permitted.email
    refute_includes emails, impostor.email
  end

  test "empty mention search includes eligible users beyond the name search limit" do
    sign_in_as(@regular_user, password: "password")
    creative = Creative.create!(user: @regular_user, description: "Mention list")
    permitted = 51.times.map do |index|
      user = User.create!(email: "mention-#{index}@example.com", name: "Mention #{index}",
                          password: "password", searchable: false)
      CreativeShare.create!(creative: creative, user: user, permission: :feedback)
      user.id
    end
    hidden = User.create!(email: "mention-hidden@example.com", name: "Hidden", password: "password", searchable: false)
    CreativeShare.create!(creative: creative, user: hidden, permission: :read)

    get collavre.search_users_path, params: { q: "", creative_id: creative.id }
    assert_response :success
    ids = response.parsed_body.pluck("id")
    assert_empty permitted - ids
    assert_includes ids, @regular_user.id
    refute_includes ids, hidden.id

    get collavre.search_users_path, params: { q: "Mention", creative_id: creative.id, limit: 10 }
    assert_equal 10, response.parsed_body.length
  end

  test "empty mention search caps results at 100 with deterministic ordering and preloaded avatars" do
    sign_in_as(@regular_user, password: "password")
    creative = Creative.create!(user: @regular_user, description: "Bounded mention list")
    101.times do |index|
      User.create!(email: "bounded-#{index}@example.com", name: "Bounded #{index.to_s.rjust(3, '0')}",
                   password: "password", searchable: true)
    end
    avatar_queries = []
    subscriber = lambda do |*, payload|
      avatar_queries << payload[:sql] if payload[:sql].match?(/SELECT.*active_storage_attachments/i)
    end

    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
      get collavre.search_users_path, params: { q: "", creative_id: creative.id, limit: 1000 }
    end

    assert_response :success
    assert_equal 100, response.parsed_body.length
    expected_ids = User.mentionable_for(creative).order(:name, :id).limit(100).pluck(:id)
    assert_equal expected_ids, response.parsed_body.pluck("id")
    assert_equal 1, avatar_queries.length, "Avatar attachments should be loaded in one query"
  end

  test "empty mention search requires access to the creative" do
    sign_in_as(@regular_user, password: "password")
    creative = Creative.create!(user: @admin, description: "Private mention list")
    get collavre.search_users_path, params: { q: "", creative_id: creative.id }
    assert_response :forbidden
  end

  test "empty search without creative context remains empty" do
    sign_in_as(@regular_user, password: "password")
    get collavre.search_users_path, params: { q: "" }
    assert_response :success
    assert_empty response.parsed_body
  end

  test "empty mention search with a nonexistent creative remains empty" do
    sign_in_as(@regular_user, password: "password")
    @regular_user.update!(searchable: true)

    get collavre.search_users_path, params: { q: "  ", creative_id: Creative.maximum(:id).to_i + 1 }

    assert_response :success
    assert_empty response.parsed_body
  end

  test "mention search falls back to searchable users without creative context" do
    sign_in_as(@regular_user, password: "password")

    searchable_user = User.create!(
      email: "searchable@example.com",
      password: "password",
      password_confirmation: "password",
      name: "Searchable User",
      searchable: true
    )
    User.create!(
      email: "hidden@example.com",
      password: "password",
      password_confirmation: "password",
      name: "Hidden User",
      searchable: false
    )

    get collavre.search_users_path, params: { q: "searchable" }
    assert_response :success
    results = JSON.parse(response.body)

    emails = results.map { |u| u["email"] }
    assert_includes emails, searchable_user.email
    assert_equal 1, results.length
  end

  test "ai user defaults to non-searchable when checkbox is unchecked" do
    sign_in_as(@regular_user, password: "password")

    assert_difference("User.count", 1) do
      post collavre.create_ai_users_path, params: {
        ai_id: "nobot",
        name: "No Bot",
        system_prompt: "You are a helpful bot.",
        llm_model: User::SUPPORTED_LLM_MODELS.first
      }
    end

    ai_user = User.find_by(email: "nobot@ai.local")
    assert_not_nil ai_user
    refute ai_user.searchable?

    assert_redirected_to collavre.user_path(@regular_user, tab: "contacts")
    follow_redirect!
    assert_equal I18n.t("collavre.users.create_ai.success"), flash[:notice]
  end

  test "ai user creator sees edit button in org chart" do
    sign_in_as(@regular_user, password: "password")

    ai_user = User.create!(
      name: "MyBot",
      email: "mybot3@ai.local",
      password: "password",
      llm_vendor: "google",
      llm_model: "gemini-3-flash-preview",
      system_prompt: "You are a bot.",
      created_by_id: @regular_user.id,
      email_verified_at: Time.current
    )

    creative = Collavre::Creative.create!(user: @regular_user, description: "TestProject")
    Collavre::CreativeShare.create!(creative: creative, user: ai_user, shared_by: @regular_user, permission: :feedback)
    Collavre::Creatives::PermissionCacheBuilder.rebuild_for_creative(creative)

    get collavre.user_path(@regular_user, tab: "contacts")
    assert_response :success
    # Assert the actual edit-AI link rather than a generic substring, so the
    # assertion still proves the link is present.
    assert_includes response.body, collavre.edit_ai_user_path(ai_user)
  end

  test "non creator does not see edit button for ai user in org chart" do
    sign_in_as(@regular_user, password: "password")

    creator = User.create!(
      email: "creator2@example.com",
      password: "password",
      password_confirmation: "password",
      name: "Creator2"
    )

    ai_user = User.create!(
      name: "OtherBot",
      email: "otherbot@ai.local",
      password: "password",
      llm_vendor: "google",
      llm_model: "gemini-3-flash-preview",
      system_prompt: "You are a bot.",
      created_by_id: creator.id,
      email_verified_at: Time.current
    )

    creative = Collavre::Creative.create!(user: @regular_user, description: "TestProject2")
    Collavre::CreativeShare.create!(creative: creative, user: ai_user, shared_by: @regular_user, permission: :feedback)
    Collavre::Creatives::PermissionCacheBuilder.rebuild_for_creative(creative)

    get collavre.user_path(@regular_user, tab: "contacts")
    assert_response :success
    # Match the actual edit-AI link rather than a generic substring, so the
    # assertion still proves the link is absent.
    refute_includes response.body, collavre.edit_ai_user_path(ai_user)
  end
  test "search with scope contacts returns contact users" do
    sign_in_as(@admin, password: "password")

    # @admin (one) has contact @regular_user (two) from fixtures
    get collavre.search_users_path, params: { q: "two", scope: "contacts" }
    assert_response :success
    results = JSON.parse(response.body)

    assert_equal 1, results.length
    assert_equal @regular_user.email, results.first["email"]
  end

  test "search with scope contacts allows empty query" do
    sign_in_as(@admin, password: "password")

    get collavre.search_users_path, params: { q: "", scope: "contacts" }
    assert_response :success
    results = JSON.parse(response.body)

    # Should return contacts (at least one from fixtures)
    assert_operator results.length, :>=, 1
    emails = results.map { |u| u["email"] }
    assert_includes emails, @regular_user.email
  end

  test "search with scope contacts respects limit" do
    sign_in_as(@admin, password: "password")

    # Create more contacts
    25.times do |i|
      u = User.create!(email: "contact#{i}@example.com", password: "password", name: "Contact #{i}")
      Contact.create!(user: @admin, contact_user: u)
    end

    get collavre.search_users_path, params: { q: "", scope: "contacts", limit: 10 }
    assert_response :success
    results = JSON.parse(response.body)
    assert_equal 10, results.length

    # Default limit 20
    get collavre.search_users_path, params: { q: "", scope: "contacts" }
    results = JSON.parse(response.body)
    assert_equal 20, results.length
  end

  test "search returns correct json structure" do
    sign_in_as(@admin, password: "password")

    get collavre.search_users_path, params: { q: "two", scope: "contacts" }
    assert_response :success
    result = JSON.parse(response.body).first

    assert_equal @regular_user.id, result["id"]
    assert_equal @regular_user.name, result["name"] # Should be name, not display_name if controller maps it
    assert_equal @regular_user.email, result["email"]
    assert result.key?("avatar_url")
  end
  test "non admin user cannot access other user's passkeys page" do
    sign_in_as(@regular_user, password: "password")
    other_user = users(:one) # admin user

    get collavre.passkeys_user_path(other_user)

    assert_redirected_to collavre.user_path(@regular_user)
    assert_equal I18n.t("collavre.users.destroy.not_authorized"), flash[:alert]
  end

  test "user can access their own passkeys page" do
    sign_in_as(@regular_user, password: "password")

    get collavre.passkeys_user_path(@regular_user)
    assert_response :success
  end

  test "system admin can access other user's passkeys page" do
    sign_in_as(@admin, password: "password")

    get collavre.passkeys_user_path(@regular_user)
    assert_response :success
  end
  test "profile controls the creative workspace preference which defaults on" do
    sign_in_as(@regular_user, password: "password")

    get collavre.user_path(@regular_user)

    assert_response :success
    assert_predicate @regular_user.reload, :creative_workspace_enabled?
    assert_select "input[name=?][type='checkbox'][checked]", "user[creative_workspace_enabled]"

    patch collavre.user_path(@regular_user), params: {
      user: { creative_workspace_enabled: "0" }
    }

    assert_redirected_to collavre.user_path(@regular_user)
    assert_not @regular_user.reload.creative_workspace_enabled?

    patch collavre.user_path(@regular_user), params: {
      user: { creative_workspace_enabled: "1" }
    }

    assert_predicate @regular_user.reload, :creative_workspace_enabled?
  end

  test "new users get the creative workspace enabled by default" do
    user = Collavre::User.new

    assert_predicate user, :creative_workspace_enabled?
    assert_equal true, Collavre::User.column_defaults["creative_workspace_enabled"]
  end

  test "profile shows the creative workspace explanation as a tooltip instead of inline text" do
    sign_in_as(@regular_user, password: "password")

    get collavre.user_path(@regular_user)

    assert_response :success

    description = I18n.t("collavre.users.creative_workspace.description")

    assert_select "input[name=?][type='checkbox'][title=?]",
                  "user[creative_workspace_enabled]", description
    assert_select "label[for='user_creative_workspace_enabled'][title=?]", description
    assert_select "small", text: description, count: 0
  end

  test "profile separates token usage and password change links with a line break" do
    sign_in_as(@regular_user, password: "password")

    get collavre.user_path(@regular_user)

    assert_response :success
    assert_select ".profile-actions > a[href=?] + br + a[href=?]",
                  collavre.llm_usages_path, collavre.edit_password_user_path(@regular_user),
                  text: I18n.t("collavre.users.change_password")
  end

  test "profile opens agent gateway settings outside Turbo navigation" do
    sign_in_as(@regular_user, password: "password")

    get collavre.user_path(@regular_user)

    assert_response :success
    assert_select "a[href=?][data-turbo='false']", collavre.agent_gateways_path,
                  text: I18n.t("collavre.agent_gateways.manage")
  end

  test "profile page includes the creative description alignment preference" do
    sign_in_as(@regular_user, password: "password")

    get collavre.user_path(@regular_user)

    assert_response :success
    assert_select "input[type='checkbox'][name=?]", "user[justify_creative_descriptions]"
  end

  test "user can disable creative description justification from their profile" do
    sign_in_as(@regular_user, password: "password")

    patch collavre.user_path(@regular_user), params: {
      user: { justify_creative_descriptions: "0" }
    }

    assert_redirected_to collavre.user_path(@regular_user)
    refute @regular_user.reload.justify_creative_descriptions?
  end

  test "admin link appears in profile for system admin" do
    sign_in_as(@admin, password: "password")
    get collavre.user_path(@admin)
    assert_response :success
    assert_select "a[href=?]", admin_path
  end

  test "admin link does not appear in profile for regular user" do
    sign_in_as(@regular_user, password: "password")
    get collavre.user_path(@regular_user)
    assert_response :success
    assert_select "a[href=?]", admin_path, count: 0
  end

  test "ai user creation succeeds when password_min_length is set to max (72)" do
    sign_in_as(@regular_user, password: "password")

    # Set password_min_length to maximum (72)
    SystemSetting.find_or_create_by!(key: "password_min_length").update!(value: "72")
    Rails.cache.clear

    assert_difference("User.count", 1) do
      post collavre.create_ai_users_path, params: {
        ai_id: "maxbot",
        name: "Max Bot",
        system_prompt: "You are a helpful bot.",
        llm_model: User::SUPPORTED_LLM_MODELS.first
      }
    end

    ai_user = User.find_by(email: "maxbot@ai.local")
    assert_not_nil ai_user
    assert_redirected_to collavre.user_path(@regular_user, tab: "contacts")
  ensure
    SystemSetting.find_by(key: "password_min_length")&.destroy
    Rails.cache.clear
  end

  test "update_password rejects changing another user's password" do
    sign_in_as(@regular_user, password: "password")

    patch collavre.update_password_user_path(@admin), params: {
      user: { current_password: "password", password: "hijacked1", password_confirmation: "hijacked1", email: "evil@example.com" }
    }

    assert_response :forbidden
    assert @admin.reload.authenticate("password")
    assert_not_equal "evil@example.com", @admin.email
  end

  test "update_password changes the password but ignores email" do
    sign_in_as(@regular_user, password: "password")
    original_email = @regular_user.email

    patch collavre.update_password_user_path(@regular_user), params: {
      user: { current_password: "password", password: "newpassword1", password_confirmation: "newpassword1", email: "other@example.com" }
    }

    assert_redirected_to collavre.user_path(@regular_user)
    assert @regular_user.reload.authenticate("newpassword1")
    assert_equal original_email, @regular_user.email
  end

  test "update_password rejects a wrong current password" do
    sign_in_as(@regular_user, password: "password")

    patch collavre.update_password_user_path(@regular_user), params: {
      user: { current_password: "wrong", password: "newpassword1", password_confirmation: "newpassword1" }
    }

    assert_response :unprocessable_entity
    assert @regular_user.reload.authenticate("password")
  end

  test "exists requires authentication" do
    get collavre.exists_users_path, params: { email: @admin.email }

    assert_response :redirect
    assert_no_match(/exists/, response.body)
  end

  test "exists reports registered emails to signed-in users" do
    sign_in_as(@regular_user, password: "password")

    get collavre.exists_users_path, params: { email: @admin.email }

    assert_response :success
    assert_equal({ "exists" => true }, response.parsed_body)
  end
end
