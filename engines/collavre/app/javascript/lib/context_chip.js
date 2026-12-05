// Parts of a linked-context chip in the chat context bar. A context that holds
// workflow rules (the server's `rule_count`) shows ⚡ in place of the link icon.
export const CONTEXT_LINK_ICON = '<svg xmlns="http://www.w3.org/2000/svg" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M10 13a5 5 0 0 0 7.54.54l3-3a5 5 0 0 0-7.07-7.07l-1.72 1.71"/><path d="M14 11a5 5 0 0 0-7.54-.54l-3 3a5 5 0 0 0 7.07 7.07l1.71-1.71"/></svg>'
export const RULE_CONTEXT_ICON = '<span class="context-rule-icon" aria-hidden="true">⚡</span>'
export const DEFAULT_INHERITED_LABEL = 'Inherited from parent'
const DEFAULT_RULE_LABEL = 'Automation rules apply from this context'

export function hasRules(context) {
    return context.rule_count > 0
}

// +labels+ is the list's dataset (`ruleContextLabel`, `inheritedLabel`).
// The title is plain text; the caller escapes it.
export function contextChip(context, labels = {}) {
    const rules = hasRules(context)
    const title = [
        rules && (labels.ruleContextLabel || DEFAULT_RULE_LABEL),
        context.inherited && (labels.inheritedLabel || DEFAULT_INHERITED_LABEL)
    ].filter(Boolean).join(' · ')
    const classes = [context.disabled && 'context-disabled', context.inherited && 'context-inherited'].filter(Boolean).join(' ')
    return { icon: rules ? RULE_CONTEXT_ICON : CONTEXT_LINK_ICON, title, classes }
}
