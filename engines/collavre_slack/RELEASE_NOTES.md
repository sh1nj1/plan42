## v0.2.12 (2026-12-07)

### Changes
- 6967a3f2a refactor: replace unnecessary HTML insertion in UI (#2136)
- 5f7896b85 chore: housekeeping audit — bug, security and dead-code fixes (#2138)

## v0.2.11 (2026-12-01)

### Changes
- 8d1a5bbf3 refactor: remove dead JavaScript and share integration wizard helpers (#1962)
- b53351392 Allow external Slack bot messages while filtering Collavre echoes (#1643)

## v0.2.10 (2026-09-02)

### Changes
- 209e6549 refactor: remove the /work command and its workflow engine (#1542)

## v0.2.9 (2026-07-16)

### Changes
- c2fa37e1 fix(slack): claim after idempotent grant/invite so transient failures stay recoverable (#1371)
- 83a3485f fix(slack): claim inbound message before side effects for exactly-once delivery (#1370)
- 7d2bb4f6 refactor(webhooks): harden inbound jobs (retry/discard/idempotency) (#1368)

## v0.2.8 (2026-06-23)

### Changes
- a541c92a feat(desktop): route native alert/confirm to in-app dialogs (#1302)

## v0.2.7 (2026-06-04)

### Changes
- 2e86a60d feat(collavre): DB-backed integration settings (Phase 1: Slack) (#1263)

## v0.2.6 (2026-04-17)

### Changes
- 7e50303f refactor: extract shared error handling in GitHub PR services and Slack jobs (#1203)
- 7718c7d1 fix: add permission checks for IDOR and HTML-escape for XSS vulnerabilities (#1190)
- e2a11327 refactor: extract shared IntegrationWizard JS module from modal wizards (#1177)
- 3902cdae refactor: extract IntegrationSetup concern from integration controllers (#1176)

## v0.2.5 (2026-04-09)

### Changes
- ddd75680 fix: add ownership checks for user profile, AI user, and Slack account (#1147)
- 390cb1f9 fix: patch XSS vulnerabilities and update action_text-trix (#1145)
- 31823b43 chore: daily code cleanup — fix N+1, extract concerns, remove dead code (#1140)

## v0.2.4 (2026-04-02)

### Changes
- 0365a14b refactor: move comment dispatch from controller to model callback (#1086)
- a62e4dbc feat: transform inbox into creative-based chat system (#1008)

## v0.2.3 (2026-03-16)

### Changes
- 0eaee5d8 fix: compact Slack badge with click-to-reveal channel name (#972)

## v0.2.2 (2026-03-13)

### Changes
- 6b16f533 fix(slack): prevent WebMock from blocking HTTP in other engines' tests
- 7db1fee3 feat(slack): paginate channel list and add channel search (#970)

## v0.2.1 (2026-02-11)

### Changes
- 86957f10 fix: skip AI agent dispatch for slash command messages

## v0.2.0 (2026-02-09)

### Changes
- 885e3c31 feat: add AgentOrchestrator with Matcher component (#751)

