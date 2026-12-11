require "test_helper"

class TrustedProxiesTest < ActiveSupport::TestCase
  test "blank configuration preserves Rails defaults" do
    assert_equal ActionDispatch::RemoteIp::TRUSTED_PROXIES, TrustedProxies.from_csv(nil)
    assert_equal ActionDispatch::RemoteIp::TRUSTED_PROXIES, TrustedProxies.from_csv(" ")
  end

  test "Rails resolves separate viewer addresses behind one configured proxy" do
    forwarded_for = "198.51.100.10, 203.0.113.5"
    assert_equal "203.0.113.5", resolve_ip(TrustedProxies.from_csv(nil), forwarded_for)

    proxies = TrustedProxies.from_csv("203.0.113.0/24, 2001:db8:1::/48")

    assert_equal "198.51.100.10", resolve_ip(proxies, forwarded_for)
    assert_equal "198.51.100.11", resolve_ip(proxies, "198.51.100.11, 203.0.113.5")
    assert_equal "2001:db8:2::10", resolve_ip(proxies, "2001:db8:2::10, 2001:db8:1::5")
  end

  test "Rails stops at the rightmost untrusted address" do
    proxies = TrustedProxies.from_csv("203.0.113.0/24")

    assert_equal "198.51.100.10", resolve_ip(proxies, "192.0.2.9, 198.51.100.10, 203.0.113.5")
    assert_equal "192.0.2.9", resolve_ip(proxies, "198.51.100.10, 192.0.2.9")
  end

  test "invalid configuration fails at boot" do
    assert_raises(IPAddr::InvalidAddressError) { TrustedProxies.from_csv("invalid") }
  end

  private
    def resolve_ip(proxies, forwarded_for)
      app = ->(env) { [ 200, {}, [ ActionDispatch::Request.new(env).remote_ip ] ] }
      env = Rack::MockRequest.env_for("/", "REMOTE_ADDR" => "172.18.0.2", "HTTP_X_FORWARDED_FOR" => forwarded_for)

      ActionDispatch::RemoteIp.new(app, true, proxies).call(env).last.first
    end
end
