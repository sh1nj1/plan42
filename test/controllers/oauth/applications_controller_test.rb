require "test_helper"

module Oauth
  class ApplicationsControllerTest < ActionDispatch::IntegrationTest
    # Included by default in test_helper.rb: include IntegrationAuthHelper

    setup do
      @user = users(:one)
      sign_in_as @user, password: "password", follow_redirect: true
      @application = Doorkeeper::Application.create!(name: "Test App", redirect_uri: "urn:ietf:wg:oauth:2.0:oob", owner: @user, confidential: true, scopes: "public write")
    end

    test "should get index" do
      get oauth_applications_url
      assert_response :success
    end

    test "should get edit for own application" do
      get edit_oauth_application_url(@application)
      assert_response :success
    end

    test "should update own application" do
      patch oauth_application_url(@application), params: { doorkeeper_application: { name: "Renamed App" } }
      assert_redirected_to oauth_application_url(@application)
      assert_equal "Renamed App", @application.reload.name
    end

    test "should destroy own application" do
      assert_difference("Doorkeeper::Application.count", -1) do
        delete oauth_application_url(@application)
      end
      assert_redirected_to oauth_applications_url
    end

    test "should not edit, update or destroy another user's application" do
      other_app = Doorkeeper::Application.create!(name: "Other App", redirect_uri: "urn:ietf:wg:oauth:2.0:oob", owner: users(:two))

      get edit_oauth_application_url(other_app)
      assert_response :not_found

      patch oauth_application_url(other_app), params: { doorkeeper_application: { name: "Hijacked" } }
      assert_response :not_found
      assert_equal "Other App", other_app.reload.name

      assert_no_difference("Doorkeeper::Application.count") do
        delete oauth_application_url(other_app)
      end
      assert_response :not_found
    end



    test "should create access token with default expiration" do
      assert_difference("Doorkeeper::AccessToken.count") do
        post create_access_token_oauth_application_url(@application), params: { expiration_type: "1_month" }
      end

      token = Doorkeeper::AccessToken.last
      assert_equal @application.id, token.application_id
      assert_equal @user.id, token.resource_owner_id
      # Default expiration is 1 month (approx 30 days)
      assert_in_delta 1.month.to_i, token.expires_in, 10
    end

    test "should create access token with custom expiration" do
      post create_access_token_oauth_application_url(@application), params: { expiration_type: "custom", expires_in_days: "10" }
      token = Doorkeeper::AccessToken.last
      assert_in_delta 10.days.to_i, token.expires_in, 10
    end

    test "should create access token with never expires" do
      post create_access_token_oauth_application_url(@application), params: { expiration_type: "never" }
      token = Doorkeeper::AccessToken.last
      assert_nil token.expires_in
    end

    test "should respect application scopes" do
      # Application has scopes "public write"
      # Controller logic should assign these scopes
      post create_access_token_oauth_application_url(@application), params: { expiration_type: "1_month" }
      token = Doorkeeper::AccessToken.last
      assert_equal "public write", token.scopes.to_s
    end

    test "should destroy access token" do
      token = Doorkeeper::AccessToken.create!(application: @application, resource_owner_id: @user.id, scopes: "public")

      assert_difference("Doorkeeper::AccessToken.count", 0) do # Doesn't delete record, just revokes
        delete destroy_access_token_oauth_application_url(@application, token_id: token.id)
      end

      token.reload
      assert token.revoked?
      assert_redirected_to oauth_application_url(@application)
    end

    test "should not destroy access token of another user" do
      other_user = users(:two)
      token = Doorkeeper::AccessToken.create!(application: @application, resource_owner_id: other_user.id, scopes: "public")

      delete destroy_access_token_oauth_application_url(@application, token_id: token.id)

      token.reload
      assert_not token.revoked?
    end

    test "should not issue refresh token for PAT even if enabled globally" do
      # Stub configuration to enable refresh tokens globally
      Doorkeeper.configuration.stub :refresh_token_enabled?, true do
        post create_access_token_oauth_application_url(@application), params: { expiration_type: "1_month" }
        token = Doorkeeper::AccessToken.last
        assert_nil token.refresh_token
      end
    end

    test "should validate custom expiration" do
      post create_access_token_oauth_application_url(@application), params: { expiration_type: "custom", expires_in_days: "0" }
      assert_redirected_to oauth_application_url(@application)
      assert_equal I18n.t("doorkeeper.applications.personal_access_token.flash.invalid_expiration"), flash[:alert]

      post create_access_token_oauth_application_url(@application), params: { expiration_type: "custom", expires_in_days: "-5" }
      assert_redirected_to oauth_application_url(@application)
      assert_equal I18n.t("doorkeeper.applications.personal_access_token.flash.invalid_expiration"), flash[:alert]
    end

    test "should show access token for valid token" do
      token = Doorkeeper::AccessToken.create!(application: @application, resource_owner_id: @user.id, scopes: "public")

      post show_access_token_oauth_application_url(@application, token_id: token.id), headers: { "Accept" => "application/json" }
      assert_response :success

      json = JSON.parse(response.body)
      assert_equal token.token, json["token"]
    end

    test "should not show revoked access token" do
      token = Doorkeeper::AccessToken.create!(application: @application, resource_owner_id: @user.id, scopes: "public")
      token.revoke

      post show_access_token_oauth_application_url(@application, token_id: token.id), headers: { "Accept" => "application/json" }
      assert_response :not_found
    end

    test "should not show access token of another user" do
      other_user = users(:two)
      token = Doorkeeper::AccessToken.create!(application: @application, resource_owner_id: other_user.id, scopes: "public")

      post show_access_token_oauth_application_url(@application, token_id: token.id), headers: { "Accept" => "application/json" }
      assert_response :not_found
    end

    test "should exclude expired tokens from list" do
      # Create an expired token
      expired_token = Doorkeeper::AccessToken.create!(
        application: @application,
        resource_owner_id: @user.id,
        scopes: "public",
        expires_in: 10,
        created_at: 1.day.ago
      )

      # Create an active token
      active_token = Doorkeeper::AccessToken.create!(
        application: @application,
        resource_owner_id: @user.id,
        scopes: "public",
        expires_in: 1.month.to_i
      )

      get oauth_application_url(@application)
      assert_response :success

      # Verify active token is present (via revoke link with ID)
      assert_match "token_id=#{active_token.id}", response.body

      # Verify expired token is absent (via revoke link with ID)
      assert_no_match "token_id=#{expired_token.id}", response.body
    end
  end
end
