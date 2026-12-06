# ADR: Frontend Architecture and Paradigm Boundaries

- **Status:** Accepted
- **Enforced by:** `eslint.config.js` (`npm run lint:js`), `tsconfig.json`
  (`npm run typecheck`), the `test_js` job in `.github/workflows/ci.yml`

## Context

The Collavre frontend uses several rendering technologies at once:

- server-rendered ViewComponent/ERB views driven by Turbo and Stimulus,
- Lit web components for the creative tree rows,
- React + Lexical for the rich-text inline editor.

That mix raised the question of whether to rewrite the frontend as a
single-page app on one framework. We rejected the rewrite:

- **Bundle growth.** An SPA puts the framework and every screen's components
  into the client bundle. Most Collavre screens are forms and lists that the
  server already renders.
- **Hydration cost.** Rendering on the server and then hydrating on the client
  costs more than sending HTML and adding a few Stimulus controllers.
- **Turbo conflicts.** Turbo Drive, Frames and Streams own navigation and DOM
  replacement. A client router and a virtual DOM fight Turbo for control of
  the same nodes.

Measurement showed that bundle configuration mattered far more than mixing
paradigms. With minification and code splitting turned on (a separate build
PR), `application.js` went from **2.28 MB gzip to about 539 KiB gzip**. Most of
that weight was the editor stack (React, React DOM, Lexical) and other large
libraries loaded eagerly, not the paradigm mix itself.

So we keep the mix, give each technology a narrow job, and enforce the
boundaries mechanically.

## Decision

| Role | Tech | Rule |
|---|---|---|
| Default for all screens | ViewComponent/ERB + Turbo + Stimulus | Render on the server and keep client JS small. |
| Frequently re-rendered lists | Lit | Allowed only in the creative tree row components: `engines/collavre/app/javascript/components/creative_tree_row*.js` and `components/creative_header_progress.js`. |
| Rich editor | Lexical (+ React for now) | Allowed only inside the editor area: `components/*.jsx`, `components/EmojiPicker.js`, `components/HeadingButtons.js`, `components/plugins/**`, `lib/lexical/**`, `modules/*inline_editor*` (all under `engines/collavre/app/javascript/`). Every other file must load the editor with a dynamic `import()`. |
| Types | JSDoc + `tsc` | Gradual and opt-in: a file is checked only if it starts with `// @ts-check`. |

### Enforcement: import boundaries

`eslint.config.js` configures only one rule, `no-restricted-imports`, so it does
not add unrelated lint noise. The globs and the rule entries live in
`lib/js_boundaries/boundaries.js`, and
`lib/js_boundaries/__tests__/boundaries.test.js` checks them by linting sample
code through the real config.

- **Scope:** `app/javascript/**` and `engines/*/app/javascript/**`. Test files
  (`**/__tests__/**`) are exempt.
- **Editor stack** (`react`, `react-dom`, `react-dom/*`, `lexical`,
  `@lexical/*`): forbidden outside the editor area.
- **Lit** (`lit`, `lit/*`): forbidden outside the tree-row components.
- **Only static imports and re-exports are checked.** `import("lexical")` and
  `import("../modules/lexical_inline_editor.jsx")` are allowed everywhere,
  which is how the lazy-loading policy below works.
- **Exceptions** are listed in `EXCEPTIONS` in `lib/js_boundaries/boundaries.js`.
  Each one names a single file and the single library group it may import.
  Every exception is debt. Today there is one:
  `modules/creative_row_editor.js` imports `$getSelection` from `lexical` and
  imports `createInlineEditor` statically. It goes away when the row editor
  starts loading the editor through the lazy loader.

Run it locally with `npm run lint:js`.

The complexity ratchet (`lib/js_complexity`, `bin/js_complexity.mjs`) does not
read `eslint.config.js`. It drives ESLint's `Linter` with a config value built
from `.eslint_metrics.yml`; see [complexity_budget.md](complexity_budget.md).

### Lazy-loading policy

- React, React DOM and Lexical must never reach the initial `application.js`
  bundle. Code outside the editor area loads the editor with
  `await import(...)` when the user actually starts editing. esbuild code
  splitting then puts the editor in its own chunk.
- Other heavy, rarely used libraries (for example `mermaid`, `pdfjs-dist`,
  `highlight.js` languages) follow the same pattern: a dynamic `import()` at the
  point of use, not a top-level import in a module that every page loads.
- Lit is small and the tree is on the main screen, so the tree-row components
  may be imported statically.

### Bundle budget

Production builds (`RAILS_ENV`/`NODE_ENV=production` or `--minify`) are
minified and code-split; chunks are named `[name]-[hash].digested.js` so
Propshaft serves them at the exact paths esbuild writes into `import`
statements. CI runs `npm run build -- --check-budget`
(`script/bundle_budget.cjs`), which sums the gzip size of `application.js` and
every chunk it statically imports — what the landing and tree pages download
before first render — and fails above 768 KiB. If the check fails, find out what entered the initial chunk (usually a
new static import of a heavy library) and turn that import into a dynamic
`import()`. Raise the budget only as a deliberate, reviewed change.

### Type checking

`tsconfig.json` sets `allowJs: true`, `checkJs: false` and `noEmit: true`,
targets ESNext with `moduleResolution: "bundler"`, and includes the same
JavaScript directories. Because `checkJs` is off, `tsc` type-checks a file only
when the file opts in. It runs in CI as `npm run typecheck`.

To opt a file in:

1. Add `// @ts-check` as the first line.
2. Annotate exported functions with JSDoc (`@param`, `@returns`, `@typedef`).
   `strict` is on, so be precise about `null` and `undefined`.
3. Run `npm run typecheck` and fix what it reports. Prefer real fixes over
   `@ts-ignore`, and leave the file unchecked rather than silencing it
   wholesale.

Start with small, pure modules (no DOM-heavy or third-party imports). The
current examples are `modules/creative_progress.js` and
`modules/html_content_empty.js`.

## How to add a new screen

1. **Start on the server.** Add a controller action and a ViewComponent or ERB
   view. Use Turbo Frames or Streams for partial updates.
2. **Add behavior with Stimulus.** Put a controller under the engine's
   `app/javascript/controllers/` and keep state in the DOM (`data-*` values and
   targets).
3. **Do not use Lit or React for a new screen.** If a list re-renders so often
   that server rendering is too slow, measure it first, then propose extending
   the Lit boundary in this ADR (and in `TREE_ROW_FILES`) in the same PR.
4. **Need rich text?** Reuse the inline editor through its lazy loader. Do not
   import React or Lexical directly.
5. **Run** `npm run lint:js`, `npm run typecheck` and `npm test` before opening
   the PR.

## Consequences

- **Positive:** The initial bundle stays small because the editor stack can only
  arrive through a dynamic import. Most screens need no client framework. A new
  React, Lexical or Lit import outside its area fails CI with a message pointing
  here.
- **Positive:** Types arrive gradually without a TypeScript build step. esbuild
  still bundles plain JavaScript.
- **Negative:** Three rendering technologies remain, so contributors must know
  which one applies where. This ADR and the lint error message are the guide.
- **Negative:** The boundary is enforced by file globs. Moving or renaming
  editor or tree-row files means updating `lib/js_boundaries/boundaries.js`
  (its tests fail when a glob stops matching any file).
- **Follow-up:** Remove the `creative_row_editor.js` exception once the editor
  loads lazily. Consider replacing React inside the editor with Lexical's
  framework-free API to drop React from the editor chunk.
