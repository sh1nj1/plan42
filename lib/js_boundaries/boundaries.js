// Frontend paradigm boundaries, enforced with ESLint's `no-restricted-imports`.
// See docs/frontend-architecture.md for the decision behind them.
//
//   - Server-rendered ViewComponent/ERB + Turbo + Stimulus is the default for
//     every screen and needs none of the libraries below.
//   - Lit is reserved for the frequently re-rendered creative tree rows.
//   - React + Lexical are reserved for the rich-text editor, which everything
//     else must reach through a dynamic `import()` so it stays out of the
//     initial bundle (`no-restricted-imports` only sees static imports and
//     re-exports, so a lazy `import()` is allowed by construction).
//
// The file lists are globs relative to the repository root, kept here as data
// so lib/js_boundaries/__tests__ can assert against exactly what CI enforces.
// Only the boundary rule is configured: this is not a style linter.

const COLLAVRE = "engines/collavre/app/javascript";

// Every application JavaScript file the boundary applies to.
export const APP_FILES = [
  "app/javascript/**/*.{js,jsx,mjs}",
  "engines/*/app/javascript/**/*.{js,jsx,mjs}",
];

// Tests import whatever they exercise; the boundary is about shipped code.
export const TEST_FILES = ["**/__tests__/**"];

// The rich-text editor area: the only place React and Lexical may be imported.
export const EDITOR_FILES = [
  `${COLLAVRE}/components/*.jsx`,
  `${COLLAVRE}/components/EmojiPicker.js`,
  `${COLLAVRE}/components/HeadingButtons.js`,
  `${COLLAVRE}/components/plugins/**`,
  `${COLLAVRE}/lib/lexical/**`,
  // lexical_inline_editor.jsx today; also covers a lazy loader next to it.
  `${COLLAVRE}/modules/*inline_editor*`,
];

// The Lit tree-row components: the only place Lit may be imported.
export const TREE_ROW_FILES = [
  `${COLLAVRE}/components/creative_tree_row*.js`,
  `${COLLAVRE}/components/creative_header_progress.js`,
];

// Known violations, each narrowed to the single file and the single library it
// needs. Every entry is debt: remove it once the file stops importing the
// library statically.
//
// creative_row_editor.js mounts the inline editor and reads the Lexical
// selection (`$getSelection`) to decide when arrow keys leave the editor. It is
// editor glue rather than an editor file; moving it behind the lazy editor
// loader removes this exception.
export const EXCEPTIONS = [
  { files: [`${COLLAVRE}/modules/creative_row_editor.js`], allow: ["editor"] },
];

export const GROUPS = {
  editor: {
    regex: "^(react|react-dom|lexical|@lexical/.+)(/.*)?$",
    message:
      "React and Lexical belong to the rich-text editor only (see docs/frontend-architecture.md). " +
      "Load the editor with a dynamic import() instead.",
  },
  lit: {
    regex: "^lit(/.*)?$",
    message:
      "Lit is reserved for the creative tree row components (see docs/frontend-architecture.md). " +
      "Use ViewComponent/ERB + Stimulus instead.",
  },
};

// The `no-restricted-imports` entry that forbids every group except `allow`.
export function restrictImports(allow = []) {
  const patterns = Object.entries(GROUPS)
    .filter(([name]) => !allow.includes(name))
    .map(([, { regex, message }]) => ({ regex, message }));
  return patterns.length === 0 ? "off" : ["error", { patterns }];
}

// The flat config. Later objects override earlier ones for the same rule, so
// the order is: everything restricted, then each area's allowance, then the
// exceptions, then tests switched off.
export function boundaryConfig() {
  return [
    {
      files: APP_FILES,
      languageOptions: {
        ecmaVersion: "latest",
        sourceType: "module",
        parserOptions: { ecmaFeatures: { jsx: true } },
      },
      linterOptions: { reportUnusedDisableDirectives: "off" },
      rules: { "no-restricted-imports": restrictImports() },
    },
    { files: EDITOR_FILES, rules: { "no-restricted-imports": restrictImports(["editor"]) } },
    { files: TREE_ROW_FILES, rules: { "no-restricted-imports": restrictImports(["lit"]) } },
    ...EXCEPTIONS.map(({ files, allow }) => ({
      files,
      rules: { "no-restricted-imports": restrictImports(allow) },
    })),
    { files: TEST_FILES, rules: { "no-restricted-imports": "off" } },
  ];
}
