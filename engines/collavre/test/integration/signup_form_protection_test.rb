require "test_helper"

class SignupFormProtectionTest < ActionDispatch::IntegrationTest
  test "a filled hidden field blocks registration and email" do
    signup = signup_form_params
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_select "[hidden] input[type='text'][name='company_website'][autocomplete='off'][tabindex='-1']"

    assert_signup_blocked(signup.merge(company_website: "example.com", invite_token: "invite"))
    assert_redirected_to new_user_path(invite_token: "invite")
  end

  test "a form submitted in half a second is rejected" do
    issued_at = Time.current.change(usec: 0)
    travel_to(issued_at) { get new_user_path }
    signup = signup_form_fields
    travel_to(issued_at + 0.5.seconds, with_usec: true) { assert_signup_blocked(signup) }
  end

  test "an untouched form is accepted at the minimum age and cannot be reused after signup" do
    issued_at = Time.current.change(usec: 0)
    travel_to(issued_at) { get new_user_path }
    signup = signup_form_fields

    travel_to(issued_at + 1.second) do
      assert_difference("User.count", 1) do
        post users_path, params: signup.merge(user: user_attributes)
      end
      assert_redirected_to new_session_path

      assert_signup_blocked(signup.merge(user: user_attributes.merge(email: "another@example.com")))
    end
  end

  test "a validation error keeps the form eligible for retry" do
    signup = signup_form_params
    assert_no_difference("User.count") do
      post users_path, params: signup.merge(user: user_attributes.merge(password_confirmation: "mismatch"))
    end
    assert_response :unprocessable_entity

    assert_difference("User.count", 1) do
      post users_path, params: signup_form_fields.merge(user: user_attributes)
    end
  end

  test "missing invalid and other session tokens are rejected" do
    signup = signup_form_params
    assert_signup_blocked(signup.except(:company_website))
    assert_signup_blocked(signup.except(:signup_form_token))
    assert_signup_blocked(signup.merge(signup_form_token: "invalid"))
    assert_signup_blocked(signup.merge(signup_form_token: { bad: "shape" }))

    reset!
    signup_form_params
    assert_signup_blocked(signup)
  end

  private

  def assert_signup_blocked(params)
    assert_no_difference([ "User.count", "Creative.count", "ActionMailer::Base.deliveries.size" ]) do
      post users_path, params: { user: user_attributes }.merge(params)
    end
    assert_response :see_other
    assert_equal I18n.t("collavre.users.new.retry_sign_up"), flash[:alert]
  end

  def user_attributes
    { email: "protected-signup@example.com", name: "Test User",
      password: TEST_PASSWORD, password_confirmation: TEST_PASSWORD }
  end
end
