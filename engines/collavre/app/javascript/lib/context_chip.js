import { escapeHtmlAttribute, escapeHtmlText } from './html_escape.js'

// Parts of a linked-context chip in the chat context bar. A context that holds
// workflow rules (the server's `rule_count`) shows ⚡ in place of the link icon.
export const CONTEXT_LINK_ICON = '<svg xmlns="http://www.w3.org/2000/svg" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M10 13a5 5 0 0 0 7.54.54l3-3a5 5 0 0 0-7.07-7.07l-1.72 1.71"/><path d="M14 11a5 5 0 0 0-7.54-.54l-3 3a5 5 0 0 0 7.07 7.07l1.71-1.71"/></svg>'
export const RULE_CONTEXT_ICON = '<span class="context-rule-icon" aria-hidden="true">⚡</span>'
export const DEFAULT_INHERITED_LABEL = 'Inherited from parent'
export const DEFAULT_SYSTEM_LABEL = 'System'
const DEFAULT_RULE_LABEL = 'Automation rules apply from this context'

export function hasRules(context) {
    return context.rule_count > 0
}

// The badge naming a context's origin in the context list popup: system
// contexts (registered by features such as PDD) win over inherited ones.
export function contextBadge(context, labels = {}) {
    if (context.system) return labels.systemContextLabel || DEFAULT_SYSTEM_LABEL
    return context.inherited ? (labels.inheritedLabel || DEFAULT_INHERITED_LABEL) : null
}

// +labels+ is the list's dataset (`ruleContextLabel`, `inheritedLabel`,
// `systemContextLabel`). The title is plain text; the caller escapes it.
// `badge` is the escaped System badge markup, empty for other contexts.
export function contextChip(context, labels = {}) {
    const rules = hasRules(context)
    const title = [
        rules && (labels.ruleContextLabel || DEFAULT_RULE_LABEL),
        contextBadge(context, labels)
    ].filter(Boolean).join(' · ')
    const classes = [
        context.disabled && 'context-disabled', context.inherited && 'context-inherited', context.system && 'context-system'
    ].filter(Boolean).join(' ')
    const badge = context.system ? `<span class="context-system-badge">${escapeHtmlText(contextBadge(context, labels))}</span>` : ''
    return { icon: rules ? RULE_CONTEXT_ICON : CONTEXT_LINK_ICON, title, classes, badge }
}

const DEFAULT_REMOVE_LABEL = 'Remove context'

// How a context can be removed from the current creative: 'own' for one the
// user (an admin) added here, 'system' for a system context the server marks
// `removable` for writers, null when it cannot be removed (inherited, etc.).
// +movable+ is "the user manages contexts and this one is theirs to move".
export function contextRemoval(context, movable) {
    if (movable) return 'own'
    return context.system && context.removable ? 'system' : null
}

// Accessible name of the remove control for a +removal+ kind, null for none.
export function removeLabel(removal, labels = {}) {
    if (removal === 'system') return labels.removeSystemContextLabel || DEFAULT_REMOVE_LABEL
    return removal ? (labels.removeContextLabel || DEFAULT_REMOVE_LABEL) : null
}

// The chip's remove button. +movable+ contexts are the user's own (admins);
// a system context carries the server's `removable` for writers and is marked
// so the click goes to its own endpoint (lib/context_removal.js).
export function removeButton(context, movable, labels) {
    const removal = contextRemoval(context, movable)
    if (!removal) return ''
    const system = removal === 'system'

    const label = escapeHtmlAttribute(labels.removeSystemContextLabel || '')
    const extra = system ? ` data-system="true" title="${label}" aria-label="${label}"` : ''
    return `<button class="delete-context-btn" data-action="click->comments--contexts#removeContext" data-context-id="${escapeHtmlAttribute(String(context.id))}"${extra}>&times;</button>`
}
