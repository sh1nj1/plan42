import path from "node:path";
import { fileURLToPath } from "node:url";

import { ESLint, Linter } from "eslint";
import { globSync } from "glob";

import config from "../../../eslint.config.js";
import { EDITOR_FILES, EXCEPTIONS, GROUPS, TREE_ROW_FILES, restrictImports } from "../boundaries.js";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../../..");
const COLLAVRE = "engines/collavre/app/javascript";

// Lint a source string as if it lived at `file` (repo-relative), through the
// real eslint.config.js resolved from the repository root — the same lookup
// `npm run lint:js` does — and return the restricted import sources reported.
async function restricted(source, file) {
  const eslint = new ESLint({ cwd: ROOT });
  const [result] = await eslint.lintText(source, { filePath: path.join(ROOT, file) });
  return result.messages.map((message) => {
    expect(message.ruleId).toBe("no-restricted-imports");
    return message.message.match(/'([^']+)' import/)[1];
  });
}

const EDITOR_IMPORTS = [
  'import React from "react"',
  'import { createRoot } from "react-dom/client"',
  'import { $getRoot } from "lexical"',
  'import { LexicalComposer } from "@lexical/react/LexicalComposer"',
  'export { $createListNode } from "@lexical/list"',
].join("\n");
const LIT_IMPORTS = ['import { LitElement } from "lit"', 'import { repeat } from "lit/directives/repeat.js"'].join("\n");
const ALL = ["react", "react-dom/client", "lexical", "@lexical/react/LexicalComposer", "@lexical/list"];

describe("frontend boundaries (eslint.config.js)", () => {
  test("ordinary app code may import neither the editor stack nor Lit", async () => {
    for (const file of ["app/javascript/application.js", `${COLLAVRE}/controllers/x_controller.js`, "engines/collavre_plan/app/javascript/modules/x.js"]) {
      expect(await restricted(`${EDITOR_IMPORTS}\n${LIT_IMPORTS}`, file)).toEqual([...ALL, "lit", "lit/directives/repeat.js"]);
    }
  });

  test("the editor area may import React and Lexical but not Lit", async () => {
    for (const file of [
      `${COLLAVRE}/components/InlineLexicalEditor.jsx`,
      `${COLLAVRE}/components/EmojiPicker.js`,
      `${COLLAVRE}/components/plugins/x_plugin.jsx`,
      `${COLLAVRE}/lib/lexical/nested/x_node.js`,
      `${COLLAVRE}/modules/lexical_inline_editor.jsx`,
      `${COLLAVRE}/modules/lazy_inline_editor.js`,
    ]) {
      expect(await restricted(`${EDITOR_IMPORTS}\n${LIT_IMPORTS}`, file)).toEqual(["lit", "lit/directives/repeat.js"]);
    }
  });

  test("tree-row components may import Lit but not the editor stack", async () => {
    for (const file of [`${COLLAVRE}/components/creative_tree_row.js`, `${COLLAVRE}/components/creative_header_progress.js`]) {
      expect(await restricted(`${EDITOR_IMPORTS}\n${LIT_IMPORTS}`, file)).toEqual(ALL);
    }
  });

  test("a non-editor .js file in components/ is not part of the editor area", async () => {
    expect(await restricted(EDITOR_IMPORTS, `${COLLAVRE}/components/creative_tree_widget.js`)).toEqual(ALL);
  });

  test("the editor may be loaded lazily from anywhere", async () => {
    const source = 'export const load = () => import("../modules/lexical_inline_editor.jsx").then(() => import("lexical"))';
    expect(await restricted(source, `${COLLAVRE}/controllers/x_controller.js`)).toEqual([]);
  });

  test("lookalike packages and relative paths are not restricted", async () => {
    const source = ['import a from "react-hot-toast"', 'import b from "./react"', 'import c from "lexical-extra"', 'import d from "lite"', 'import e from "../lib/lit_helpers"'].join("\n");
    expect(await restricted(source, "app/javascript/application.js")).toEqual([]);
  });

  test("tests are exempt", async () => {
    expect(await restricted(`${EDITOR_IMPORTS}\n${LIT_IMPORTS}`, `${COLLAVRE}/controllers/__tests__/x.test.js`)).toEqual([]);
  });

  test("each exception allows only its library, only in its file", async () => {
    expect(EXCEPTIONS.map(({ files }) => files)).toEqual([[`${COLLAVRE}/modules/creative_row_editor.js`]]);
    expect(await restricted(`${EDITOR_IMPORTS}\n${LIT_IMPORTS}`, `${COLLAVRE}/modules/creative_row_editor.js`)).toEqual(["lit", "lit/directives/repeat.js"]);
    expect(await restricted(EDITOR_IMPORTS, `${COLLAVRE}/modules/creative_row_editor_helpers.js`)).toEqual(ALL);
  });

  test("the error message points at the architecture doc", () => {
    const linter = new Linter();
    const messages = linter.verify('import "lit"', config, "app/javascript/x.js");
    expect(messages).toHaveLength(1);
    expect(messages[0].message).toContain(GROUPS.lit.message);
    expect(messages[0].message).toContain("docs/frontend-architecture.md");
  });
});

describe("boundary globs", () => {
  // A renamed or moved file would silently fall out of its area, so every glob
  // must still match at least one real file.
  test.each([...EDITOR_FILES, ...TREE_ROW_FILES, ...EXCEPTIONS.flatMap(({ files }) => files)])("%s matches a file", (pattern) => {
    expect(globSync(pattern, { cwd: ROOT, ignore: "**/__tests__/**" }).length).toBeGreaterThan(0);
  });
});

describe("restrictImports", () => {
  test("restricts every group by default", () => {
    expect(restrictImports()).toEqual(["error", { patterns: Object.values(GROUPS) }]);
  });

  test("turns the rule off when every group is allowed", () => {
    expect(restrictImports(Object.keys(GROUPS))).toBe("off");
  });
});
