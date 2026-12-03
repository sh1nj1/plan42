import { contextChip, hasRules, CONTEXT_LINK_ICON, RULE_CONTEXT_ICON } from '../context_chip'

describe('contextChip', () => {
    test('a context holds rules only with a positive rule_count', () => {
        expect(hasRules({ rule_count: 2 })).toBe(true)
        expect(hasRules({ rule_count: 0 })).toBe(false)
        expect(hasRules({})).toBe(false)
    })

    test('a rule context gets ⚡ and the rule note before the inherited note', () => {
        const labels = { ruleContextLabel: 'Rules', inheritedLabel: 'Inherited' }
        expect(contextChip({ rule_count: 1, inherited: true, disabled: true }, labels)).toEqual({
            icon: RULE_CONTEXT_ICON, title: 'Rules · Inherited', classes: 'context-disabled context-inherited'
        })
        expect(RULE_CONTEXT_ICON).toContain('⚡')
    })

    test('a plain context keeps the link icon and falls back to default labels', () => {
        expect(contextChip({})).toEqual({ icon: CONTEXT_LINK_ICON, title: '', classes: '' })
        expect(contextChip({ inherited: true, rule_count: 1 }).title)
            .toBe('Automation rules apply from this context · Inherited from parent')
    })
})
