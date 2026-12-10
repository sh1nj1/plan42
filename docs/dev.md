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

For Rails behaviors serving signup and login, add the CloudFront-generated
`CloudFront-Viewer-Address` header to the
[origin request policy](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/adding-cloudfront-headers.html).
Keep the existing forwarding rules and custom origin secret. Once CloudFront
is generating the header on the Rails behaviors, set
`TRUST_CLOUDFRONT_VIEWER_ADDRESS=true` for the app deployment. The deployment adapter in the host app uses the viewer IP after origin
verification. It falls back to Rails' existing IP resolution when the header
is absent or invalid.

After deploying, verify that two clients on different networks get separate
signup and login rate-limit buckets even when they reach the same edge.
