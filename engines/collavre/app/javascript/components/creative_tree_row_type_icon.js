import { html, nothing } from "lit";

// Registry icon for a row's type (e.g. ⚡ for a workflow rule), rendered before
// the title. The server sends it with the row payload; rows without one get none.
export function renderTypeIcon(row) {
  if (!row.typeIcon) return nothing;
  const label = row.typeIconLabel || nothing;
  return html`<span class="creative-type-icon" role="img" aria-label=${label} title=${label}>${row.typeIcon}</span>`;
}
