require "test_helper"
require_relative "support/system_helpers"
require_relative "support/html5_dnd_helpers"
require_relative "support/system_drag_helper"
require "tmpdir"
require "fileutils"
require "securerandom"

require_relative "support/system_test_chrome_locator"

# Rails preloads Chrome with its own service before applying driver options.
Selenium::WebDriver::Chrome::Service.driver_path = -> { SystemTestChromeLocator.chromedriver_path }

at_exit { SystemTestChromeLocator.cleanup_temp_dirs }

BUILD_CHROME_DRIVER = lambda do |app, extra_arguments|
  options = Selenium::WebDriver::Chrome::Options.new
  # Match the English translations used by system test assertions.
  options.add_preference("intl.accept_languages", "en-US,en")
  # Browser-owned password prompts can intercept WebDriver input after fixture logins.
  options.add_preference("credentials_enable_service", false)
  options.add_preference("profile.password_manager_enabled", false)
  options.add_preference("profile.password_manager_leak_detection", false)
  options.add_argument "--headless"
  options.add_argument "--disable-gpu"
  options.add_argument "--no-sandbox"
  options.add_argument "--disable-dev-shm-usage"
  options.add_argument "--window-size=1920,1080"
  extra_arguments.each { |argument| options.add_argument argument }
  user_data_dir = File.join(Dir.tmpdir, "chrome-profile-#{SecureRandom.uuid}")
  FileUtils.mkdir_p(user_data_dir)
  options.add_argument "--user-data-dir=#{user_data_dir}"
  SystemTestChromeLocator.register_temp_dir(user_data_dir)
  chrome_binary = SystemTestChromeLocator.chrome_binary
  options.binary = chrome_binary if chrome_binary
  driver_options = { browser: :chrome, options: options }
  driver_options[:service] = SystemTestChromeLocator.chrome_service

  Capybara::Selenium::Driver.new(app, **driver_options)
end

Capybara.register_driver(:custom_headless_chrome) { |app| BUILD_CHROME_DRIVER.call(app, []) }

# A headless run inherits whatever pointer the host reports, and CI runners
# report none — `@media (hover: hover)` rules would silently never apply there.
# Blink settings pin a fine, hovering pointer (hover types: 1 none, 2 hover;
# pointer types: 1 none, 2 coarse, 4 fine) so tests covering hover-revealed UI
# see what a desktop browser sees. DevTools touch emulation still overrides it
# per test, which is how the touch branch is covered.
Capybara.register_driver(:hovering_pointer_headless_chrome) do |app|
  BUILD_CHROME_DRIVER.call(
    app,
    [ "--blink-settings=availableHoverTypes=2,primaryHoverType=2,availablePointerTypes=4,primaryPointerType=4" ]
  )
end

# Model a mouse-primary device that also has a touchscreen.
Capybara.register_driver(:hybrid_pointer_headless_chrome) do |app|
  BUILD_CHROME_DRIVER.call(
    app,
    [ "--blink-settings=availableHoverTypes=2,primaryHoverType=2,availablePointerTypes=6,primaryPointerType=4" ]
  )
end

DRIVER_ENV_KEY = "SYSTEM_TEST_DRIVER".freeze

class ApplicationSystemTestCase < ActionDispatch::SystemTestCase
  include SystemHelpers
  include SystemDragHelper
  include Html5DndHelpers

  # The PC-agent guide starts once onboarding is done, which backfill decides
  # for most fixture users; its bar would then slide in and shift the pages
  # these tests drive. Tests that cover the guide can re-register it.
  setup do
    Collavre::NoticeRegistry.group(Collavre::OnboardingNotices::LOCAL_AGENT_GROUP)
                            .each { |notice| Collavre::NoticeRegistry.unregister(notice.key) }
  end

  teardown do
    Collavre::OnboardingNotices.register_local_agent
  end

  # Helper to access engine routes
  def collavre
    Collavre::Engine.routes.url_helpers
  end

  # Helper to access main app routes (for host app specific routes)
  def main_app
    Rails.application.routes.url_helpers
  end

  driver_name = ENV.fetch(DRIVER_ENV_KEY, "custom_headless_chrome")
  unless %w[custom_headless_chrome hovering_pointer_headless_chrome chrome].include?(driver_name)
    raise ArgumentError, "Unsupported SYSTEM_TEST_DRIVER: #{driver_name}. Use a configured local Chrome driver."
  end

  if driver_name == "chrome"
    driven_by :selenium, using: :chrome, screen_size: [ 1920, 1080 ],
              options: { service: SystemTestChromeLocator.chrome_service } do |options|
      options.add_preference("intl.accept_languages", "en-US,en")
      chrome_binary = SystemTestChromeLocator.chrome_binary
      options.binary = chrome_binary if chrome_binary
    end
  else
    driven_by driver_name.to_sym
  end
end
