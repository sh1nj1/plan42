require_relative "../application_system_test_case"

class CreativeTouchActionsTest < ApplicationSystemTestCase
  driven_by :hovering_pointer_headless_chrome

  setup do
    @user = User.create!(email: "touch-actions@example.com", password: SystemHelpers::PASSWORD,
      name: "Touch Actions", email_verified_at: Time.current, notifications_enabled: false)
    @parent = Creative.create!(description: "Touch parent", user: @user)
    @creative = Creative.create!(description: "Touch target", user: @user, parent: @parent)
    @child = Creative.create!(description: "Touch child", user: @user, parent: @creative)
    resize_window_to
    sign_in_via_ui(@user)
    visit collavre.creatives_path(id: @parent.id)
    assert_selector row
  end

  teardown do
    page.driver.browser.execute_cdp("Emulation.clearDeviceMetricsOverride")
    page.driver.browser.execute_cdp("Emulation.setTouchEmulationEnabled", enabled: false)
  end

  [ 390, 1024 ].each do |width|
    test "touch actions work with one tap at #{width}px" do
      emulate_touch(width)
      tap("#{row} .comments-btn")
      assert_selector "#comments-popup", visible: :visible

      visit collavre.creatives_path(id: @parent.id)
      tap("#{row} .creative-toggle-btn")
      assert_selector "#creative-#{@child.id}", visible: :visible
      tap("#{row} .creative-toggle-btn")
      assert_no_selector "#creative-#{@child.id}", visible: :visible

      if width <= 768
        assert_equal "0px", find("#{row} .edit-inline-btn", visible: :all).style("max-width").fetch("max-width")
        tap("#{row} .creative-content", swipe: 80)
        assert_selector "#{row} .creative-row.show-edit"
        wait_for_edit_button_transition
      end
      tap("#{row} .edit-inline-btn")
      assert_selector "#inline-edit-form-element", visible: :visible
    end

    test "touch hover does not reveal hidden row controls at #{width}px" do
      emulate_touch(width)
      before = control_visibility
      find("#{row} .creative-content").hover
      assert_equal before, control_visibility
      assert_equal "visible", before.fetch(".creative-toggle-btn")
      assert_equal "visible", before.fetch(".comments-btn")
    end
  end

  test "pointer hover preserves the expected row actions" do
    page.driver.browser.action.move_to_location(0, 0).perform
    assert_equal initial_visibility, control_visibility.fetch(".edit-inline-btn")
    assert_equal initial_visibility, control_visibility.fetch(".comments-btn")
    find("#{row} .creative-content").hover
    assert_equal "visible", control_visibility.fetch(".edit-inline-btn")
    assert_equal "visible", control_visibility.fetch(".comments-btn")
  end

  test "pointer hover adds a left accent while preserving the row background" do
    element = find("#{row} .creative-row")
    page.driver.browser.action.move_to_location(0, 0).perform
    background = element.style("background-color")
    assert_equal "none", element.style("box-shadow").fetch("box-shadow")

    find("#{row} .creative-content").hover

    assert_equal background, element.style("background-color")
    assert_match(/ 3px 0px 0px 0px inset\z/, element.style("box-shadow").fetch("box-shadow"))

    page.driver.browser.action.move_to_location(0, 0).perform
    assert_equal "none", element.style("box-shadow").fetch("box-shadow")
  end

  private

  def initial_visibility
    "hidden"
  end

  def row
    "#creative-#{@creative.id}"
  end

  def emulate_touch(width)
    page.driver.browser.execute_cdp("Emulation.setTouchEmulationEnabled", enabled: true, maxTouchPoints: 5)
    page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride",
      width: width, height: 900, deviceScaleFactor: 1, mobile: true)
    assert page.evaluate_script("matchMedia('(hover: none)').matches")
  end

  # Dispatch an actual touch sequence, not WebDriver's mouse click.
  def tap(selector, swipe: 0)
    element = find(selector)
    # The row can be replaced while scrolling settles. Let Capybara reload
    # the target if it goes stale before the touch sequence starts.
    point = element.synchronize do
      element.scroll_to(:center)
      wait_for_touch_frame
      touch_point(element)
    end
    page.driver.browser.execute_cdp("Input.dispatchTouchEvent", type: "touchStart", touchPoints: [ point ])
    if swipe.positive?
      point["x"] += swipe
      page.driver.browser.execute_cdp("Input.dispatchTouchEvent", type: "touchMove", touchPoints: [ point ])
      # Allow Chrome to process the move in a rendering frame before ending
      # the gesture, rather than dispatching both in the same frame.
      wait_for_touch_frame
    end
    page.driver.browser.execute_cdp("Input.dispatchTouchEvent", type: "touchEnd", touchPoints: [])
  end

  def touch_point(element)
    page.evaluate_script(<<~JS, element)
      ((element) => {
        const rect = element.getBoundingClientRect();
        return { x: rect.x + rect.width / 2, y: rect.y + rect.height / 2 };
      })(arguments[0])
    JS
  end

  # The swipe reveals the button immediately, but its tap coordinates
  # keep moving until the CSS transitions finish.
  def wait_for_edit_button_transition
    button = find("#{row} .edit-inline-btn")
    page.evaluate_async_script(<<~JS, button)
      const [button, done] = arguments;
      button.getBoundingClientRect();
      const transitions = button.getAnimations().filter(animation => animation instanceof CSSTransition);
      Promise.allSettled(transitions.map(transition => transition.finished)).then(() => done());
    JS
  end

  def wait_for_touch_frame
    page.evaluate_async_script(<<~JS)
      const done = arguments[0];
      requestAnimationFrame(() => requestAnimationFrame(() => done()));
    JS
  end

  def control_visibility
    page.evaluate_script(<<~JS, row)
      Object.fromEntries(['.edit-inline-btn', '.creative-toggle-btn', '.comments-btn'].map(selector => {
        const element = document.querySelector(arguments[0]).querySelector(selector);
        return [selector, getComputedStyle(element).visibility];
      }))
    JS
  end
end

class CreativeHybridTouchActionsTest < CreativeTouchActionsTest
  driven_by :hybrid_pointer_headless_chrome

  private

  def initial_visibility
    "visible"
  end

  def emulate_touch(width)
    page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride",
      width: width, height: 900, deviceScaleFactor: 1, mobile: false)
    assert page.evaluate_script("matchMedia('(hover: hover)').matches")
    assert page.evaluate_script("matchMedia('(pointer: fine)').matches")
    assert page.evaluate_script("matchMedia('(any-pointer: coarse)').matches")
  end
end
