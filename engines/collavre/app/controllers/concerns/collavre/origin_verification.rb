# frozen_string_literal: true

require "ipaddr"

module Collavre
  # Rejects requests that reach the Rails origin without CloudFront's
  # X-Origin-Secret header, so the CDN cannot be bypassed. Shared by the host
  # ApplicationController and the controllers that do not inherit from it
  # (/public-assets and the ActiveStorage blob endpoints).
  module OriginVerification
    extend ActiveSupport::Concern

    private

    def verify_cloudfront_origin!
      secret = Collavre::IntegrationSettings.fetch(:origin_shared_secret).to_s
      supplied_secret = request.headers["X-Origin-Secret"].to_s
      return if supplied_secret.blank? && skip_cloudfront_verification?(secret)

      return head :forbidden unless ActiveSupport::SecurityUtils.secure_compare(supplied_secret, secret)

      viewer_ip = cloudfront_viewer_ip
      request.remote_ip = viewer_ip if viewer_ip
    end

    def skip_cloudfront_verification?(secret)
      return true if secret.blank?

      # health checks, internal callbacks, etc.
      request.path.start_with?("/up") || request.path.start_with?("/health")
    end

    def cloudfront_viewer_ip
      return unless ENV["TRUST_CLOUDFRONT_VIEWER_ADDRESS"] == "true"

      host, _, port = request.headers["CloudFront-Viewer-Address"].to_s.rpartition(":")
      return unless port.match?(/\A[0-9]{1,5}\z/) && port.to_i.between?(1, 65_535)

      host = host.delete_prefix("[").delete_suffix("]") if host.start_with?("[") && host.end_with?("]")
      return unless host.match?(/\A[0-9a-f:.]+\z/i)

      IPAddr.new(host).native.to_s
    rescue IPAddr::InvalidAddressError
      nil
    end
  end
end
