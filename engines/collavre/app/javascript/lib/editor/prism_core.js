// Evaluate Prism core (in manual mode) before any Prism language component.
//
// The components (prismjs/components/*) are plain scripts that extend the
// global `Prism`, while `prismjs` itself is CommonJS that esbuild evaluates
// lazily at its first `require`. With code splitting, the components can land
// in a chunk shared by the lazily loaded editor and code highlighter, where
// esbuild hoists their top-level code ahead of the `require` that lives in an
// importing module from another chunk, so they run before Prism exists. Every
// lazy entry imports this module first, which puts that `require` at the top
// of the shared chunk. Modules that use Prism still import `prismjs` directly
// right after this one (Jest links CommonJS siblings before this ES module).
import "./prism_manual"
import "prismjs"
