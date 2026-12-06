// Check all tracked application JavaScript against reviewed HTML insertion sites.
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { Linter } from "eslint";
import plugin from "eslint-plugin-no-unsanitized";

const allowlist = JSON.parse(readFileSync(new URL("./js_output_safety_allowlist.json", import.meta.url), "utf8"));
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
  return linter.verify(source, config, file).filter(({ severity }) => severity === 2).map((finding) => {
    // Match exact expressions across line shifts and count duplicate occurrences.
    const parts = lines.slice(finding.line - 1, finding.endLine ?? finding.line);
    if (finding.endColumn) parts[parts.length - 1] = parts.at(-1).slice(0, finding.endColumn - 1);
    parts[0] = parts[0].slice(finding.column - 1);
    const expression = parts.join("\n");
    return { ...finding, expression: expression.trim() };
  });
}


for (const file of git("ls-files", "-z").split("\0")) {
  if (!/^(app|engines\/[^/]+\/app)\/javascript\/.*\.m?js$/.test(file) ||
      /(^|\/)__tests__\/|\.(spec|test)\.m?js$/.test(file)) continue;

  const approved = new Map(Object.entries(allowlist[file]?.expressions ?? {}));
  for (const finding of findings(readFileSync(file, "utf8"), file)) {
    const remaining = approved.get(finding.expression) ?? 0;
    if (finding.ruleId && remaining > 0) {
      approved.set(finding.expression, remaining - 1);
      continue;
    }
    console.error(`${file}:${finding.line}:${finding.column} ${finding.message}`);
    process.exitCode = 1;
  }
}
