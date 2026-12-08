# Development Conventions

The engineering rulebook for contributing to Collavre — conventions, patterns,
and merge/security checklists that apply across the host app and all engines.
Agents and humans share this document; the thin agent entry point in
[`AGENTS.md`](../AGENTS.md) links here.

## Documentation Language

**All source code documentation must be written in English.** This includes
READMEs, `AGENTS.md`, CHANGELOG, all markdown files, code comments and
docstrings, commit messages, and PR titles/descriptions.

> Exception: User-facing content (i18n locale files) includes both English and
> Korean.

## Rails Philosophy First

**Convention over Configuration** — Follow Rails conventions.
- Maintain the standard directory structure
- Follow ActiveRecord conventions
- Use RESTful routing
- Prefer Rails built-in features over custom solutions

## Engine Separation Principles

Collavre uses a Rails 8 multi-engine architecture (see
[host_architecture.md](host_architecture.md) and [engines.md](engines.md)).

| Engine | Purpose |
|--------|---------|
| `engines/collavre/` | Core (users, creatives, permissions) |
| `engines/collavre_openclaw/` | AI agent integration |
| `engines/collavre_github/` | GitHub integration |
| `engines/collavre_slack/` | Slack integration |
| `engines/collavre_completion_api/` | OpenAI-compatible chat completion API |
| `engines/collavre_plan/` | Plans timeline and tagging |
| `engines/collavre_translation/` | Reader-side creative and comment translation |

### Separation Rules

1. **Isolation**: Each engine uses `isolate_namespace`.
2. **Independence**: No direct dependencies between engines — inject associations
   via initializers. `collavre` is the core engine; every `collavre_*` engine may
   depend on `collavre`, never the reverse.
3. **Self-contained**: Own migrations, routes, i18n, and tests.
4. **Security**: Encrypt sensitive data with `encrypts :token, deterministic: false`.

```ruby
# Good: Association injection via initializer
initializer "collavre_github.associations" do
  Collavre.user_class.has_one :github_account, class_name: "CollavreGithub::Account"
end

# Bad: Direct engine dependency
require "collavre_openclaw/some_service"
```

Rule 2's one-directional half is enforced by `EngineBoundaryTest`: no source
file under `engines/collavre/` may name a `Collavre*` satellite constant.

## Internationalization (i18n)

**All user-facing text must use i18n and be written in both EN and KO.**

### Rules

1. **No hardcoding**: Never use string literals directly in views, flash
   messages, or error messages.
2. **Both languages required**: Write both `config/locales/en.yml` and
   `config/locales/ko.yml`.
3. **Engine separation**: Each engine uses its own locale files
   (`engines/<name>/config/locales/`).

### Examples

```erb
<%# Bad: Hardcoded strings %>
<h1>Settings</h1>
<%= flash[:notice] = "Saved successfully" %>

<%# Good: Using i18n %>
<h1><%= t("settings.title") %></h1>
<%= flash[:notice] = t("settings.saved") %>
```

```yaml
# config/locales/en.yml
en:
  settings:
    title: "Settings"
    saved: "Saved successfully"

# config/locales/ko.yml
ko:
  settings:
    title: "설정"
    saved: "저장되었습니다"
```

### Engine i18n Structure

```
engines/collavre_openclaw/config/locales/
├── en.yml
└── ko.yml
```

### Checklist

| Item | Check |
|------|-------|
| All UI text uses `t()` | ✅ |
| en.yml completed | ✅ |
| ko.yml completed | ✅ |
| Consistent key naming (snake_case) | ✅ |

## Code Quality Principles

### Dead Code / Duplicate Code Removal

- Remove unused columns, methods, classes immediately.
- Extract copy-paste code into shared modules.
- Don't leave TODO/FIXME — fix immediately.
- Before merge: `grep -r "TODO\|FIXME\|HACK"` check.

### Lint & Test Must Pass

```bash
# Required before every PR
./bin/rubocop -a          # Auto-fix style issues
bin/complexity_check      # Complexity ratchet, Ruby + JavaScript (~8s, needs `npm ci`)
bin/rails test            # Unit/integration tests
bin/rails test:system     # System tests
```

**No merge without CI passing.** See [testing.md](testing.md) for the full test
conventions.

### JavaScript HTML Output

