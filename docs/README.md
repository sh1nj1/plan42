# Collavre Developer Documentation

The single knowledge base for building and operating Collavre. Both human
contributors and AI agents use these docs; [`AGENTS.md`](../AGENTS.md) is the
thin agent entry point that indexes into this directory.

## Architecture & Core Concepts

- [host_architecture.md](host_architecture.md) — how the host shell loads
  engines, plus the multi-engine roster, namespacing, and cross-engine wiring.
- [engines.md](engines.md) — per-engine reference of models, controllers,
  services, and routes.
- [creative_types.md](creative_types.md) — type transitions and write locking.
- [creative_model.md](creative_model.md) — the Creative content unit
  (closure_tree hierarchy, attributes, scopes).
- [frontend-architecture.md](frontend-architecture.md) — ADR: which frontend
  technology goes where (Turbo/Stimulus by default, Lit for tree rows,
  Lexical/React for the editor, lazy loading), and how the import boundaries
  and opt-in type checking are enforced.
- [permissions.md](permissions.md) — the permission system and the converged
  `CreativeSharesCache` / `PermissionFilter` architecture.

- [features/keep-command.md](features/keep-command.md) — start bounded agent
  loops with `/keep` or the external `keep` tool, optional goals and agent selection,
  and shared trigger controls.
- [workflow_rule_editor.md](workflow_rule_editor.md) — edit workflow rules,
  understand pin scope, and roll out routing through matching policies.

- [features/token-usage.md](features/token-usage.md) — provider token usage reporting.
- [features/pdd.md](features/pdd.md) — PPT Driven Development: decks, slides,
  the per-user PDD template and System Creative Contexts, slide approval,
  implementation on approval and slide sync from merged PRs.

## Building & Contributing

- [conventions.md](conventions.md) — the engineering rulebook: Rails philosophy,
  engine separation, i18n, code quality, env-var propagation, PR/security
  checklists.
- [engine_development.md](engine_development.md) — extend the host with local
  engines and integrate external services (integration-engine pattern).
- [rails8_patterns.md](rails8_patterns.md) — Rails 8 idioms used across the
  codebase (auth, Current, encryption, Hotwire, Solid Queue, Propshaft).
- [complexity_budget.md](complexity_budget.md) — the three CI gates that keep
  the codebase from diverging as it grows (Ruby + JavaScript complexity ratchet,
  engine boundary, coverage patch gate) and how to work with them.
- [testing.md](testing.md) — automated-test conventions.
- [test.md](test.md) — manual QA of the live site (test accounts, credentials).

## Integrations

- [decision_adapter.md](decision_adapter.md) — native judgments, chat fallback,
  agent capabilities, and trigger-loop verification.

- [github_integration.md](github_integration.md)
- [google-auth.md](google-auth.md)
- [mcp-configuration.md](mcp-configuration.md)
- [approval-gates.md](approval-gates.md) — human decisions that pause and resume native agent turns.
- [linked_creative.md](linked_creative.md)
- [Slack setup](../engines/collavre_slack/docs/SETUP.md)
- [Translation](../engines/collavre_translation/README.md)
- [retired_integrations.md](retired_integrations.md) — Notion and Linear removal and upgrade notes.
- [inline-agent-login.md](inline-agent-login.md)
- [prompt_injection_screening.md](prompt_injection_screening.md)
- [agent_gateway_health.md](agent_gateway_health.md) — how optional vendor
  endpoint checks and CLI proxy readiness become an agent's online status.

## Operations & Infrastructure

- [agent_gateway_config_provisioning_requirements.md](agent_gateway_config_provisioning_requirements.md)
- [agent_quota_recovery.md](agent_quota_recovery.md)
- [multi_user_agent_load_test.md](multi_user_agent_load_test.md)
- [task_restart_recovery.md](task_restart_recovery.md) — offline reconnect
  grace, worker ownership checks, and interrupted task recovery.
- [deploy_to_lightsail.md](deploy_to_lightsail.md) — single-instance AWS
  Lightsail runbook (host launch script, PostgreSQL, Kamal, backups).
- [deploy_to_ec2.md](deploy_to_ec2.md)
- [github-actions.md](github-actions.md)
- [s3-storage-setup.md](s3-storage-setup.md)
- [fcm-setup.md](fcm-setup.md) · [fcm-local-setup.md](fcm-local-setup.md)
- [async_api_queue.md](async_api_queue.md)
- [dev/](dev/) — deeper design notes (CloudFront assets, encryption key
  rotation, unified filter pipeline).

## Reference

- [dev.md](dev.md) — development and production troubleshooting.
- [dnd/drop_policies.md](dnd/drop_policies.md) — drag-and-drop rules.
- [features_summary.md](features_summary.md)
