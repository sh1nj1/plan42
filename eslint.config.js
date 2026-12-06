// ESLint flat config. It configures ONLY the frontend paradigm boundaries
// (which files may import React/Lexical and Lit); see lib/js_boundaries and
// docs/frontend-architecture.md. Run with `npm run lint:js`.
//
// The complexity ratchet (lib/js_complexity, bin/js_complexity.mjs) does not
// read this file: it drives ESLint's Linter with its own config value, built
// from .eslint_metrics.yml.
import { boundaryConfig } from "./lib/js_boundaries/boundaries.js";

export default boundaryConfig();
