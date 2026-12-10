require "test_helper"

class CreativesControllerSlideViewTest < ActionDispatch::IntegrationTest
  setup do
    @owner = User.create!(email: "slide_owner@example.com", password: TEST_PASSWORD, name: "Slide Owner")
    sign_in_as(@owner, password: TEST_PASSWORD)

    Current.set(user: @owner) do
      @root = Creative.create!(user: @owner, description: "Slide Root")
      # Build a small but non-trivial tree:
      #   root
      #     a (sequence implicit)
      #       a1
      #       a2
      #     b
      #       b1
      @a = Creative.create!(user: @owner, parent: @root, description: "a")
      @b = Creative.create!(user: @owner, parent: @root, description: "b")
      @a1 = Creative.create!(user: @owner, parent: @a, description: "a1")
      @a2 = Creative.create!(user: @owner, parent: @a, description: "a2")
      @b1 = Creative.create!(user: @owner, parent: @b, description: "b1")
    end
    Creative.rebuild!
  end

  test "presentation formatting survives both parent and slide views" do
    @root.update!(description: '<div class="ppt-slide" data-ppt-slide="1" data-ppt-format="{&quot;fill&quot;:&quot;#222222&quot;}">Slide</div>')
    [ collavre.creatives_path(id: @root.id), collavre.slide_view_creative_path(@root) ].each do |path|
      get path
      assert_response :success
      page = Nokogiri::HTML.fragment(response.body)
      assert_equal({ "fill" => "#222222" }, JSON.parse(page.at_css(".ppt-slide")["data-ppt-format"]))
    end
  end

  test "the slide is a plain block the slide layout arranges, whatever its depth" do
    [ @root, @a, @a1 ].each do |creative|
      get collavre.slide_view_creative_path(creative)
      assert_response :success
      assert_select "#slide-content > div.creative-content", count: 1
      assert_select "#slide-content > h1, #slide-content > h2, #slide-content > h3", count: 0
    end
  end

  test "a deck's slide view offers the approval controls" do
    get collavre.slide_view_creative_path(@root)
    assert_select "#slide-approval", count: 0

    @root.update_column(:data, { "kind" => "deck" })
    get collavre.slide_view_creative_path(@root)
    assert_select "#slide-approval[data-url=?][data-deck-id=?]", collavre.pdd_approval_creative_path(@root), @root.id.to_s do
      assert_select "#slide-approve-toggle[hidden]"
    end
    assert_select "#slide-approval[data-rate-label=?]", "%{approved}/%{total} approved"
  end

  test "chevron paging buttons sit at the two ends of the slide view controls" do
    get collavre.slide_view_creative_path(@root)
    controls = Nokogiri::HTML.fragment(response.body).css("#slide-controls > *")
    assert_equal "slide-prev", controls.first["id"]
    assert_equal "slide-next", controls.last["id"]
    assert_select "button#slide-prev.slide-nav[disabled][aria-label=?] svg", "Previous slide"
    assert_select "button#slide-next.slide-nav[aria-label=?] svg", "Next slide"

    last = Nokogiri::HTML.fragment(response.body).at_css("#slide-view")["data-slide-ids"].split(",").length - 1
    get collavre.slide_view_creative_path(@root, slide: last)
    assert_select "#slide-next[disabled]"
    assert_select "#slide-prev[disabled]", count: last.zero? ? 1 : 0
  end

  test "the PDD button sits in the slide view controls, right after the chat button" do
    get collavre.slide_view_creative_path(@root)
    controls = Nokogiri::HTML.fragment(response.body).css("#slide-controls > button").map { |button| button["id"] }
    assert_equal %w[slide-prev slide-chat-toggle slide-pdd-start slide-next], controls
    assert_select "#slide-pdd-start[data-creatives--pdd-start-url-value=?]", collavre.pdd_start_creative_path(@root)

    # The creative list itself carries no PDD button.
    get collavre.creatives_path(id: @root.id)
    assert_select "#slide-pdd-start, .pdd-start-btn", count: 0

    @root.update_column(:data, { "kind" => "deck" })
    get collavre.slide_view_creative_path(@root)
    assert_select "#slide-pdd-start", count: 0
  end

  test "readers get no PDD button in the slide view" do
    reader = User.create!(email: "slide_reader@example.com", password: TEST_PASSWORD, name: "Slide Reader")
    Collavre::CreativeShare.create!(creative: @root, user: reader, permission: :feedback, shared_by: @owner)
    sign_in_as(reader, password: TEST_PASSWORD)

    get collavre.slide_view_creative_path(@root)
    assert_response :success
    assert_select "#slide-chat-toggle"
    assert_select "#slide-pdd-start", count: 0
  end

  test "a topic_id opens the slide chat on that topic" do
    get collavre.slide_view_creative_path(@root, topic_id: 42)
    assert_select "#slide-chat[data-open-on-load=true][data-src=?]",
                  collavre.fullscreen_creative_comments_path(@root, slide_chat: 1, topic_id: 42)

    get collavre.slide_view_creative_path(@root)
    assert_select "#slide-chat[data-open-on-load]", count: 0
    assert_select "#slide-chat[data-src=?]", collavre.fullscreen_creative_comments_path(@root, slide_chat: 1)
  end

  test "slide_view renders successfully" do
    get collavre.slide_view_creative_path(@root)
    assert_response :success
    assert_select 'link[rel="stylesheet"][href*="collavre/attachment_card"]', count: 1
    assert_select 'script[type="module"][src*="slide_view"]', count: 1
    assert_select "body.creative-description-justified"
  end

  test "slide_view lists each slide's parent within the deck" do
    get collavre.slide_view_creative_path(@root)

    assert_response :success
    view = Nokogiri::HTML.fragment(response.body).at_css("#slide-view")
    slide_ids = view["data-slide-ids"].split(",")
    parent_ids = view["data-slide-parent-ids"].split(",", -1)
    assert_equal [ @root, @a, @a1, @a2, @b, @b1 ].map { |c| c.id.to_s }, slide_ids
    assert_equal [ "", @root.id, @a.id, @a.id, @root.id, @b.id ].map(&:to_s), parent_ids
  end

  test "slide_view.json lists the slides for an open slide view to refetch" do
    get collavre.slide_view_creative_path(@root, format: :json)

    assert_response :success
    body = response.parsed_body
    assert_equal [ @root, @a, @a1, @a2, @b, @b1 ].map(&:id), body["slide_ids"]
    assert_equal [ nil, @root.id, @a.id, @a.id, @root.id, @b.id ], body["slide_parent_ids"]

    stranger = User.create!(email: "slide_stranger@example.com", password: TEST_PASSWORD, name: "Slide Stranger")
    sign_in_as(stranger, password: TEST_PASSWORD)
    get collavre.slide_view_creative_path(@root, format: :json)
    assert_response :forbidden
  end

  test "slide_view offers the deck chat to users who can comment" do
    get collavre.slide_view_creative_path(@root)

    assert_response :success
    assert_select "button#slide-chat-toggle[aria-controls=slide-chat][aria-expanded=false]"
    assert_select "button#slide-chat-toggle svg.comment-icon", count: 1
    assert_select "aside#slide-chat[hidden]" do |panels|
      panel = panels.first
      assert_equal collavre.fullscreen_creative_comments_path(@root, slide_chat: 1), panel["data-src"]
      assert_equal "Slide %{number}", panel["data-slide-label"]
      # Review / Ask labels for a selection in the slide (modules/slide_selection).
      assert_equal I18n.t("collavre.comments.review_button"), panel["data-review-button-text"]
      assert_equal I18n.t("collavre.comments.ask_button"), panel["data-ask-button-text"]
      assert_equal I18n.t("collavre.comments.review_button_hint"), panel["data-review-button-hint"]
      assert_equal I18n.t("collavre.comments.ask_button_hint"), panel["data-ask-button-hint"]
    end
    # The divider that resizes the chat beside the slide (modules/slide_chat_resize).
    assert_select "#slide-chat .slide-chat-divider[role=separator][tabindex='0'][aria-orientation=vertical]" do |dividers|
      assert_equal I18n.t("collavre.creatives.slide_view.resize_chat"), dividers.first["aria-label"]
      assert_equal I18n.t("collavre.creatives.slide_view.resize_chat_hint"), dividers.first["title"]
    end
  end

  test "slide_view hides the deck chat from read-only viewers" do
    viewer = User.create!(email: "slide_viewer@example.com", password: TEST_PASSWORD, name: "Slide Viewer")
    CreativeShare.create!(creative: @root, user: viewer, permission: :read)
    sign_in_as(viewer, password: TEST_PASSWORD)

    get collavre.slide_view_creative_path(@root)

    assert_response :success
    assert_select "#slide-chat-toggle", count: 0
    assert_select "#slide-chat", count: 0
  end

  test "slide_view omits justification class when the preference is disabled" do
    @owner.update!(justify_creative_descriptions: false)

    get collavre.slide_view_creative_path(@root)

    assert_response :success
    assert_select "body.creative-description-justified", count: 0
  end

  test "build_slide_ids returns the same DFS-by-sequence order as a recursive walk" do
    controller = build_controller_for(@root)
    Current.set(user: @owner) do
      controller.send(:build_slide_ids, @root)
    end
    actual_ids = controller.instance_variable_get(:@slide_ids)

    expected_ids = recursive_reference_walk(@root, @owner)
    assert_equal expected_ids, actual_ids
  end

  test "build_slide_ids handles linked children via origin" do
    other = User.create!(email: "slide_other@example.com", password: TEST_PASSWORD, name: "Other")
    origin = nil
    origin_child = nil
    Current.set(user: other) do
      origin = Creative.create!(user: other, description: "origin")
      origin_child = Creative.create!(user: other, parent: origin, description: "origin_child")
    end
    CreativeShare.create!(creative: origin, user: @owner, permission: :read)

    linked = nil
    Current.set(user: @owner) do
      linked = Creative.create!(user: @owner, origin: origin, description: "linked")
    end
    Creative.rebuild!

    controller = build_controller_for(linked)
    Current.set(user: @owner) do
      controller.send(:build_slide_ids, linked)
    end
    actual_ids = controller.instance_variable_get(:@slide_ids)

    expected_ids = recursive_reference_walk(linked, @owner)
    assert_equal expected_ids, actual_ids
    assert_includes actual_ids, origin_child.id
  end

  test "build_slide_ids issues a bounded number of queries regardless of tree size" do
    # Add a wider, deeper tree to amplify any per-node query cost.
    Current.set(user: @owner) do
      4.times do |i|
        node = Creative.create!(user: @owner, parent: @b1, description: "deep-#{i}")
        4.times do |j|
          Creative.create!(user: @owner, parent: node, description: "deep-#{i}-#{j}")
        end
      end
    end
    Creative.rebuild!

    controller = build_controller_for(@root)

    queries = []
    callback = ->(_n, _s, _f, _id, payload) {
      sql = payload[:sql]
      next if payload[:name] == "SCHEMA"
      next if sql.start_with?("BEGIN", "COMMIT", "SAVEPOINT", "RELEASE", "ROLLBACK")
      queries << sql
    }
    Current.set(user: @owner) do
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        controller.send(:build_slide_ids, @root)
      end
    end

    # Generous upper bound: O(depth) queries plus a few permission lookups.
    # The pre-fix recursion grew linearly with node count and would blow past
    # this for the ~14-node tree above (>= 28 queries).
    assert_operator queries.size, :<=, 25,
      "expected bounded query count, got #{queries.size}:\n#{queries.join("\n")}"
  end

  private

  def build_controller_for(creative)
    controller = Collavre::CreativesController.new
    controller.instance_variable_set(:@creative, creative)
    controller.instance_variable_set(:@slide_ids, [])
    controller
  end

  # Mirrors the pre-fix implementation so we can assert that the optimized
  # version produces an identical result.
  def recursive_reference_walk(root, user)
    ids = []
    visit = ->(node) {
      return unless node.has_permission?(user, :read)
      ids << node.id
      children = node.children.order(:sequence).to_a
      if node.origin_id.present?
        Current.set(user: user) do
          linked = node.linked_children
          children = (children + linked).uniq.sort_by(&:sequence)
        end
      end
      children.each { |c| visit.call(c) }
    }
    Current.set(user: user) do
      visit.call(root)
    end
    ids
  end
end
