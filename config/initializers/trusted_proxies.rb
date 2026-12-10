require Rails.root.join("lib/trusted_proxies")

Rails.application.config.action_dispatch.trusted_proxies =
  TrustedProxies.from_csv(ENV["TRUSTED_PROXY_CIDRS"])
