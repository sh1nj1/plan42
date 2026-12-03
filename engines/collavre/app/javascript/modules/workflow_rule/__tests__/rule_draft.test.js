import {
  copyRule, ruleArray, templateRule, setPath, toggleAgent, setHandlerType, setEvent, applyField, setSources
} from '../rule_draft'

test('copyRule deep-copies objects and treats anything else as empty', () => {
  const rule = { handler: { agent_ids: [1] } }
  const copy = copyRule(rule)
  copy.handler.agent_ids.push(2)
  expect(rule.handler.agent_ids).toEqual([1])
  expect(copyRule(null)).toEqual({})
  expect(copyRule([1])).toEqual({})
  expect(ruleArray('x')).toEqual([])
  expect(ruleArray([1])).toEqual([1])
})

test('templates prefill child added, comment and blank rules with Auto responders', () => {
  expect(templateRule('child_added', { template_topic_name: 'Automation' })).toEqual({
    on: 'child_added', handler: { type: 'agent', agent_ids: [] }, when: { scope: 'direct' },
    topic_name: 'Automation', topic_seed: 'branch_main', run: { mode: 'until_done', max: 10, cooldown: 30 }
  })
  expect(templateRule('child_added').topic_name).toBeUndefined()
  expect(templateRule('comment')).toEqual({
    on: 'comment_created', handler: { type: 'agent', agent_ids: [] }, when: { body_contains: ['/pull/'] }
  })
  expect(templateRule('blank')).toEqual({ on: 'comment_created', handler: { type: 'agent', agent_ids: [] } })
})

test('setPath sets and deletes top-level and grouped keys, dropping empty groups', () => {
  const rule = {}
  setPath(rule, 'topic_name', 'QA')
  setPath(rule, 'when.scope', 'direct')
  expect(rule).toEqual({ topic_name: 'QA', when: { scope: 'direct' } })
  setPath(rule, 'topic_name', undefined)
  setPath(rule, 'when.scope', undefined)
  expect(rule).toEqual({})
  rule.when = 'broken'
  setPath(rule, 'when.liquid', 'x')
  expect(rule.when).toEqual({ liquid: 'x' })
})

test('Auto and specific agents exclude each other', () => {
  const rule = { handler: { type: 'agent', agent_ids: [] } }
  toggleAgent(rule, 3, true)
  toggleAgent(rule, 4, true)
  toggleAgent(rule, 4, true)
  expect(rule.handler).toEqual({ type: 'agent', agent_ids: [3, 4] })
  toggleAgent(rule, 3, false)
  expect(rule.handler.agent_ids).toEqual([4])
  toggleAgent(rule, null, true)
  expect(rule.handler.agent_ids).toEqual([])
  const fresh = {}
  toggleAgent(fresh, 5, true)
  expect(fresh.handler).toEqual({ type: 'agent', agent_ids: [5] })
})

test('handler types keep agent ids only for agent handlers', () => {
  const rule = { handler: { type: 'agent', agent_ids: [1] } }
  setHandlerType(rule, 'human')
  expect(rule.handler).toEqual({ type: 'human' })
  setHandlerType(rule, 'agent')
  expect(rule.handler).toEqual({ type: 'agent', agent_ids: [] })
  const bare = {}
  setHandlerType(bare, 'none')
  expect(bare.handler).toEqual({ type: 'none' })
})

test('changing away from child_added drops the scope condition', () => {
  const rule = { on: 'child_added', when: { scope: 'direct', liquid: 'x' } }
  setEvent(rule, 'child_added')
  expect(rule.when.scope).toBe('direct')
  setEvent(rule, 'comment_created')
  expect(rule).toEqual({ on: 'comment_created', when: { liquid: 'x' } })
})

test('changing to child_added drops the comment conditions it can never match', () => {
  const rule = templateRule('comment')
  rule.when.author_agent = true
  rule.when.liquid = 'x'
  setEvent(rule, 'child_added')
  expect(rule.when).toEqual({ liquid: 'x' })
  setEvent(rule, 'workflow_step_completed')
  setEvent(rule, 'child_added')
  expect(rule).toEqual({ on: 'child_added', handler: { type: 'agent', agent_ids: [] }, when: { liquid: 'x' } })
})

test('applyField reads each control into the payload', () => {
  const rule = {}
  expect(applyField(rule, 'on', 'child_added')).toBe(true)
  applyField(rule, 'handler.type', 'agent')
  applyField(rule, 'when.scope', 'subtree')
  applyField(rule, 'when.author_agent', 'yes')
  applyField(rule, 'when.body_contains', ' a \n\nb\na ')
  applyField(rule, 'when.liquid', 'comment.content')
  applyField(rule, 'topic_name', '  QA  ')
  applyField(rule, 'topic_seed', true)
  applyField(rule, 'run.until_done', true)
  applyField(rule, 'run.max', '5')
  applyField(rule, 'run.cooldown', '0')
  expect(rule).toEqual({
    on: 'child_added', handler: { type: 'agent', agent_ids: [] },
    when: { scope: 'subtree', author_agent: true, body_contains: ['a', 'b'], liquid: 'comment.content' },
    topic_name: 'QA', topic_seed: 'branch_main', run: { mode: 'until_done', max: 5, cooldown: 0 }
  })

  applyField(rule, 'when.author_agent', 'no')
  expect(rule.when.author_agent).toBe(false)
  ;['when.author_agent', 'when.body_contains', 'when.liquid', 'topic_name', 'run.max', 'run.cooldown']
    .forEach(field => applyField(rule, field, field === 'when.author_agent' ? 'any' : ' '))
  applyField(rule, 'topic_seed', false)
  applyField(rule, 'run.until_done', false)
  expect(rule).toEqual({ on: 'child_added', handler: { type: 'agent', agent_ids: [] }, when: { scope: 'subtree' } })
  expect(applyField(rule, 'unknown', 'x')).toBe(false)
  expect(applyField(rule, undefined, 'x')).toBe(false)
})

test('setSources stores checked sources and removes an empty list', () => {
  const rule = {}
  setSources(rule, ['cron'])
  expect(rule.when).toEqual({ source: ['cron'] })
  setSources(rule, [])
  expect(rule).toEqual({})
})
