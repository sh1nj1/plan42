# frozen_string_literal: true

require "ipaddr"

module CloudFrontViewerAddress
  extend ActiveSupport::Concern

  included do
    before_action :use_cloudfront_viewer_address
  end

  private

  def use_cloudfront_viewer_address
    return unless ENV["TRUST_CLOUDFRONT_VIEWER_ADDRESS"] == "true"

    # The preceding origin verification rejects every nonblank invalid secret.
    # Require the header so requests exempt from verification keep Rails' IP.
    return if request.headers["X-Origin-Secret"].blank?

    viewer_ip = cloudfront_viewer_ip
    request.remote_ip = viewer_ip if viewer_ip
  end

  def cloudfront_viewer_ip
    host, _, port = request.headers["CloudFront-Viewer-Address"].to_s.rpartition(":")
    return unless port.match?(/\A[0-9]{1,5}\z/) && port.to_i.between?(1, 65_535)

    host = host.delete_prefix("[").delete_suffix("]") if host.start_with?("[") && host.end_with?("]")
    return unless host.match?(/\A[0-9a-f:.]+\z/i)

    IPAddr.new(host).native.to_s
  rescue IPAddr::InvalidAddressError
    nil
  end
end
