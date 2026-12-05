# Deploy to AWS EC2

Collavre ships with a [Dockerfile](../Dockerfile) and
[Kamal configuration](../config/deploy.yml). The image build installs JavaScript
dependencies before precompiling Rails assets.

1. Provision a Linux EC2 instance and configure SSH access for your deploy user.
   Restrict SSH to your administrative network and configure application ingress
   for your proxy or load balancer. Set up PostgreSQL on a private network or
   on the host.
2. Set `COLLAVRE_SERVER` to the instance’s deployment address and
   `KAMAL_REGISTRY_USER` to the registry account that owns the `collavre`
   image. Supply the registry token, Rails keys, and `DATABASE_URL` through
   the [Kamal secrets configuration](../.kamal/secrets).
3. Review the deploy user, SSH key, and builder architecture in
   [config/deploy.yml](../config/deploy.yml). Use `arm64` for Graviton or
   `amd64` for x86-64. The checked-in proxy configuration expects TLS to
   terminate upstream.
4. Run `bin/kamal setup` for the initial deployment and `bin/kamal deploy`
   for subsequent releases.

See the [Lightsail runbook](deploy_to_lightsail.md) for the single-host
PostgreSQL topology, environment configuration, and backups.
