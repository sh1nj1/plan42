# GitHub Actions

[CI](../.github/workflows/ci.yml) runs JavaScript and Rails tests, including
the host and engine system suites, along with lint, complexity, and coverage
checks. The workflow contains the exact commands and tool versions used by CI.

Deployment is done locally with `bin/kamal deploy`; there is no deploy
workflow in GitHub Actions.
