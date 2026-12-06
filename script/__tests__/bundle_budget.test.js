import { jest } from "@jest/globals";
import budget from "../bundle_budget.cjs";

const { checkBundleBudget, initialOutputs } = budget;

const outputs = {
  "entry.js": {
    imports: [
      { path: "shared.js", kind: "import-statement" },
      { path: "lazy.js", kind: "dynamic-import" },
      { path: "/assets/external.js", kind: "import-statement", external: true },
    ],
  },
  "shared.js": { imports: [{ path: "entry-only.js", kind: "import-statement" }] },
  "entry-only.js": { imports: [{ path: "shared.js", kind: "import-statement" }] },
  "lazy.js": { imports: [] },
};

describe("initialOutputs", () => {
  it("follows static imports once and skips dynamic and external imports", () => {
    expect([...initialOutputs(outputs, "entry.js")]).toEqual(["entry.js", "shared.js", "entry-only.js"]);
  });

  it("fails when a referenced output is missing", () => {
    expect(() => initialOutputs({ "entry.js": { imports: [{ path: "gone.js", kind: "import-statement" }] } }, "entry.js"))
      .toThrow("Missing JavaScript output: gone.js");
  });
});

describe("checkBundleBudget", () => {
  const read = (path) => Buffer.from(`content of ${path}`);

  it("reports the gzip total of the initial outputs", () => {
    const log = jest.fn();
    const bytes = checkBundleBudget(outputs, { entry: "entry.js", read, log });

    expect(bytes).toBeGreaterThan(0);
    expect(log).toHaveBeenCalledWith(expect.stringMatching(/KiB gzip across 3 files$/));
  });

  it("throws when the initial outputs exceed the budget", () => {
    expect(() => checkBundleBudget(outputs, { entry: "entry.js", read, log: () => {}, limitKiB: 0 }))
      .toThrow("exceeds the 0 KiB gzip budget");
  });

  it("defaults to the built application entry", () => {
    expect(() => checkBundleBudget({}, { log: () => {} }))
      .toThrow("Missing JavaScript output: app/assets/builds/application.js");
  });
});
