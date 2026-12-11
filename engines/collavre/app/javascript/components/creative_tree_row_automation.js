import { html, nothing } from "lit";
import { isDocumentView } from "./creative_tree_row_document_view";

// Automation indicators of a tree row: the ⚡ badge (rules linked through the
// row's own chat contexts) and the loop state icon (`🔄`; progress and agent
// stay in its tooltip). The server sends them as the node's `automation` (see
// Creatives::AutomationIndex); the row keeps the payload in its dataset so a
// Turbo snapshot restores it. Document view hides both so they do not get in
// the way of reading.

const LABELS_SELECTOR = "[data-automation-labels]";
const ACTIVE_STATES = new Set(["running", "pending_verification"]);
const FINISHED_STATES = new Set(["completed", "max_reached"]);
const DEFAULT_BADGE = { one: "%{count} automation rule applies here", other: "%{count} automation rules apply here" };

const parsedLabels = new Map();

function parseJson(raw) {
  try {
    return JSON.parse(raw);
  } catch {
    return null;
  }
}

// Labels come from the nearest `data-automation-labels` (i18n JSON).
export function automationLabels(element) {
  const raw = element?.closest?.(LABELS_SELECTOR)?.dataset.automationLabels;
  if (!raw) return {};
  if (!parsedLabels.has(raw)) parsedLabels.set(raw, parseJson(raw) || {});
  return parsedLabels.get(raw);
}

export function loopIcon(state) {
  if (ACTIVE_STATES.has(state)) return "🔄";
  return FINISHED_STATES.has(state) ? "✓" : "⏸";
}

export function loopStateLabel(labels, state) {
  return labels.states?.[state] || state;
}

// Stores `node.automation` on the row when the node carries the key (a null
// value clears it) and re-renders only on change.
export function applyRowAutomation(row, node) {
  if (!row || !node || !Object.prototype.hasOwnProperty.call(node, "automation")) return;
  const next = node.automation ? JSON.stringify(node.automation) : "";
  if ((row.dataset.automation || "") === next) return;
  if (next) row.dataset.automation = next;
  else delete row.dataset.automation;
  row.requestUpdate?.();
}

function badgeTitle(labels, count) {
  const forms = labels.badge || DEFAULT_BADGE;
  const template = (count === 1 ? forms.one : forms.other) || DEFAULT_BADGE.other;
  return template.replace("%{count}", count);
}

function renderBadge(count, labels) {
  if (!count) return nothing;
  const title = badgeTitle(labels, count);
  return html`<span class="creative-automation-badge" role="img" aria-label=${title} title=${title}>⚡ ${count}</span>`;
}

function renderLoop(loop, labels) {
  if (!loop) return nothing;
  const progress = `${loop.iteration}/${loop.max}`;
  const agent = loop.agent_name ? ` @${loop.agent_name}` : "";
  const title = `${loopStateLabel(labels, loop.state)} · ${progress}${agent}`;
  return html`<span class="creative-loop-indicator" data-state=${loop.state} role="img" aria-label=${title} title=${title}>${loopIcon(loop.state)}</span>`;
}

export function renderAutomation(row) {
  if (isDocumentView(row)) return nothing;
  const automation = row.dataset.automation ? parseJson(row.dataset.automation) : null;
  if (!automation) return nothing;
  const labels = automationLabels(row);
  return html`<span class="creative-automation">${renderBadge(automation.rule_count, labels)}${renderLoop(automation.loop, labels)}</span>`;
}
