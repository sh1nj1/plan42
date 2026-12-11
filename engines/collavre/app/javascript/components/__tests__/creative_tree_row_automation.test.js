/** @jest-environment jsdom */
import { jest } from "@jest/globals";
import {
  applyRowAutomation, automationLabels, loopIcon, loopStateLabel
} from "../creative_tree_row_automation";
import { applyRowProperties, createRow } from "../../creatives/tree_renderer";

beforeAll(() => {
  if (typeof globalThis.customElements === "undefined") {
    globalThis.customElements = window.customElements;
  }
});

const LABELS = JSON.stringify({
  badge: { one: "%{count} rule here", other: "%{count} rules here" },
  states: { running: "Running", paused: "Paused" }
});

async function mountRow(automation, { container = document.body } = {}) {
  await import("../creative_tree_row.js");
  const el = document.createElement("creative-tree-row");
  Object.assign(el, { creativeId: "1", level: 1, descriptionHtml: "<p>Tasks</p>" });
  container.appendChild(el);
  applyRowAutomation(el, { automation });
  await el.updateComplete;
  return el;
}

afterEach(() => {
  document.body.innerHTML = "";
});

describe("creative-tree-row automation indicators", () => {
  test("renders the ⚡ badge and the loop indicator in tree view", async () => {
    const host = document.createElement("div");
    host.dataset.automationLabels = LABELS;
    document.body.appendChild(host);
    const el = await mountRow(
      { rule_count: 2, loop: { state: "running", iteration: 3, max: 10, agent_name: "Claude" } },
      { container: host }
    );

    const badge = el.querySelector(".creative-automation-badge");
    expect(badge.textContent).toBe("⚡ 2");
    expect(badge.getAttribute("title")).toBe("2 rules here");
    const indicator = el.querySelector(".creative-loop-indicator");
    expect(indicator.textContent).toBe("🔄");
    expect(indicator.dataset.state).toBe("running");
    expect(indicator.getAttribute("title")).toBe("Running · 3/10 @Claude");
    expect(indicator.getAttribute("aria-label")).toBe("Running · 3/10 @Claude");
  });

  test("uses the singular badge label and English defaults without labels", async () => {
    const el = await mountRow({ rule_count: 1, loop: { state: "completed", iteration: 4, max: 10 } });

    expect(el.querySelector(".creative-automation-badge").getAttribute("title")).toBe("1 automation rule applies here");
    expect(el.querySelector(".creative-loop-indicator").textContent).toBe("✓");
    expect(el.querySelector(".creative-loop-indicator").getAttribute("title")).toBe("completed · 4/10");
  });

  test("falls back to the plural default when a label form is missing", async () => {
    const host = document.createElement("div");
    host.dataset.automationLabels = JSON.stringify({ badge: {} });
    document.body.appendChild(host);
    const el = await mountRow({ rule_count: 1, loop: null }, { container: host });

    expect(el.querySelector(".creative-automation-badge").getAttribute("title")).toBe("1 automation rules apply here");
    expect(el.querySelector(".creative-loop-indicator")).toBeNull();
  });

  test("a loop without rules shows only the indicator", async () => {
    const el = await mountRow({ rule_count: 0, loop: { state: "paused", iteration: 2, max: 5 } });

    expect(el.querySelector(".creative-automation-badge")).toBeNull();
    expect(el.querySelector(".creative-loop-indicator").textContent).toBe("⏸");
  });

  test("document view hides both", async () => {
    const host = document.createElement("div");
    host.dataset.viewMode = "document";
    document.body.appendChild(host);
    const el = await mountRow({ rule_count: 2, loop: null }, { container: host });

    expect(el.querySelector(".creative-automation")).toBeNull();
  });

  test("rows without automation, or with an unreadable payload, render none", async () => {
    const el = await mountRow(null);
    expect(el.querySelector(".creative-automation")).toBeNull();

    el.dataset.automation = "{";
    el.requestUpdate();
    await el.updateComplete;
    expect(el.querySelector(".creative-automation")).toBeNull();
  });

  test("tree nodes apply their automation and broadcasts can clear it", async () => {
    await import("../creative_tree_row.js");
    const row = createRow({ id: 5, inline_editor_payload: { automation: { rule_count: 1, loop: null } } });
    document.body.appendChild(row);
    await row.updateComplete;
    expect(row.querySelector(".creative-automation-badge").textContent).toBe("⚡ 1");

    applyRowProperties(row, { id: 5, inline_editor_payload: { description_raw_html: "<p>x</p>" } });
    await row.updateComplete;
    expect(row.querySelector(".creative-automation-badge")).not.toBeNull();

    applyRowProperties(row, { id: 5, inline_editor_payload: { automation: null } });
    await row.updateComplete;
    expect(row.dataset.automation).toBeUndefined();
    expect(row.querySelector(".creative-automation")).toBeNull();
  });
});

describe("applyRowAutomation", () => {
  test("ignores nodes without the key and unchanged payloads", () => {
    const row = { dataset: {}, requestUpdate: jest.fn() };
    applyRowAutomation(row, {});
    applyRowAutomation(null, { automation: null });
    applyRowAutomation(row, null);
    expect(row.requestUpdate).not.toHaveBeenCalled();

    applyRowAutomation(row, { automation: { rule_count: 1 } });
    applyRowAutomation(row, { automation: { rule_count: 1 } });
    expect(row.requestUpdate).toHaveBeenCalledTimes(1);
  });

  test("works on rows that are not rendered yet", () => {
    const row = { dataset: {} };
    applyRowAutomation(row, { automation: { rule_count: 3 } });
    expect(JSON.parse(row.dataset.automation)).toEqual({ rule_count: 3 });
  });
});

describe("automation labels and states", () => {
  test("reads labels from the nearest host and tolerates bad JSON", () => {
    const host = document.createElement("div");
    host.dataset.automationLabels = "not json";
    const child = document.createElement("span");
    host.appendChild(child);

    expect(automationLabels(child)).toEqual({});
    expect(automationLabels(document.createElement("span"))).toEqual({});
    expect(automationLabels(null)).toEqual({});
  });

  test("maps loop states to icons and labels", () => {
    expect(loopIcon("pending_verification")).toBe("🔄");
    expect(loopIcon("max_reached")).toBe("✓");
    expect(loopIcon("stuck")).toBe("⏸");
    expect(loopStateLabel({ states: { stuck: "Stuck" } }, "stuck")).toBe("Stuck");
    expect(loopStateLabel({}, "awaiting_user")).toBe("awaiting_user");
  });
});
