# GitHub Actions

[CI](../.github/workflows/ci.yml) runs JavaScript and Rails tests, including
the host and engine system suites, along with lint, complexity, and coverage
checks. The workflow contains the exact commands and tool versions used by CI.

[Deploy](../.github/workflows/deploy.yml) is triggered manually after CI passes.
Select `main`; the deploy job runs only for that branch and uses the `prod`
GitHub environment. The workflow reads `KAMAL_SSH_PRIVATE_KEY`,
`KAMAL_REGISTRY_PASSWORD`, `RAILS_MASTER_KEY`, `SERVER_VRERV1`,
`GITHUB_CLIENT_ID`, `GITHUB_CLIENT_SECRET`, and `GEMINI_API_KEY` from
GitHub Secrets. Review the remaining Kamal settings in
[config/deploy.yml](../config/deploy.yml) and
[.kamal/secrets](../.kamal/secrets) before configuring a runner for deployment.

[Release Deploy Lock](../.github/workflows/release-deploy-lock.yml) is a separate
manual workflow for releasing the Kamal deploy lock.
