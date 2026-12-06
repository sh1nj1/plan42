module CollavreGithub
  module WebhookEndpoint
    def self.loopback?(url)
      %w[localhost 127.0.0.1].include?(URI.parse(url).host&.downcase)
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
