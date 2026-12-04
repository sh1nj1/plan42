/** @jest-environment jsdom */
import { applyInlineDataset } from "../../modules/creative_inline_dataset";

beforeAll(() => {
  if (typeof globalThis.customElements === "undefined") {
    globalThis.customElements = window.customElements;
  }
});

async function mountRow(props) {
  await import("../creative_tree_row.js");
  const el = document.createElement("creative-tree-row");
  Object.assign(el, props);
  document.body.appendChild(el);
  await el.updateComplete;
  return el;
}

afterEach(() => {
  document.body.innerHTML = "";
});

describe("creative-tree-row type icon", () => {
  test("rows without a type icon render none", async () => {
    const el = await mountRow({ creativeId: "1", level: 1, descriptionHtml: "<p>Doc</p>" });
    expect(el.querySelector(".creative-type-icon")).toBeNull();
  });

  test.each([
    [1, false],
    [2, true],
    [4, false]
  ])("renders the icon before the title at level %i (has children: %s)", async (level, hasChildren) => {
    const el = await mountRow({ creativeId: "2", level, hasChildren, descriptionHtml: "<p>Rule</p>" });
    applyInlineDataset(el, { type_icon: "⚡", type_icon_label: "Workflow rule" });
    await el.updateComplete;

    const icon = el.querySelector(".creative-type-icon");
    expect(icon.textContent).toBe("⚡");
    expect(icon.getAttribute("role")).toBe("img");
    expect(icon.getAttribute("aria-label")).toBe("Workflow rule");
    expect(icon.getAttribute("title")).toBe("Workflow rule");
    expect(icon.nextElementSibling.classList.contains("creative-content")).toBe(true);
  });

  test("an icon without a label omits the accessible name, and clearing removes it", async () => {
    const el = await mountRow({ creativeId: "3", level: 1, descriptionHtml: "<p>Rule</p>" });
    el.dataset.typeIcon = "⚡";
    await el.updateComplete;
    expect(el.querySelector(".creative-type-icon").hasAttribute("aria-label")).toBe(false);

    applyInlineDataset(el, { type_icon: null, type_icon_label: null });
    await el.updateComplete;
    expect(el.querySelector(".creative-type-icon")).toBeNull();
  });
});
