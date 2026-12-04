require "test_helper"

class UserThemeTest < ActiveSupport::TestCase
  setup do
    @user = users(:one)
  end

  test "dark? returns true for dark background" do
    theme = @user.user_themes.create!(name: "Dark", variables: { "--surface-bg" => "#1a1a2e" })
    assert theme.dark?
  end

  test "dark? returns false for light background" do
    theme = @user.user_themes.create!(name: "Light", variables: { "--surface-bg" => "#f5f5f5" })
    assert_not theme.dark?
  end

  test "dark? returns false for mid-brightness (50% boundary)" do
    theme = @user.user_themes.create!(name: "Mid", variables: { "--surface-bg" => "#808080" })
    assert_not theme.dark?
  end

  test "dark? returns false when surface-bg is missing" do
    theme = @user.user_themes.create!(name: "No BG", variables: { "--color-brand" => "#ff0000" })
    assert_not theme.dark?
  end

  test "dark? returns false for non-hex format" do
    theme = @user.user_themes.create!(name: "OKLCH", variables: { "--surface-bg" => "oklch(50% 0.1 200)" })
    assert_not theme.dark?
  end
  test "safe_variables keeps color values and drops unsafe declarations" do
    theme = @user.user_themes.create!(name: "Mixed", variables: {
      "--surface-bg" => "#ffffff",
      "--surface-nav" => "oklch(50% 0.1 200)",
      "--text-muted" => "rgba(0, 0, 0, 0.5)",
      "--creative-h1-size" => "calc(1rem + 2px)",
      "--creative-loading-emojis" => "🌱 🌿 🍀",
      "--color-link" => "url(https://attacker.example/x.png)",
      "--color-brand" => "image-set(\"x.png\" 1x)",
      "--color-active" => "red;position:fixed",
      "--color-danger" => "\\75 rl(x)",
      "--color-warning" => "@import x",
      "not-a-custom-property" => "#000000",
      "--color-success" => 123
    })

    assert_equal(
      {
        "--surface-bg" => "#ffffff",
        "--surface-nav" => "oklch(50% 0.1 200)",
        "--text-muted" => "rgba(0, 0, 0, 0.5)",
        "--creative-h1-size" => "calc(1rem + 2px)",
        "--creative-loading-emojis" => "🌱 🌿 🍀"
      },
      theme.safe_variables
    )
  end
end
