# Host Application Architecture

This document describes the architectural patterns used in the host application (`collavre`) to support on-premise separation.

## 1. Engine Integration
The host application is designed to be a "shell" that loads core features and optionally loads custom "on-premise" modules as Rails Engines.

### Dynamic Loading
- **Gemfile**: Automatically iterates over the `engines/` directory and loads any local engines found there.
- **Initializer**: `config/initializers/local_engines.rb` configures these engines to:
  - Override host views (Prepend view paths).
  - Add migrations to the main schema.
  - Load I18n locales.
  - Serve static assets from each engine’s `public/` directory when static serving is enabled.

## 2. Shared Considerations

### Database
- All engines share the **same database** as the host.
- Engine migrations are run via standard `rails db:migrate`.
- Namespacing tables (e.g., `example_custom_projects`) is strictly recommended for engine-specific data to avoid collisions.

### Assets & Javascript
- **Esbuild**: The build script (`script/build.cjs`) automatically discovers and compiles entry points from `engines/*/app/javascript/*.*`.
- **CSS**: Engines should expose their own CSS files if needed, or override partials that include CSS classes.

### Testing
- **Unified Testing**:
  - `rake test` and `rake test:system` run the host and engine unit/integration and system suites, respectively.
  - `rails test`: Runs host application tests only.
  - `rails test engines/`: Runs tests for all engines.
  - `npm test`: Runs Jest tests for both host and engines (configured in `jest.config.cjs`).

## 3. Best Practices for Host Development
- **Partials**: Extracted common UI elements (like `collavre/creatives/tree_footer`, `shared/navbar`) into partials to make them easily overridable by engines.
- **I18n**: Use `t('app.key')` helper everywhere. Do not hardcode strings. This allows engines to change terminology (e.g., "Plan" vs "Project").
- **Helpers**: Use `method_defined?` checks if calling engine-specific helpers or use a hook pattern.

## 4. Multi-Engine Structure

Collavre uses a Rails 8 multi-engine architecture:

```
collavre/
├── app/                          # Host app (minimal, mostly mounts engines)
├── engines/
│   ├── collavre/                 # Core engine (users, creatives, permissions)
│   ├── collavre_openclaw/        # OpenClaw AI agent integration
│   ├── collavre_github/          # GitHub integration (OAuth, webhooks, PR tools)
│   ├── collavre_slack/           # Slack integration (channel sync, message dispatch)
│   ├── collavre_completion_api/  # OpenAI-compatible chat completion API
│   ├── collavre_plan/            # Plans timeline and tagging
│   └── collavre_translation/     # Reader-side creative and comment translation
```

### Engine Responsibilities

- **Core (`engines/collavre/`)** — User authentication/authorization, the
  Creative model (hierarchical content with closure_tree), the permission system
  (read/write/admin per creative), comments, attachments, inbox, and real-time
  updates via ActionCable.
- **OpenClaw (`engines/collavre_openclaw/`)** — AI agent integration via the
  OpenClaw Gateway, an OpenAI-compatible API adapter, and async callback handling
  with nonce authentication.
- **GitHub (`engines/collavre_github/`)** — GitHub OAuth, repository link
  management, and webhook provisioning + PR tool services.
- **Slack (`engines/collavre_slack/`)** — Slack OAuth and channel linking,
  comment/reaction dispatch to Slack channels, and inbound event handling.
- **Completion API (`engines/collavre_completion_api/`)** — an OpenAI-compatible
  `/api/v1/chat/completions` and `/api/v1/models` endpoint, mounted at the root path.
- **Plan (`engines/collavre_plan/`)** — plan tagging on creatives, the plans
  timeline view, and navigation/toolbar view extensions.
- **Translation (`engines/collavre_translation/`)** — translates creatives and
  comments for eligible readers through a dedicated background queue.

> For a per-engine breakdown of models, controllers, services, and routes, see
> [engines.md](engines.md). To build a new engine, see
> [engine_development.md](engine_development.md).

### Namespace Pattern

Each engine uses `isolate_namespace`:
```ruby
module CollavreSlack
  class Engine < ::Rails::Engine
    isolate_namespace CollavreSlack
  end
end
```

Models are namespaced: `Collavre::Creative`, `CollavreOpenclaw::PendingCallback`.

### Cross-Engine Associations

Engines inject associations into core models via initializers rather than taking
a direct dependency:
```ruby
initializer "collavre_slack.user_associations" do
  Rails.application.config.to_prepare do
    Collavre.user_class.has_one :slack_account, class_name: "CollavreSlack::SlackAccount"
  end
end
```
