# frozen_string_literal: true

require "ipaddr"
require "action_dispatch/middleware/remote_ip"

module TrustedProxies
  def self.from_csv(value)
    additional = value.to_s.split(",").filter_map do |entry|
      address = entry.strip
      IPAddr.new(address) unless address.empty?
    end

    ActionDispatch::RemoteIp::TRUSTED_PROXIES + additional
  end
end
