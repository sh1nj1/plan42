import { contextBadge, contextChip, contextRemoval, hasRules, removeLabel, CONTEXT_LINK_ICON, RULE_CONTEXT_ICON } from '../context_chip'

describe('contextChip', () => {
    test('a context holds rules only with a positive rule_count', () => {
        expect(hasRules({ rule_count: 2 })).toBe(true)
        expect(hasRules({ rule_count: 0 })).toBe(false)
        expect(hasRules({})).toBe(false)
    })

    test('a rule context gets ⚡ and the rule note before the inherited note', () => {
        const labels = { ruleContextLabel: 'Rules', inheritedLabel: 'Inherited' }
        expect(contextChip({ rule_count: 1, inherited: true, disabled: true }, labels)).toEqual({
            icon: RULE_CONTEXT_ICON, title: 'Rules · Inherited', classes: 'context-disabled context-inherited', badge: ''
        })
        expect(RULE_CONTEXT_ICON).toContain('⚡')
    })

    test('a plain context keeps the link icon and falls back to default labels', () => {
        expect(contextChip({})).toEqual({ icon: CONTEXT_LINK_ICON, title: '', classes: '', badge: '' })
        expect(contextChip({ inherited: true, rule_count: 1 }).title)
            .toBe('Automation rules apply from this context · Inherited from parent')
    })

    test('a system context carries the System badge, which wins over the inherited note', () => {
        expect(contextChip({ system: true, inherited: true }, { systemContextLabel: '시스템' })).toEqual({
            icon: CONTEXT_LINK_ICON, title: '시스템', classes: 'context-inherited context-system',
            badge: '<span class="context-system-badge">시스템</span>'
        })
        expect(contextChip({ system: true }, { systemContextLabel: '<b>' }).badge).toContain('&lt;b&gt;')
    })

    test('contextBadge names system and inherited contexts only', () => {
        expect(contextBadge({ system: true })).toBe('System')
        expect(contextBadge({ inherited: true }, { inheritedLabel: 'Inherited' })).toBe('Inherited')
        expect(contextBadge({})).toBeNull()
    })

    test('removal kind: own when movable, system when the server allows it, otherwise none', () => {
        expect(contextRemoval({ system: true, removable: true }, true)).toBe('own')
        expect(contextRemoval({ system: true, removable: true }, false)).toBe('system')
        expect(contextRemoval({ system: true, removable: false }, false)).toBeNull()
        expect(contextRemoval({ removable: true }, false)).toBeNull()
    })

    test('remove label follows the removal kind and falls back to a default', () => {
        const labels = { removeContextLabel: 'Remove', removeSystemContextLabel: 'Remove system' }
        expect(removeLabel('own', labels)).toBe('Remove')
        expect(removeLabel('system', labels)).toBe('Remove system')
        expect(removeLabel(null, labels)).toBeNull()
        expect(removeLabel('own')).toBe('Remove context')
        expect(removeLabel('system')).toBe('Remove context')
    })
})
