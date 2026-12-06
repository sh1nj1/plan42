/** @jest-environment node */
import { execFileSync, spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const checker = fileURLToPath(new URL("../../../bin/js_output_safety.mjs", import.meta.url));
const approvedPath = "engines/collavre/app/javascript/lib/workspace_tree_visibility.js";
const approvedExpression = "toggle.innerHTML = CHEVRON_COLLAPSED\n";
let repo;

beforeEach(() => {
  repo = mkdtempSync(join(tmpdir(), "js-output-safety-"));
  execFileSync("git", ["init", "-q"], { cwd: repo });
});

afterEach(() => {
  rmSync(repo, { recursive: true, force: true });
});

function check(files) {
  for (const [path, source] of Object.entries(files)) {
    const file = join(repo, path);
    mkdirSync(dirname(file), { recursive: true });
    writeFileSync(file, source);
    execFileSync("git", ["add", "--", path], { cwd: repo });
  }
  return spawnSync(process.execPath, [checker], { cwd: repo, encoding: "utf8" });
}

test("accepts escaped text and skips test fixtures", () => {
  const result = check({
    "app/javascript/example.js": "element.innerHTML = safeHtml`<p>${label}</p>`\n",
    "app/javascript/__tests__/example.test.js": "element.innerHTML = fixture\n",
  });
  expect(result.status).toBe(0);
});

test("rejects a new dynamic assignment even with an ESLint suppression comment", () => {
  const result = check({
    "app/javascript/example.js": "// eslint-disable-next-line no-unsanitized/property\nelement.innerHTML = label\n",
  });
  expect(result.status).toBe(1);
  expect(result.stderr).toContain("app/javascript/example.js:2:");
});

test("accepts an approved expression only at its recorded path and count", () => {
  expect(check({ [approvedPath]: approvedExpression }).status).toBe(0);

  const result = check({
    [approvedPath]: approvedExpression.repeat(2),
    "app/javascript/example.js": approvedExpression,
  });
  expect(result.status).toBe(1);
  expect(result.stderr).toContain(`${approvedPath}:2:`);
  expect(result.stderr).toContain("app/javascript/example.js:1:");
});
