import {
  copyRule, ruleArray, templateRule, setPath, toggleAgent, setHandlerType, setEvent, applyField, setSources,
  HOOK_EVENTS, PR_URL_PATTERN, SECRET_PATTERN, handlerTypesFor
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

test('creative_completed keeps the scope and drops the comment conditions', () => {
  const rule = { on: 'comment_created', when: { scope: 'direct', body_contains: ['x'], liquid: 'y' } }
  setEvent(rule, 'creative_completed')
  expect(rule).toEqual({ on: 'creative_completed', when: { scope: 'direct', liquid: 'y' } })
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

test('the PR monitor template is a post_response tool hook on GitHub PR links', () => {
  expect(templateRule('pr_monitor')).toEqual({
    on: 'post_response',
    handler: { type: 'tool', name: 'pr_monitor', arguments: { topic_id: '{{ topic.id }}', pr_url: '{{ match }}' } },
    when: { body_pattern: PR_URL_PATTERN }
  })
  const pattern = new RegExp(PR_URL_PATTERN)
  expect(pattern.test('see https://github.com/acme/app.v2/pull/12')).toBe(true)
  expect(pattern.test('https://github.com/acme/app/issues/12')).toBe(false)
})

test('a tool handler keeps its name and arguments and defaults malformed ones', () => {
  const rule = { handler: { type: 'agent', agent_ids: [1], name: 'pr_monitor', arguments: { a: 1 } } }
  expect(setHandlerType(rule, 'tool').handler).toEqual({ type: 'tool', name: 'pr_monitor', arguments: { a: 1 } })
  expect(setHandlerType({ handler: { name: 3, arguments: [] } }, 'tool').handler).toEqual({ type: 'tool', name: '', arguments: {} })
  expect(setHandlerType({}, 'tool').handler).toEqual({ type: 'tool', name: '', arguments: {} })
})

test('moving to a hook event drops routing options and switches to a tool; leaving restores Auto', () => {
  const rule = {
    on: 'comment_created', handler: { type: 'agent', agent_ids: [1] }, when: { scope: 'direct', body_contains: ['x'] },
    emits: 'comment_created', topic_name: 'QA', topic_seed: 'branch_main', run: { mode: 'once' }
  }
  setEvent(rule, 'post_response')
  expect(rule).toEqual({
    on: 'post_response', handler: { type: 'tool', name: '', arguments: {} }, when: { body_contains: ['x'] }
  })
  expect(HOOK_EVENTS).toEqual(['post_response', 'pre_dispatch'])

  rule.when.judge = { questions: {} }
  setEvent(rule, 'comment_created')
  expect(rule).toEqual({ on: 'comment_created', handler: { type: 'agent', agent_ids: [] }, when: { body_contains: ['x'] } })

  setEvent(rule, 'child_added')
  expect(rule.handler).toEqual({ type: 'agent', agent_ids: [] })
})

test('applyField reads hook fields and rejects JSON that is not an object', () => {
  const rule = { on: 'post_response', handler: { type: 'tool', name: '', arguments: {} } }
  applyField(rule, 'handler.name', ' pr_monitor ')
  applyField(rule, 'handler.arguments', '{"pr_url": "{{ match }}"}')
  applyField(rule, 'when.body_pattern', 'pull/\\d+')
  applyField(rule, 'when.judge', '{"questions": {}, "pass_if": {}}')
  expect(rule).toEqual({
    on: 'post_response',
    handler: { type: 'tool', name: 'pr_monitor', arguments: { pr_url: '{{ match }}' } },
    when: { body_pattern: 'pull/\\d+', judge: { questions: {}, pass_if: {} } }
  })

  applyField(rule, 'handler.arguments', ' ')
  applyField(rule, 'when.body_pattern', '')
  applyField(rule, 'when.judge', '')
  expect(rule).toEqual({ on: 'post_response', handler: { type: 'tool', name: 'pr_monitor', arguments: {} } })
  expect(() => applyField(rule, 'handler.arguments', '{bad')).toThrow(SyntaxError)
  expect(() => applyField(rule, 'when.judge', '[1]')).toThrow(SyntaxError)
})

test('each event offers only the handler types it allows', () => {
  expect(handlerTypesFor('post_response')).toEqual(['tool'])
  expect(handlerTypesFor('pre_dispatch')).toEqual(['context', 'ask', 'block'])
  expect(handlerTypesFor('comment_created')).toEqual(['agent', 'human', 'none'])
  expect(handlerTypesFor(undefined)).toEqual(['agent', 'human', 'none'])
})

test('pre_dispatch templates block secrets and add context', () => {
  const labels = { template_block_reason: 'No secrets', template_context_content: 'Rules:' }
  expect(templateRule('secret_guard', labels)).toEqual({
    on: 'pre_dispatch', handler: { type: 'block', reason: 'No secrets' }, when: { body_pattern: SECRET_PATTERN }
  })
  expect(templateRule('secret_guard').handler).toEqual({ type: 'block' })
  expect(templateRule('turn_context', labels)).toEqual({ on: 'pre_dispatch', handler: { type: 'context', content: 'Rules:' } })
  expect(templateRule('turn_context').handler).toEqual({ type: 'context', content: '' })

  const pattern = new RegExp(SECRET_PATTERN)
  ;['sk-ant-api03-abcdefghijklmnopqrstuvwxyz', `ghp_${'a'.repeat(36)}`, 'AKIAABCDEFGHIJKLMNOP', '-----BEGIN RSA PRIVATE KEY-----']
    .forEach(secret => expect(pattern.test(`token ${secret} here`)).toBe(true))
  expect(pattern.test('ask a short sk-question about AKIA')).toBe(false)
})

test('decision handlers keep a reason for block and ask and require content for context', () => {
  const rule = { handler: { type: 'block', reason: 'No' } }
  expect(setHandlerType(rule, 'ask').handler).toEqual({ type: 'ask', reason: 'No' })
  expect(setHandlerType(rule, 'context').handler).toEqual({ type: 'context', content: '' })
  rule.handler.content = 'Rules'
  expect(setHandlerType(rule, 'context').handler).toEqual({ type: 'context', content: 'Rules' })
  expect(setHandlerType(rule, 'block').handler).toEqual({ type: 'block' })
  expect(setHandlerType({}, 'ask').handler).toEqual({ type: 'ask' })
  expect(setHandlerType({ handler: { content: 3 } }, 'context').handler).toEqual({ type: 'context', content: '' })
})

test('moving to pre_dispatch starts as context, keeps scope and comment conditions and drops routing', () => {
  const rule = {
    on: 'child_added', handler: { type: 'agent', agent_ids: [1] }, when: { scope: 'direct' },
    topic_name: 'QA', topic_seed: 'branch_main', run: { mode: 'until_done' }, emits: 'comment_created'
  }
  setEvent(rule, 'pre_dispatch')
  expect(rule).toEqual({ on: 'pre_dispatch', handler: { type: 'context', content: '' }, when: { scope: 'direct' } })

  rule.handler = { type: 'block', reason: 'R' }
  rule.when.body_pattern = 'x'
  setEvent(rule, 'pre_dispatch')
  expect(rule.handler).toEqual({ type: 'block', reason: 'R' })

  rule.when.judge = { questions: {} }
  setEvent(rule, 'post_response')
  expect(rule).toEqual({
    on: 'post_response', handler: { type: 'tool', name: '', arguments: {} }, when: { body_pattern: 'x', judge: { questions: {} } }
  })
  setEvent(rule, 'pre_dispatch')
  expect(rule.handler).toEqual({ type: 'context', content: '' })
  setEvent(rule, 'comment_created')
  expect(rule).toEqual({ on: 'comment_created', handler: { type: 'agent', agent_ids: [] }, when: { body_pattern: 'x' } })

  const bare = { on: 'comment_created', handler: 'x' }
  setEvent(bare, 'pre_dispatch')
  expect(bare.handler).toEqual({ type: 'context', content: '' })
})

test('applyField reads the pre_dispatch action, reason and content', () => {
  const rule = { on: 'pre_dispatch', handler: { type: 'context', content: '' } }
  applyField(rule, 'handler.content', 'Rules for {{ topic.name }}\n')
  expect(rule.handler).toEqual({ type: 'context', content: 'Rules for {{ topic.name }}\n' })
  applyField(rule, 'handler.content', '')
  expect(rule.handler).toEqual({ type: 'context', content: '' })

  expect(applyField(rule, 'handler.action', 'block')).toBe(true)
  applyField(rule, 'handler.reason', 'Secrets are not allowed')
  expect(rule.handler).toEqual({ type: 'block', reason: 'Secrets are not allowed' })
  applyField(rule, 'handler.action', 'ask')
  expect(rule.handler).toEqual({ type: 'ask', reason: 'Secrets are not allowed' })
  applyField(rule, 'handler.reason', '  ')
  expect(rule.handler).toEqual({ type: 'ask' })
})
