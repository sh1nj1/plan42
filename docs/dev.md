# Development troubleshooting

## Stale CSS or JavaScript

Run `bin/dev` to start Rails and the JavaScript build watcher. If assets
precompiled locally are masking updates, run `bin/rails assets:clobber`
and restart `bin/dev`.

## Action Cable connections

Use the [core cable service](../engines/collavre/app/javascript/services/cable.js)
to create subscriptions with `createSubscription(identifier, callbacks)`.
The [host cable configuration](../app/javascript/cable_config.js) registers
the same singleton with Turbo Rails so custom subscriptions and Turbo Streams
share one WebSocket.

## Translated strings in JavaScript

Render translated strings as data attributes in the Rails view and read them
from `element.dataset` in JavaScript. Keep the locale entries in English and
Korean. See the [engineering conventions](conventions.md).

## Production console

```bash
bin/kamal app exec -i ./bin/rails console
```

## AWS SES email delivery

Configure the SES region and a verified sender. Supply the SMTP username and
password together through the integration settings, through
`AWS_SES_SMTP_USERNAME` and `AWS_SES_SMTP_PASSWORD`, or through the
`aws.smtp_username` and `aws.smtp_password` Rails credentials. Production
configures Action Mailer from these settings. See the
[production environment configuration](../config/environments/production.rb)
for the SMTP and region lookup.

## CloudFront origin protection

Set `ORIGIN_SHARED_SECRET` and configure CloudFront to send the same value in
the `X-Origin-Secret` custom origin header. See the
[CloudFront public assets guide](dev/cloudfront-public-assets.md).

## Client IP behind a reverse proxy

Set `TRUSTED_PROXY_CIDRS` to a comma-separated list of trusted proxy IPs or
CIDRs if Rails selects a public proxy address from `X-Forwarded-For`.
Rails keeps its default trusted proxy ranges. An empty setting leaves the
default behavior in place. Restart the app after changing the list.

Before enabling this setting, restrict direct origin access and verify that
the ingress proxies append the address of their actual peer to the forwarded
chain. For CloudFront, use the origin-facing ranges for the enabled IP
families and keep the list current as AWS changes it. CIDRs identify
infrastructure shared by distributions, so keep origin authentication enabled.

After rollout, compare request logs from two distinct client networks through
the same proxy and confirm Rails resolves each viewer separately. Check that
the origin still rejects unauthenticated direct requests.
