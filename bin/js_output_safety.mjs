// Compare ESLint findings in changed application JavaScript against the merge base.
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { Linter } from "eslint";
import plugin from "eslint-plugin-no-unsanitized";

const linter = new Linter();
const escape = { methods: ["DOMPurify.sanitize"], taggedTemplates: ["safeHtml"] };
const config = {
  linterOptions: { noInlineConfig: true },
  plugins: { "no-unsanitized": plugin },
  rules: {
    "no-unsanitized/property": ["error", { escape }],
    "no-unsanitized/method": ["error", { escape }],
  },
};

function git(...args) {
  return execFileSync("git", args, { encoding: "utf8" });
}

function findings(source, file) {
  const lines = source.split("\n");
  return linter.verify(source, config, file).map((finding) => {
    // Keep identical findings across line shifts, but count duplicate expressions.
    const parts = lines.slice(finding.line - 1, finding.endLine ?? finding.line);
    if (finding.endColumn) parts[parts.length - 1] = parts.at(-1).slice(0, finding.endColumn - 1);
    parts[0] = parts[0].slice(finding.column - 1);
    const expression = parts.join("\n");
    const key = JSON.stringify([finding.ruleId, expression.trim()]);
    return { ...finding, key };
  });
}

const base = git("merge-base", process.argv[2] ?? "origin/main", "HEAD").trim();
const diff = git("diff", "--name-status", "--find-renames", "--diff-filter=AMRT", "-z", base)
  .split("\0");
for (let index = 0; index < diff.length - 1;) {
  const status = diff[index++];
  const oldFile = diff[index++];
  const file = status.startsWith("R") ? diff[index++] : oldFile;
  if (!/^(app|engines\/[^/]+\/app)\/javascript\/.*\.m?js$/.test(file) ||
      /(^|\/)__tests__\/|\.(spec|test)\.m?js$/.test(file)) continue;

  const baseline = new Map();
  if (status !== "A") {
    for (const { key } of findings(git("show", `${base}:${oldFile}`), file)) {
      baseline.set(key, (baseline.get(key) ?? 0) + 1);
    }
  }

  for (const finding of findings(readFileSync(file, "utf8"), file)) {
    const remaining = baseline.get(finding.key) ?? 0;
    if (remaining > 0) {
      baseline.set(finding.key, remaining - 1);
      continue;
    }
    console.error(`${file}:${finding.line}:${finding.column} ${finding.message}`);
    process.exitCode = 1;
  }
}
