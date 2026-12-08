require "test_helper"
require Rails.root.join("test/support/legacy_root_preferences")

class CreativesControllerTest < ActionDispatch::IntegrationTest
  include LegacyRootPreferences
  setup do
    users(:one).update!(creative_workspace_enabled: true)
    sign_in_as(users(:one), password: "password")
  end

  test "index provides engine owned document loading labels in both locales" do
    %w[en ko].each do |locale|
      users(:one).update!(locale: locale)
      get creatives_path

      assert_response :success
      assert_select 'meta[name="document-loading"]', count: 1 do |tags|
        assert_equal I18n.t("collavre.ppt_viewer.loading", locale: locale), tags.first["content"]
      end
    end
  end

  test "workspace root shows the navigation and list headings in both locales" do
    { en: [ "Browse", "All Items" ], ko: [ "탐색", "모든 항목" ] }.each do |locale, (tree_title, list_title)|
      users(:one).update!(locale: locale)

      get creatives_path

      assert_response :success
      assert_select "#creative-workspace-tree h2", text: tree_title
      assert_select "creative-tree-row[is-title] template[data-part='description']", text: list_title
    end
  end

  test "workspace restores merged root preferences without changing stored rows" do
    allow_legacy_root_duplicates!
    root = Creative.create!(user: users(:one), description: "Root")
    child = Creative.create!(user: users(:one), parent: root, description: "Child")
    Creative.create!(user: users(:one), parent: child, description: "Leaf")
    preferences = Collavre::UserCreativePreference
    preferences.create!(user: users(:one), expanded_status: { root.id.to_s => true })
    preferences.create!(user: users(:one), expanded_status: { child.id.to_s => true })
    preferences.create!(user: users(:two), expanded_status: { root.id.to_s => false })
    preferences.create!(user: users(:one), creative: root, expanded_status: { child.id.to_s => false })
    before = preferences.order(:id).map(&:attributes)

    get creatives_path(id: root.id)

    assert_response :success
    assert_select '[data-workspace-tree-initial-expanded-ids-value]' do |elements|
      assert_equal [ root.id.to_s, child.id.to_s ],
                   JSON.parse(elements.first['data-workspace-tree-initial-expanded-ids-value'])
    end
    assert_equal before, preferences.order(:id).map(&:attributes)
  end

  test "central tree JSON restores merged roots and keeps context state separate" do
    allow_legacy_root_duplicates!
    root = Creative.create!(user: users(:one), description: "Root")
    child = Creative.create!(user: users(:one), parent: root, description: "Child")
    leaf = Creative.create!(user: users(:one), parent: child, description: "Leaf")
    preferences = Collavre::UserCreativePreference
    preferences.create!(user: users(:one), expanded_status: { root.id.to_s => true })
    preferences.create!(user: users(:one), expanded_status: { child.id.to_s => true })
    preferences.create!(user: users(:two), expanded_status: { root.id.to_s => false })
    preferences.create!(user: users(:one), creative: root, expanded_status: { child.id.to_s => false })
    before = preferences.order(:id).map(&:attributes)

    get creatives_path(format: :json)

    assert_response :success
    restored_root = response.parsed_body.fetch("creatives").find { |node| node.fetch("id") == root.id }
    restored_child = restored_root.fetch("children_container").fetch("nodes").find { |node| node.fetch("id") == child.id }
    assert_equal [ leaf.id ], restored_child.fetch("children_container").fetch("nodes").pluck("id")

    get creatives_path(format: :json, id: root.id)

    assert_response :success
    context_child = response.parsed_body.fetch("creatives").find { |node| node.fetch("id") == child.id }
    assert_empty context_child.fetch("children_container").fetch("nodes")
    assert_equal before, preferences.order(:id).map(&:attributes)
  end

  test "central tree JSON honors the last duplicate root value" do
    allow_legacy_root_duplicates!
    root = Creative.create!(user: users(:one), description: "Root")
    Creative.create!(user: users(:one), parent: root, description: "Child")
    preferences = Collavre::UserCreativePreference
    preferences.create!(user: users(:one), expanded_status: { root.id.to_s => true })
    preferences.create!(user: users(:one), expanded_status: { root.id.to_s => false })

    get creatives_path(format: :json)

    assert_response :success
    restored = response.parsed_body.fetch("creatives").find { |node| node.fetch("id") == root.id }
    assert_empty restored.fetch("children_container").fetch("nodes")
  end

  test "default-safe formatting survives parent title and slide view rendering" do
    html = '<del datetime="2026-09-22" cite="https://example.com">removed</del><ins>added</ins><sub>low</sub><sup>high</sup><dl><dt>term</dt><dd>definition</dd></dl>'
    creative = Creative.create!(user: users(:one), description: html)

    [ creatives_path(id: creative.id), slide_view_creative_path(creative) ].each do |path|
      get path
      assert_response :success
      document = Nokogiri::HTML.fragment(response.body)
      assert_equal "2026-09-22", document.at_css("del")["datetime"]
      assert_equal "https://example.com", document.at_css("del")["cite"]
      %w[del ins sub sup dl dt dd].each do |tag|
        assert document.at_css(tag), "expected #{tag} formatting in #{path}"
      end
    end
  end

  test "PPT metadata survives parent title and slide view rendering" do
    creative = Creative.create!(user: users(:one), description: '<div class="ppt-slide" data-ppt-slide="2" data-ppt-width="12192000" data-ppt-height="6858000">Slide</div>')

    [ creatives_path(id: creative.id), slide_view_creative_path(creative) ].each do |path|
      get path
      assert_response :success
      slide = Nokogiri::HTML.fragment(response.body).at_css(".ppt-slide")
      assert slide, "expected PPT slide in #{path}"
      assert_equal "2", slide["data-ppt-slide"]
      assert_equal "12192000", slide["data-ppt-width"]
      assert_equal "6858000", slide["data-ppt-height"]
    end
  end

  def creative_tree_stream_selector
    signed_name = Turbo::StreamsChannel.signed_stream_name([ users(:one), :creative_tree ])
    "turbo-cable-stream-source[signed-stream-name='#{signed_name}']"
  end

  def last_visited_creative_token
    response.body.match(/data-(?:workspace-tree|last-visited-creative)-last-visited-creative-visit-token-value="([^"]+)"/)[1]
  end

  test "opening a readable creative remembers it as the user's last visited creative" do
    user = users(:one)
    creative = creatives(:root_parent)
    user.update!(last_visited_creative_id: nil)

    get creatives_path(id: creative.id), headers: { "Turbo-Frame" => "creative-workspace-content" }

    assert_response :success
    assert_equal creative, user.reload.last_visited_creative
    assert_equal 1, user.last_visited_creative_visit_sequence
  end

  test "a headerless Creative navigation allocates its sequence while holding the user lock" do
    user = users(:one)
    first_creative = creatives(:root_parent)
    second_creative = creatives(:unconvert_target)

    get creatives_path(id: first_creative.id)
    get creatives_path(id: second_creative.id)

    assert_response :success
    assert_equal second_creative, user.reload.last_visited_creative
    assert_equal 2, user.last_visited_creative_visit_sequence
  end

  test "storage-disabled tabs receive distinct server-allocated visit sequences" do
    user = users(:one)
    first_creative = creatives(:root_parent)
    second_creative = creatives(:unconvert_target)

    get creatives_path(id: first_creative.id)
    visit_token = last_visited_creative_token

    get creatives_path(id: second_creative.id), headers: {
      "X-Collavre-Last-Visited-Creative-Token" => visit_token
    }

    assert_response :success
    assert_equal second_creative, user.reload.last_visited_creative
    assert_equal 2, user.last_visited_creative_visit_sequence
  end

  test "server-issued sequences preserve navigation order when requests arrive out of order" do
    user = users(:one)
    earlier_creative = creatives(:root_parent)
    later_creative = creatives(:unconvert_target)

    get creatives_path(id: earlier_creative.id)
    visit_token = last_visited_creative_token

    patch next_last_visited_sequence_creatives_path, as: :json
    earlier_sequence = response.parsed_body.fetch("sequence")
    patch next_last_visited_sequence_creatives_path, as: :json
    later_sequence = response.parsed_body.fetch("sequence")

    get creatives_path(id: later_creative.id), headers: {
      "X-Collavre-Last-Visited-Creative-Token" => visit_token,
      "X-Collavre-Last-Visited-Creative-Sequence" => later_sequence.to_s
    }
    patch remember_last_visited_creative_path(earlier_creative),
      params: { visit_token: visit_token },
      headers: { "X-Collavre-Last-Visited-Creative-Sequence" => earlier_sequence.to_s },
      as: :json

    assert_response :no_content
    assert_equal later_creative, user.reload.last_visited_creative
    assert_equal later_sequence, user.last_visited_creative_visit_sequence
  end

  test "issuing a visit sequence redirects an unauthenticated user to sign in" do
    delete session_path

    patch next_last_visited_sequence_creatives_path, as: :json

    assert_redirected_to new_session_path
  end

  test "an earlier request from another browser session cannot overwrite a later visit" do
    user = users(:one)
    earlier_creative = creatives(:root_parent)
    later_creative = creatives(:unconvert_target)
    earlier_received_at = 2.minutes.ago

    user.update!(
      last_visited_creative: later_creative,
      last_visited_creative_at: 1.minute.ago,
      last_visited_creative_client_id: "second-browser",
      last_visited_creative_visit_sequence: 1
    )

    Collavre::CreativesController.new.send(
      :remember_last_visited_creative,
      earlier_creative,
      client_id: "first-browser",
      sequence: 1,
      received_at: earlier_received_at
    )

    assert_equal later_creative, user.reload.last_visited_creative
    assert_equal "second-browser", user.last_visited_creative_client_id
  end

  test "prefetching a readable creative does not remember it as the user's last visited creative" do
    user = users(:one)
    creative = creatives(:root_parent)
    user.update!(last_visited_creative_id: nil)

    get creatives_path(id: creative.id), headers: {
      "Turbo-Frame" => "creative-workspace-content",
      "X-Sec-Purpose" => "prefetch"
    }

    assert_response :success
    assert_nil user.reload.last_visited_creative
  end

  test "a HEAD request for a creative does not remember it as the user's last visited creative" do
    user = users(:one)
    creative = creatives(:root_parent)
    user.update!(last_visited_creative_id: nil)

    head creatives_path(id: creative.id)

    assert_response :success
    assert_nil user.reload.last_visited_creative
  end

  test "opening an inaccessible creative does not replace the last visited creative" do
    user = users(:one)
    remembered_creative = creatives(:root_parent)
    inaccessible_creative = Creative.create!(user: users(:two), description: "Private workspace creative")
    user.update!(last_visited_creative: remembered_creative)

    get creatives_path(id: inaccessible_creative.id), headers: { "Turbo-Frame" => "creative-workspace-content" }

    assert_response :success
    assert_equal remembered_creative, user.reload.last_visited_creative
  end

  test "remembering a creative restored from browser history updates the last visited creative" do
    user = users(:one)
    creative = creatives(:root_parent)

    get creatives_path(id: creative.id)
    visit_token = last_visited_creative_token
    user.update!(last_visited_creative_id: nil)

    patch remember_last_visited_creative_path(creative),
      params: { visit_token: visit_token },
      headers: { "X-Collavre-Last-Visited-Creative-Sequence" => "2" },
      as: :json

    assert_response :no_content
    assert_equal creative, user.reload.last_visited_creative
  end

  test "a storage-disabled browser history restore receives a server-allocated sequence" do
    user = users(:one)
    creative = creatives(:root_parent)

    get creatives_path(id: creative.id)
    visit_token = last_visited_creative_token
    user.update!(last_visited_creative_id: nil)

    patch remember_last_visited_creative_path(creative),
      params: { visit_token: visit_token },
      as: :json

    assert_response :no_content
    assert_equal creative, user.reload.last_visited_creative
    assert_equal 2, user.last_visited_creative_visit_sequence
  end

  test "a delayed restored visit cannot overwrite a later Creative navigation" do
    user = users(:one)
    newer_creative = creatives(:root_parent)
    restored_creative = creatives(:unconvert_target)

    get creatives_path(id: restored_creative.id)
    restored_visit_token = last_visited_creative_token

    get creatives_path(id: newer_creative.id), headers: {
      "X-Collavre-Last-Visited-Creative-Token" => restored_visit_token,
      "X-Collavre-Last-Visited-Creative-Sequence" => "2"
    }

    patch remember_last_visited_creative_path(restored_creative),
      params: { visit_token: restored_visit_token },
      headers: { "X-Collavre-Last-Visited-Creative-Sequence" => "1" },
      as: :json

    assert_response :no_content
    assert_equal newer_creative, user.reload.last_visited_creative
    assert_equal 2, user.last_visited_creative_visit_sequence
  end

  test "a browser history restore supersedes the Creative visited before it" do
    user = users(:one)
    restored_creative = creatives(:root_parent)
    newer_creative = creatives(:unconvert_target)

    get creatives_path(id: restored_creative.id)
    restored_visit_token = last_visited_creative_token

    get creatives_path(id: newer_creative.id), headers: {
      "X-Collavre-Last-Visited-Creative-Token" => restored_visit_token,
      "X-Collavre-Last-Visited-Creative-Sequence" => "2"
    }

    patch remember_last_visited_creative_path(restored_creative),
      params: { visit_token: restored_visit_token },
      headers: { "X-Collavre-Last-Visited-Creative-Sequence" => "3" },
      as: :json

    assert_response :no_content
    assert_equal restored_creative, user.reload.last_visited_creative
    assert_equal 3, user.last_visited_creative_visit_sequence
  end

  test "rejects unsigned restored visit tokens" do
    user = users(:one)
    previous_creative = creatives(:root_parent)
    visited_creative = creatives(:unconvert_target)
    user.update!(last_visited_creative: previous_creative)

    patch remember_last_visited_creative_path(visited_creative), params: { visit_token: "forged" }, as: :json

    assert_response :unprocessable_entity
    assert_equal previous_creative, user.reload.last_visited_creative
  end

  test "rejects a restored visit token for another Creative" do
    token_creative = creatives(:root_parent)
    visited_creative = creatives(:unconvert_target)

    get creatives_path(id: token_creative.id)
    visit_token = last_visited_creative_token

    patch remember_last_visited_creative_path(visited_creative),
      params: { visit_token: visit_token },
      headers: { "X-Collavre-Last-Visited-Creative-Sequence" => "2" },
      as: :json

    assert_response :unprocessable_entity
    assert_equal token_creative, users(:one).reload.last_visited_creative
  end

  test "remembering an inaccessible browser history creative preserves the current last visit" do
    user = users(:one)
    remembered_creative = creatives(:root_parent)
    inaccessible_creative = Creative.create!(user: users(:two), description: "Private workspace creative")
    user.update!(last_visited_creative: remembered_creative)

    patch remember_last_visited_creative_path(inaccessible_creative), as: :json

    assert_response :forbidden
    assert_equal remembered_creative, user.reload.last_visited_creative
  end

  test "creative workspace is disabled by default" do
    users(:one).update!(creative_workspace_enabled: false)
    creative = creatives(:root_parent)

    get creatives_path(id: creative.id)

    assert_response :success
    assert_select "body.creative-workspace", count: 0
    assert_select ".creative-workspace-shell", count: 0
    assert_select "#creative-workspace-tree", count: 0
    assert_select "#creatives + .creative-tree-footer", count: 1
    assert_select "body > footer", count: 0
    assert_select "turbo-frame#creative-workspace-content", count: 0
    assert_select "[data-workspace-navigation-state]", count: 0
    assert_select "[data-controller='last-visited-creative'][data-last-visited-creative-creative-id-value='#{creative.id}'][data-last-visited-creative-visit-token-value]"
    assert_select "#comments-popup[data-docked='false']", count: 1
    assert_select creative_tree_stream_selector, count: 1
  end

  test "the legacy creative tree shows the short Korean footer" do
    users(:one).update!(creative_workspace_enabled: false)

    get creatives_path(id: creatives(:root_parent).id, locale: :ko)

    assert_response :success
    assert_select "#creatives + .creative-tree-footer", count: 1 do
      assert_select "a[href='https://github.com/sh1nj1/plan42']", text: "GitHub"
      assert_select "span", text: "VReRV"
    end
  end

  test "creative pages render the three-column workspace shell" do
    creative = creatives(:root_parent)

    get creatives_path(id: creative.id)

    assert_response :success
    assert_select "body.creative-workspace"
    assert_select ".creative-workspace-shell"
    assert_select "#creative-workspace-tree > .creative-workspace-tree-nav + .creative-tree-footer", count: 1 do
      assert_select "a[href='https://github.com/sh1nj1/plan42']", text: "GitHub"
      assert_select "span", text: "VReRV"
    end
    assert_select "body > footer", count: 0
    assert_select "[data-controller='workspace-tree'][data-workspace-tree-last-visited-creative-visit-token-value]"
    assert_select "[data-controller='workspace-tree'][data-workspace-tree-last-visited-creative-visit-sequence-value]"
    assert_select "[data-controller='workspace-tree'][data-workspace-tree-partial-failure-text-value=?]",
      I18n.t("collavre.creatives.drag_drop.partial_failure")
    assert_select "[data-controller='last-visited-creative']", count: 0
    assert_select "turbo-frame#creative-workspace-content:not([target]) [data-workspace-navigation-state][data-creative-id='#{creative.id}']"
    assert_select "turbo-frame#creative-workspace-content [data-workspace-navigation-state][data-last-visited-creative-visit-token][data-last-visited-creative-visit-sequence]"
    assert_select "form[data-turbo-frame='_top'][action='#{slide_view_creative_path(creative)}']"
    assert_select "#comments-popup[data-docked='true'][data-creative-id='#{creative.id}']"
    assert_select ".creative-workspace-shell #{creative_tree_stream_selector}", count: 1
    # The stream source must not be a direct grid child of the shell: grid
    # auto-placement would give it its own implicit row and push all three
    # columns down, leaving a blank band under the top nav.
    assert_select ".creative-workspace-shell > #{creative_tree_stream_selector}", count: 0
    assert_select ".creative-workspace-tree-region #{creative_tree_stream_selector}", count: 1
    assert_select "turbo-frame#creative-workspace-content #{creative_tree_stream_selector}", count: 0
  end

  test "workspace frame exposes the engine mount path" do
    creative = creatives(:root_parent)

    get creatives_path(id: creative.id), env: { "SCRIPT_NAME" => "/collavre" }

    assert_response :success
    assert_select "turbo-frame#creative-workspace-content[data-collavre-mount-path='/collavre']"
  end

  test "comments popup close control uses shared SVG action icons" do
    get creatives_path(id: creatives(:root_parent))

    assert_response :success
    assert_select "#close-comments-btn.comments-popup-action.popup-close-btn" do
      assert_select "[data-comments--popup-target='closeIcon'][aria-hidden='true'] svg.comments-popup-action-icon" do
        assert_select "path[d='M6 6l12 12M6 18L18 6']"
      end
      assert_select "[data-comments--popup-target='expandDockedIcon'][aria-hidden='true'] svg.comments-popup-action-icon" do
        assert_select "path[d='M15 6L9 12L15 18']"
      end
    end
  end

  test "workspace breadcrumb root and ancestor links advance browser history" do
    ancestor = creatives(:unconvert_target)
    child = creatives(:unconvert_child_two)

    get creatives_path(id: child.id)

    assert_response :success
    assert_select "a.creative-breadcrumb-link[href='#{creatives_path}'][data-turbo-action='advance']"
    assert_select "a.creative-breadcrumb-link[href='#{creative_path(ancestor)}'][data-turbo-action='advance'][data-turbo-prefetch='false']"
    assert_select "a.creative-breadcrumb-current[href='#{creative_path(child)}'][data-turbo-action='replace'][data-turbo-prefetch='false']"
  end

  test "workspace tree JSON returns childless creatives at every expanded level" do
    branch = Creative.create!(user: users(:one), description: "Workspace branch")
    child = Creative.create!(user: users(:one), parent: branch, description: "Workspace child")
    nested_leaf = Creative.create!(user: users(:one), parent: child, description: "Workspace leaf")
    leaf = Creative.create!(user: users(:one), description: "Workspace leaf")

    get creatives_path(format: :json, workspace_tree: 1)

    assert_response :success
    payload = JSON.parse(response.body)
    ids = payload.fetch("creatives").pluck("id")
    assert_includes ids, branch.id
    assert_includes ids, leaf.id
    refute_includes ids, nested_leaf.id
    leaf_payload = payload.fetch("creatives").find { |node| node.fetch("id") == leaf.id }
    assert_equal creatives_path(id: leaf.id), leaf_payload.fetch("url")
    refute leaf_payload.fetch("has_children")
    assert_empty leaf_payload.fetch("children")
    branch_payload = payload.fetch("creatives").find { |node| node.fetch("id") == branch.id }
    assert_equal creatives_path(id: branch.id), branch_payload.fetch("url")
    assert_equal branch.creative_snippet, branch_payload.fetch("snippet")
    assert branch_payload.fetch("can_comment")
    assert branch_payload.fetch("has_children")
    assert_empty branch_payload.fetch("children")
    assert_equal "no-cache", response.headers["Cache-Control"]

    get creatives_path(format: :json, workspace_tree: 1, expand: [ branch.id ])

    assert_response :success
    expanded_branch = JSON.parse(response.body).fetch("creatives").find { |node| node.fetch("id") == branch.id }
    assert_equal [ child.id ], expanded_branch.fetch("children").pluck("id")

    get creatives_path(format: :json, workspace_tree: 1, expand: [ branch.id, child.id ])

    assert_response :success
    expanded_branch = JSON.parse(response.body).fetch("creatives").find { |node| node.fetch("id") == branch.id }
    expanded_child = expanded_branch.fetch("children").find { |node| node.fetch("id") == child.id }
    assert_equal [ nested_leaf.id ], expanded_child.fetch("children").pluck("id")
    refute expanded_child.fetch("children").first.fetch("has_children")
  end

  test "workspace tree JSON ignores invalid and excessive expansion ids" do
    branch = Creative.create!(user: users(:one), description: "Limited branch")
    child = Creative.create!(user: users(:one), parent: branch, description: "Limited child")
    Creative.create!(user: users(:one), parent: child, description: "Limited leaf")
    excessive_ids = Array.new(Collavre::CreativesController::WORKSPACE_TREE_EXPANSION_LIMIT) { |index| 1_000_000 + index }

    get creatives_path(
      format: :json,
      workspace_tree: 1,
      expand: [ "invalid", *excessive_ids, branch.id ]
    )

    assert_response :success
    branch_payload = JSON.parse(response.body).fetch("creatives").find { |node| node.fetch("id") == branch.id }
    assert_empty branch_payload.fetch("children")
  end

  test "workspace frame requests render only the replaceable creative content" do
    creative = creatives(:root_parent)

    get creatives_path(id: creative.id), headers: { "Turbo-Frame" => "creative-workspace-content" }

    assert_response :success
    assert_select "turbo-frame#creative-workspace-content [data-workspace-navigation-state][data-creative-id='#{creative.id}']"
    assert_select ".creative-workspace-shell", count: 0
    assert_select creative_tree_stream_selector, count: 0
  end

  test "workspace frame falls back to root without exposing an inaccessible creative" do
    inaccessible = Creative.create!(user: users(:two), description: "Private workspace creative")

    get creatives_path(id: inaccessible.id), headers: { "Turbo-Frame" => "creative-workspace-content" }

    assert_response :success
    assert_select "turbo-frame#creative-workspace-content [data-workspace-navigation-state]:not([data-creative-id])"
    assert_select "[data-workspace-navigation-state][data-creative-path='[]']"
    assert_not_includes response.body, inaccessible.description
  end

  test "title row emits markdown editor flag so cached rich rows reopen in Lexical" do
    rich = Creative.create!(
      user: users(:one), content_type_input: "markdown", markdown_editor: "rich", markdown_source: "# hi"
    )

    get creatives_path(id: rich.id)

    assert_response :success
    assert_match(/data-markdown-editor="rich"/, response.body)
  end

  test "unconvert moves creative tree into parent comment" do
    creative = creatives(:unconvert_target)
    parent = creative.parent
    grandchild = creatives(:unconvert_grandchild)
    expected_markdown = nil
    Current.set(user: users(:one)) do
      expected_markdown = ApplicationController.helpers.render_creative_tree_markdown([ creative ])
    end

    assert_difference -> { parent.comments.count }, 1 do
      assert_difference -> { parent.children.count }, -1 do
        post unconvert_creative_path(creative), headers: { "ACCEPT" => "application/json" }
      end
    end

    assert_response :created
    parent.reload
    comment = parent.comments.order(:created_at).last
    assert_equal expected_markdown, comment.content
    assert_raises(ActiveRecord::RecordNotFound) { creative.reload }
    assert_raises(ActiveRecord::RecordNotFound) { grandchild.reload }
  end

  test "unconvert without parent returns error" do
    creative = creatives(:root_parent)
    post unconvert_creative_path(creative), headers: { "ACCEPT" => "application/json" }

    assert_response :unprocessable_entity
    body = JSON.parse(response.body)
    assert_equal I18n.t("collavre.creatives.index.unconvert_no_parent"), body["error"]
  end

  test "unconvert requires admin permission" do
    creative = creatives(:unconvert_target)
    parent = creative.parent
    sign_out
    sign_in_as(users(:two), password: "password")
    CreativeShare.create!(creative: parent, user: users(:two), permission: :feedback)

    assert_no_changes -> { creative.reload.children.count } do
      post unconvert_creative_path(creative), headers: { "ACCEPT" => "application/json" }
    end

    assert_response :forbidden
    body = JSON.parse(response.body)
    assert_equal I18n.t("collavre.creatives.errors.no_permission"), body["error"]
  end

  test "export markdown requires read permission for parent creative" do
    creative = creatives(:root_parent)
    sign_out
    sign_in_as(users(:two), password: "password")

    get export_markdown_creatives_path(parent_id: creative.id), headers: { "ACCEPT" => "text/markdown" }

    assert_response :forbidden
  end

  test "export markdown returns markdown for readable parent creative" do
    creative = creatives(:root_parent)

    get export_markdown_creatives_path(parent_id: creative.id), headers: { "ACCEPT" => "text/markdown" }

    assert_response :success
    assert_equal "text/markdown", response.media_type
    expected_markdown = nil
    Current.set(user: users(:one)) do
      expected_markdown = ApplicationController.helpers.render_creative_tree_markdown([ creative.effective_origin ])
    end
    assert_equal expected_markdown, response.body
  end

  test "export markdown requires read permission on parent creative's effective origin" do
    creative = creatives(:unconvert_target)
    origin = creative.effective_origin
    sign_out
    sign_in_as(users(:two), password: "password")

    refute origin.has_permission?(users(:two), :read)

    get export_markdown_creatives_path(parent_id: creative.id), headers: { "ACCEPT" => "text/markdown" }

    assert_response :forbidden
  end

  test "export markdown includes only readable root creatives" do
    creative = creatives(:root_parent)
    sign_out
    sign_in_as(users(:two), password: "password")
    perform_enqueued_jobs do
      CreativeShare.create!(creative: creative, user: users(:two), permission: :read)
    end

    get export_markdown_creatives_path, headers: { "ACCEPT" => "text/markdown" }

    assert_response :success
    expected_markdown = nil
    Current.set(user: users(:two)) do
      expected_markdown = ApplicationController.helpers.render_creative_tree_markdown([ creative.effective_origin ])
    end
    assert_equal expected_markdown, response.body
  end

  # === HTTP Caching Tests ===

  test "show JSON ETag varies per user" do
    creative = creatives(:root_parent)

    # First user request
    get creative_path(creative), headers: { "ACCEPT" => "application/json" }
    assert_response :success
    user_one_etag = response.headers["ETag"]

    # Second user request
    sign_out
    sign_in_as(users(:two), password: "password")
    perform_enqueued_jobs do
      CreativeShare.create!(creative: creative, user: users(:two), permission: :read)
    end

    get creative_path(creative), headers: { "ACCEPT" => "application/json" }
    assert_response :success
    user_two_etag = response.headers["ETag"]

    assert_not_equal user_one_etag, user_two_etag, "ETag should vary per user"
  end

  test "show JSON ETag differs for anonymous vs authenticated" do
    creative = creatives(:root_parent)
    perform_enqueued_jobs do
      CreativeShare.create!(creative: creative, user: nil, permission: :read)
    end

    # Authenticated request
    get creative_path(creative), headers: { "ACCEPT" => "application/json" }
    assert_response :success
    auth_etag = response.headers["ETag"]

    # Anonymous request
    sign_out
    get creative_path(creative), headers: { "ACCEPT" => "application/json" }
    assert_response :success
    anon_etag = response.headers["ETag"]

    assert_not_equal auth_etag, anon_etag, "ETag should differ between authenticated and anonymous users"
  end

  test "show JSON ETag changes when linked creative origin updates" do
    parent = creatives(:root_parent)
    child = creatives(:unconvert_target)
    # Create a linked creative pointing to child
    linked = Creative.create!(user: users(:one), parent: parent, origin: child)

    get creative_path(linked), headers: { "ACCEPT" => "application/json" }
    assert_response :success
    original_etag = response.headers["ETag"]

    # Update the origin creative
    child.touch

    get creative_path(linked), headers: { "ACCEPT" => "application/json" }
    assert_response :success
    updated_etag = response.headers["ETag"]

    assert_not_equal original_etag, updated_etag, "ETag should change when linked creative's origin updates"
  end

  test "show JSON user-private prompt_for does not leak to other users" do
    creative = creatives(:root_parent)
    # Create a private prompt for user one (prompt_for looks for "> " prefix)
    creative.comments.create!(user: users(:one), content: "> secret instructions for user one", private: true)

    get creative_path(creative), headers: { "ACCEPT" => "application/json" }
    assert_response :success
    user_one_data = JSON.parse(response.body)
    user_one_prompt = user_one_data["prompt"]

    # User one should see their own prompt
    assert_equal "secret instructions for user one", user_one_prompt,
      "User should see their own private prompt"

    # Grant read access to user two
    perform_enqueued_jobs do
      CreativeShare.create!(creative: creative, user: users(:two), permission: :read)
    end
    sign_out
    sign_in_as(users(:two), password: "password")

    get creative_path(creative), headers: { "ACCEPT" => "application/json" }
    assert_response :success
    user_two_data = JSON.parse(response.body)
    user_two_prompt = user_two_data["prompt"]

    # User two should NOT see user one's private prompt
    assert_nil user_two_prompt, "Private prompt should not leak to other users"
  end

  test "show JSON ETag changes when prompt comment is added" do
    creative = creatives(:root_parent)

    get creative_path(creative), headers: { "ACCEPT" => "application/json" }
    assert_response :success
    original_etag = response.headers["ETag"]

    # Add a prompt comment
    creative.comments.create!(user: users(:one), content: "> new prompt", private: true)

    get creative_path(creative), headers: { "ACCEPT" => "application/json" }
    assert_response :success
    updated_etag = response.headers["ETag"]

    assert_not_equal original_etag, updated_etag,
      "ETag should change when prompt comment is added"
  end

  test "show JSON ETag changes when child is added" do
    creative = creatives(:root_parent)

    get creative_path(creative), headers: { "ACCEPT" => "application/json" }
    assert_response :success
    original_etag = response.headers["ETag"]

    # Add a child
    Creative.create!(user: users(:one), parent: creative, description: "New Child")

    get creative_path(creative), headers: { "ACCEPT" => "application/json" }
    assert_response :success
    updated_etag = response.headers["ETag"]
    updated_data = JSON.parse(response.body)

    assert_not_equal original_etag, updated_etag,
      "ETag should change when child is added"
    assert updated_data["has_children"], "has_children should be true after adding child"
  end

  test "children endpoint sets private no-store headers" do
    creative = creatives(:root_parent)

    get children_creative_path(creative), headers: { "ACCEPT" => "application/json" }
    assert_response :success

    cache_control = response.headers["Cache-Control"]
    # no-store is stronger than no-cache - it prevents all caching
    assert_includes cache_control, "private", "Children endpoint should set private to prevent proxy caching"
    assert_includes cache_control, "no-store", "Children endpoint should set no-store to prevent browser caching"
  end

  test "children endpoint returns new children in response" do
    creative = creatives(:root_parent)

    # First request
    get children_creative_path(creative), headers: { "ACCEPT" => "application/json" }
    assert_response :success
    first_data = JSON.parse(response.body)
    first_child_ids = first_data["creatives"].map { |c| c["id"] }

    # Add a new child
    new_child = Creative.create!(user: users(:one), parent: creative, description: "Brand New Child")

    # Second request - should see the new child
    get children_creative_path(creative), headers: { "ACCEPT" => "application/json" }
    assert_response :success
    second_data = JSON.parse(response.body)
    second_child_ids = second_data["creatives"].map { |c| c["id"] }

    assert_includes second_child_ids, new_child.id,
      "New child should appear in response"
    assert_not_includes first_child_ids, new_child.id,
      "New child should not have been in first response"
  end

  test "index paints a loading placeholder inside the tree, never the empty state" do
    get creatives_path(id: creatives(:childless_creative).id)

    assert_response :success
    # The tree is client-rendered, so the server cannot know yet whether it is
    # empty. Rendering the empty state here would flash "No sub-creatives yet" on
    # the first paint of every load, before Stimulus has even booted. The loading
    # placeholder is what belongs in the container; the empty state waits in the
    # <template> until the fetch actually reports zero rows.
    assert_select "#creatives > div[data-creatives-tree-loading]", count: 1 do
      assert_select "span.creative-loading-dot", count: 3
    end
    assert_select "#creatives div[data-creatives-empty-state]", count: 0
  end

  test "index labels the loading placeholder through i18n" do
    get creatives_path(id: creatives(:childless_creative).id)

    assert_response :success
    placeholder = css_select("#creatives > div[data-creatives-tree-loading]").first
    assert_equal I18n.t("collavre.creatives.index.loading_creatives"), placeholder["aria-label"]
    assert_equal "status", placeholder["role"]
    # tree_controller reuses the same string when it builds the indicator for
    # later reloads, so the accessible name does not switch languages mid-session.
    assert_equal I18n.t("collavre.creatives.index.loading_creatives"),
      css_select("#creatives").first["data-creatives--tree-loading-text-value"]
  end

  # The inline destination input retains its label after selecting a creative.
  test "index renders the move menu with a labelled destination control" do
    get creatives_path(id: creatives(:childless_creative).id)

    assert_response :success
    assert_select "#creative-overflow-menu [data-creative-move-id]", count: 1
    assert_select ".creative-tree-title [data-creative-move-id]", count: 0
    assert_select "#creative-move-destination-label", text: I18n.t("collavre.dnd.destination")
    assert_select "label[for='creative-move-destination']"
    assert_select "input[data-creative-move-target='destination'][aria-controls='creative-move-results']"
    assert_select "#creative-move-results[hidden]"
  end

  test "index supplies localized drag and drop failure copy" do
    get creatives_path(id: creatives(:childless_creative).id)

    assert_response :success
    assert_select "[data-creatives--drag-drop-partial-failure-text-value=?]",
      I18n.t("collavre.creatives.drag_drop.partial_failure")
  end

  test "header move action is hidden for inaccessible and missing requested creatives" do
    inaccessible = Creative.create!(user: users(:two), description: "Private move source")
    assert_not inaccessible.has_permission?(users(:one), :read)
    # The first index visit lazily creates the user's Inbox, which claims the
    # next sequence value. Reserve an id well past it so it stays missing.
    missing_id = Creative.maximum(:id) + 1_000

    [ inaccessible.id, missing_id ].each do |id|
      [ {}, { "Turbo-Frame" => "creative-workspace-content" } ].each do |headers|
        get creatives_path(id: id), headers: headers

        assert_response :success
        assert_not Creative.exists?(missing_id)
        assert_select "#creative-overflow-menu [data-creative-move-id]", count: 0
      end
    end
  end

  test "header move action is hidden on the actual root route" do
    [ {}, { id: "" } ].each do |params|
      [ {}, { "Turbo-Frame" => "creative-workspace-content" } ].each do |headers|
        get creatives_path, params: params, headers: headers

        assert_response :success
        assert_select "#creative-overflow-menu [data-creative-move-id]", count: 0
        assert_select "#creative-overflow-menu #select-creative-btn", count: 1
      end
    end
  end

  test "archived parent retains a selection-only header action for active children" do
    parent = Creative.create!(user: users(:one), description: "Archived parent", archived_at: Time.current)
    child = Creative.create!(user: users(:one), parent: parent, description: "Active child")
    assert_not child.archived?

    [ {}, { "Turbo-Frame" => "creative-workspace-content" } ].each do |headers|
      get creatives_path(id: parent.id, show_archived: true), headers: headers

      assert_response :success
      assert_select "#creative-overflow-menu [data-creative-move-id='']", count: 1
      assert_select "#creative-overflow-menu [data-creative-move-id=?]", parent.id.to_s, count: 0
    end
  end

  test "header move capability respects registered read-only sources and their linked shells" do
    source_type = "header_move_read_only_source"
    Creative.register_read_only_source(source_type)
    source = Creative.create!(user: users(:one), description: "Managed source",
      data: { "source" => { "type" => source_type } })
    linked = Creative.create!(user: users(:one), origin: source)
    writable = Creative.create!(user: users(:one), description: "Writable source")

    [ [ source, false ], [ linked, false ], [ writable, true ] ].each do |creative, can_move|
      assert creative.has_permission?(users(:one), :write)
      get creatives_path(id: creative.id)

      assert_response :success
      assert_select "#creative-overflow-menu [data-creative-move-id=?][data-creative-move-writable=?]",
        creative.id.to_s, can_move.to_s, count: 1
    end
  ensure
    Creative.read_only_source_types.delete(source_type)
  end

  test "index renders an empty-state template outside the client-rendered tree" do
    # The tree is client-rendered and every load wipes #creatives, so the empty
    # state cannot be server-rendered into the container. The template is the copy
    # showEmptyState() / restoreTreeEmptyState() clone from once the tree is known
    # to be empty.
    get creatives_path(id: creatives(:root_parent).id)

    assert_response :success
    assert_select "template#creatives-empty-state-template", count: 1
    assert_select "#creatives template#creatives-empty-state-template", count: 0
    template = css_select("template#creatives-empty-state-template").first
    assert_includes template.to_html, "data-creatives-empty-state"
    # The plain "no sub-creatives" sentence was replaced by the empty-state card;
    # its heading is what the placeholder carries now.
    assert_includes template.to_html, I18n.t("collavre.creatives.index.empty_state_heading_sub")
  end

  test "index no longer passes empty-state markup as a controller value" do
    get creatives_path(id: creatives(:root_parent).id)

    assert_response :success
    assert_nil css_select("#creatives").first["data-creatives--tree-empty-html-value"]
  end

  test "index allows public access by default" do
    sign_out
    get creatives_path
    assert_response :success
  end

  test "index requires login when system setting enabled" do
    SystemSetting.create!(key: "creatives_login_required", value: "true")
    sign_out

    get creatives_path
    assert_redirected_to new_session_path
  end

  test "create returns the row markup with the chat button so a new row can open chat at once" do
    parent = Creative.create!(user: users(:one), description: "Parent")

    post creatives_path, params: { creative: { parent_id: parent.id, description: "Fresh" } }, as: :json

    assert_response :success
    body = JSON.parse(response.body)
    created = Creative.find(body["id"])
    fragment = Nokogiri::HTML.fragment(body["progress_html"])
    button = fragment.at_css('button[name="show-comments-btn"]')
    assert button, "expected the chat button in the create response"
    assert_equal created.id.to_s, button["data-creative-id"]
  end

  test "create rejects an invalid creative with its errors" do
    assert_no_difference -> { Creative.count } do
      post creatives_path, params: { creative: { description: "Bad", progress: 2 } }, as: :json
    end

    assert_response :unprocessable_entity
    assert_predicate JSON.parse(response.body)["errors"], :present?
  end
end