Use DOM text and node APIs for labels and UI state. Use the shared `safeHtml`
tag for text and quoted plain-text attributes in static markup. Use the
Markdown and description sanitizers for user-authored markup.

Run `node bin/js_output_safety.mjs` to check tracked application JavaScript.
The [allowlist](../bin/js_output_safety_allowlist.json) records remaining HTML
insertion expressions, the files that contain them, and their permitted
occurrence counts. Review the source of any HTML passed to an existing entry
when changing its caller or producer. Remove entries when their sinks go away.

### Complexity Ratchet

No class, module, function, method, or block may grow past the size it has at
the merge base, and anything new must fit the budget — `.rubocop_metrics.yml`
for Ruby app code, `.eslint_metrics.yml` for the core engine's JavaScript. CI
measures both sides in one run, so there is no file to keep in sync and a
refactor that shrinks something needs no bookkeeping. Both budgets may only
tighten. Run `bin/complexity_check` locally to see what a PR would report. See
[complexity_budget.md](complexity_budget.md).

## PR Merge Principles (CTO Perspective)

### Code Review Checklist

| Item | Check |
|------|-------|
| Engine separation principles | ✅ |
| No duplicate/dead code | ✅ |
| Adequate test coverage | ✅ |
| Rubocop passing | ✅ |
| All CI checks passing | ✅ |

### Security Checklist

| Item | Check |
|------|-------|
| Token/password encryption (`encrypts`) | ✅ |
| SQL Injection prevention (parameterized queries) | ✅ |
| XSS prevention (ERB escaping) | ✅ |
| CSRF protection (appropriate skips only) | ✅ |
| Permission checks applied | ✅ |
| Timing attack prevention (`secure_compare`) | ✅ |
| No sensitive data logging | ✅ |

### Merge Process

1. **Rebase** — Rebase onto the main branch.
2. **CI Pass** — All checks must pass.
3. **Squash Merge** — Keep a clean commit history.
4. **Branch Cleanup** — Delete the feature branch after merge.

## Key Patterns

### Namespaced Models
```ruby
Collavre::Creative
Collavre::User
CollavreOpenclaw::PendingCallback
CollavreGithub::Account
```

### Namespaced ViewComponents

**All ViewComponent references in engine views must use the full namespace.**

```erb
<%# Bad: Missing namespace — breaks when used as a gem in other apps %>
<%= render AvatarComponent.new(user: user, size: 20) %>
<%= render PopupMenuComponent.new(button_content: '...', menu_id: 'my-menu') %>

<%# Good: Full namespace %>
<%= render Collavre::AvatarComponent.new(user: user, size: 20) %>
<%= render Collavre::PopupMenuComponent.new(button_content: '...', menu_id: 'my-menu') %>
<%= render Collavre::Inbox::BadgeComponent.new(user: Current.user, badge_id: 'badge') %>
```

> **Why?** When the engine is mounted as a gem in a host app, Rails resolves
> unqualified constants from the host app's namespace first. Without `Collavre::`,
> the host app will raise `uninitialized constant` errors.

### Permission Checks
```ruby
before_action :ensure_read_permission
before_action :ensure_write_permission, only: [:edit, :update]
before_action :ensure_admin_permission, only: [:destroy]
```

See [permissions.md](permissions.md) for the full permission architecture.

### Engine Route Helpers (Tests)
```ruby
github_engine.creative_integration_path(@creative)
```

## WebSocket Conventions

- Use the shared ActionCable consumer from `app/javascript/services/cable.js`.
- Use `createSubscription(identifier, callbacks)` for new subscriptions.
- Turbo Streams rely on the global `window.ActionCable.createConsumer`.

## Environment Variables

When adding a new environment variable, it MUST be added to ALL of the following
files:

| File | Format | Notes |
|------|--------|-------|
| `.env.*` | `KEY=value` | All env files |
| `.kamal/secrets` | `KEY=${KEY}` | Kamal deployment secrets |
| `config/deploy.yml` | `- KEY` (under `env.secret`) | Kamal deploy config |

**Railway exception.** Keep `RAILWAY_RUN_UID=0` in `.railway/railway.ts` only.
Railway mounts the attachment volume at `/rails/storage` as root, so the
Railway service needs this setting to write uploaded files to that volume.

If the variable is used in database connections, also update
`config/database.yml`.
