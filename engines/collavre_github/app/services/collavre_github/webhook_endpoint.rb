module CollavreGithub
  module WebhookEndpoint
    LOOPBACK_HOSTS = %w[localhost 127.0.0.1].freeze

    # The webhook URL this deployment registers, built from the app's default
    # URL options (DEFAULT_URL_HOST and friends).
    def self.url
      CollavreGithub::Engine.routes.url_helpers.webhooks_url(
        Rails.application.config.action_mailer.default_url_options
      )
    end

    # True when GitHub cannot reach `url` (defaults to this deployment's
    # webhook URL), so webhooks are skipped and polling takes over.
    def self.loopback?(url = self.url)
      LOOPBACK_HOSTS.include?(URI.parse(url.to_s).host&.downcase)
    rescue URI::InvalidURIError
      false
    end

    def self.details_for(links, url)
      return {} if loopback?(url)

      links.each_with_object({}) do |link, details|
        details[link.repository_full_name] = { url: url, secret: link.webhook_secret }
      end
    end

    def self.same_origin?(url, other)
      a = URI.parse(url)
      b = URI.parse(other)
      a.host.present? && a.host == b.host && a.port == b.port
    rescue URI::InvalidURIError
      false
    end

    # Trailing slashes are insignificant to Rails routing.
    def self.path(url)
      path = URI.parse(url).path.to_s
      path.length > 1 ? path.chomp("/") : path
    rescue URI::InvalidURIError
      ""
    end
  end
end
