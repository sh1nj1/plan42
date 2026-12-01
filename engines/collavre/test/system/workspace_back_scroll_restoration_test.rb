require_relative "../application_system_test_case"

class WorkspaceBackScrollRestorationTest < ApplicationSystemTestCase
  MAIN = ".creative-workspace-shell > main".freeze
  SCROLL_TOP = 1500

  setup do
    @user = User.create!(
      email: "workspace-back-scroll@example.com",
      password: SystemHelpers::PASSWORD,
      name: "Workspace Back Scroll",
      email_verified_at: Time.current,
      notifications_enabled: false,
      creative_workspace_enabled: true
    )
    @parent = Creative.create!(description: "Scroll parent", user: @user)
    @children = Array.new(60) do |index|
      Creative.create!(description: "Scroll item #{index}", user: @user, parent: @parent, sequence: index)
    end
  end

  test "Back restores the workspace main scroll position on desktop" do
    resize_window_to(1280, 900)
    sign_in_via_ui(@user)

    open_list_scrolled_to { |top| page.execute_script("document.querySelector('#{MAIN}').scrollTop = #{top}") }

    assert_restored_after_round_trip { page.evaluate_script("document.querySelector('#{MAIN}').scrollTop") }
  end

  test "Back restores the workspace main scroll position when the page is not cached" do
    resize_window_to(1280, 900)
    sign_in_via_ui(@user)

    open_list_scrolled_to { |top| page.execute_script("document.querySelector('#{MAIN}').scrollTop = #{top}") }

    # Without a snapshot Turbo refetches the page and the tree loads its rows
    # asynchronously after the restore render.
    assert_restored_after_round_trip(before_back: -> { page.execute_script("Turbo.cache.clear()") }) do
      page.evaluate_script("document.querySelector('#{MAIN}').scrollTop")
    end
  end

  test "Back restores the window scroll position on mobile" do
    resize_window_to(390, 844)
    sign_in_via_ui(@user)

    open_list_scrolled_to { |top| page.execute_script("window.scrollTo(0, #{top})") }

    assert_restored_after_round_trip { page.evaluate_script("window.scrollY") }
  end

  test "Back restores the window scroll position on mobile when the page is not cached" do
    resize_window_to(390, 844)
    sign_in_via_ui(@user)

    open_list_scrolled_to { |top| page.execute_script("window.scrollTo(0, #{top})") }

    assert_restored_after_round_trip(before_back: -> { page.execute_script("Turbo.cache.clear()") }) do
      page.evaluate_script("window.scrollY")
    end
  end

  private

  def open_list_scrolled_to
    visit collavre.creatives_path(id: @parent.id)
    assert_selector "creative-tree-row", minimum: 60, wait: 10
    yield SCROLL_TOP
    @target = @children.find { |child| row_below_fold?(child) }
  end

  def row_below_fold?(child)
    page.evaluate_script(<<~JS)
      document.querySelector('creative-tree-row[creative-id="#{child.id}"]').getBoundingClientRect().top > 200
    JS
  end

  def assert_restored_after_round_trip(before_back: nil, &scroll_position)
    assert_operator scroll_position.call, :>=, SCROLL_TOP - 1

    page.execute_script("document.addEventListener('turbo:load', () => { window.__workspaceVisitLoaded = true }, { once: true })")
    find("creative-tree-row[creative-id='#{@target.id}'] .creative-content").click
    assert_current_path collavre.creatives_path(id: @target.id), wait: 10
    # The frame swaps content before Turbo finishes the advance visit; going
    # back in between would race that visit rather than test restoration.
    wait_until { page.evaluate_script("window.__workspaceVisitLoaded === true") }

    before_back&.call
    page.go_back
    assert_current_path collavre.creatives_path(id: @parent.id), wait: 10
    assert_selector "creative-tree-row[creative-id='#{@target.id}']", wait: 10
    wait_until { scroll_position.call >= SCROLL_TOP - 1 }
    assert_in_delta SCROLL_TOP, scroll_position.call, 1
  end

  def wait_until(timeout: 5)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    sleep 0.05 until yield || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
  end
end
