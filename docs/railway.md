# Deploy Collavre on Railway

Collavre uses the production Dockerfile and `.railway/railway.ts`. The deployment
runs database migrations and seeds before starting Puma, and Railway checks
`/up` before routing traffic to the release.

## Project and template settings

1. Create a Railway project, authenticate with the Railway CLI, and run
   `railway link` from the repository root.
2. Set these **shared variables** in the target Railway environment.

   | Variable | Value |
   | --- | --- |
   | `SECRET_KEY_BASE` | A persistent random secret generated with `openssl rand -hex 64` |
   | `DEFAULT_USER_EMAIL` | The initial administrator's email |
   | `DEFAULT_USER_PASSWORD` | A unique initial administrator password |

3. Install the IaC SDK and apply the checked-in configuration.

   ```sh
   npm install --prefix .railway --no-save --no-package-lock railway@3.20.3
   railway config plan
   railway config apply
   railway domain --service Collavre
   ```

The configuration connects the app to Railway PostgreSQL over the private
network, enables Solid Queue in Puma, and mounts an uploads volume at
`/rails/storage`. Railway mounts the volume as root, so the service sets
`RAILWAY_RUN_UID=0`. Keep a single replica with this volume.

Keep `SECRET_KEY_BASE` stable across redeploys. The seed creates the initial
administrator only when the email is new. Change an existing administrator's
password in Collavre.

Create a template from the project. In the template editor, keep the generated
domain and volume. Replace the app's shared secret reference with
`${{secret(128)}}` and require the deployer to supply their own
`DEFAULT_USER_EMAIL` and `DEFAULT_USER_PASSWORD`. Check that the database URL
references the template's PostgreSQL service.

Before publishing, deploy a fresh copy of the template and verify `/up`,
administrator sign-in, and that an upload survives redeployment. Add the
published URL to the README using the [Railway deploy button](https://docs.railway.com/templates/publish-and-share).

## Hosted demo

Deploy the demo in a separate Railway project with its own database, volume,
and generated secrets. Sign in as the administrator to set up sample content.
Create a verified regular user for demo access and share only that user's login.
Give the demo user access to the sample content they need to try.
