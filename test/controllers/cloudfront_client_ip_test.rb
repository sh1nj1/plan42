require "test_helper"

class CloudfrontClientIpTest < ActionDispatch::IntegrationTest
  EDGE_IP = "198.51.100.20"
  VIEWER_IP = "198.51.100.30"
  ORIGIN_SECRET = "test-origin-secret"
  PROXY_ENV = { "REMOTE_ADDR" => "10.0.0.2" }.freeze

  test "login buckets follow the authenticated viewer IP across CloudFront edges" do
    with_origin_secret(ORIGIN_SECRET) do
      key = "rate-limit:collavre/sessions:#{VIEWER_IP}"
      Rails.cache.write(key, Rails.configuration.x.sessions_create_rate_limit[:to])

      post collavre.session_path, params: { email: "missing@example.test", password: "password" },
        headers: cloudfront_headers("#{VIEWER_IP}:46532").merge("X-Forwarded-For" => "198.51.100.21"),
        env: PROXY_ENV
      assert_equal I18n.t("collavre.users.sessions.new.try_again_later"), flash[:alert]

      user = users(:one)
      user.update!(email_verified_at: Time.current)
      assert_difference("Collavre::Session.count", 1) do
        post collavre.session_path, params: { email: user.email, password: "password" },
          headers: cloudfront_headers("[2001:0db8::10]:46532"), env: PROXY_ENV
      end
      assert_equal "2001:db8::10", user.sessions.order(:id).last.ip_address
    ensure
      Rails.cache.delete(key)
    end
  end

  test "signup uses the authenticated viewer IP before it processes the form" do
    with_origin_secret(ORIGIN_SECRET) do
      key = "rate-limit:collavre/users:#{VIEWER_IP}"
      Rails.cache.write(key, Rails.configuration.x.sessions_create_rate_limit[:to])

      assert_no_difference("Collavre::User.count") do
        post collavre.users_path, params: { invite_token: "test-token" },
          headers: cloudfront_headers("#{VIEWER_IP}:46532"), env: PROXY_ENV
      end
      assert_redirected_to collavre.new_user_path(invite_token: "test-token")
      assert_equal I18n.t("errors.rate_limit_exceeded"), flash[:alert]
    ensure
      Rails.cache.delete(key)
    end
  end

  test "missing and invalid viewer addresses fall back to Rails IP resolution" do
    with_origin_secret(ORIGIN_SECRET) do
      [ nil, "missing-port", "#{VIEWER_IP}:65536", "bad-host:80", "999.1.1.1:443",
        "#{VIEWER_IP}:443, #{EDGE_IP}:443" ].each do |address|
        get collavre.new_session_path, headers: cloudfront_headers(address).compact, env: PROXY_ENV
        assert_response :success
        assert_equal EDGE_IP, request.remote_ip
      end
    end
  end

  test "viewer headers are ignored before the CloudFront policy is enabled" do
    with_origin_secret(ORIGIN_SECRET, trust_viewer_address: false) do
      get collavre.new_session_path, headers: cloudfront_headers("#{VIEWER_IP}:46532"), env: PROXY_ENV
      assert_response :success
      assert_equal EDGE_IP, request.remote_ip
    end
  end

  test "viewer headers are ignored without a configured origin secret" do
    with_origin_secret(nil) do
      headers = cloudfront_headers("#{VIEWER_IP}:46532").except("X-Origin-Secret")
      get collavre.new_session_path, headers: headers, env: PROXY_ENV
      assert_response :success
      assert_equal EDGE_IP, request.remote_ip
    end
  end

  test "viewer headers do not bypass origin verification" do
    with_origin_secret(ORIGIN_SECRET) do
      headers = cloudfront_headers("#{VIEWER_IP}:46532").merge("X-Origin-Secret" => "invalid")
      get collavre.new_session_path, headers: headers, env: PROXY_ENV
      assert_response :forbidden
    end
  end

  private

  def cloudfront_headers(address)
    { "X-Origin-Secret" => ORIGIN_SECRET, "CloudFront-Viewer-Address" => address, "X-Forwarded-For" => EDGE_IP }
  end

  def with_origin_secret(secret, trust_viewer_address: true)
    original_secret = ENV["ORIGIN_SHARED_SECRET"]
    original_trust = ENV["TRUST_CLOUDFRONT_VIEWER_ADDRESS"]
    ENV["ORIGIN_SHARED_SECRET"] = secret
    ENV["TRUST_CLOUDFRONT_VIEWER_ADDRESS"] = trust_viewer_address.to_s
    yield
  ensure
    ENV["ORIGIN_SHARED_SECRET"] = original_secret
    ENV["TRUST_CLOUDFRONT_VIEWER_ADDRESS"] = original_trust
  end
end
