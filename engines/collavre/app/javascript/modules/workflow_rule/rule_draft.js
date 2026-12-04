// Pure edits on a workflow rule payload (`data.workflow_rule`). The panel reads
// form controls into these helpers so the payload logic stays testable.

const isObject = value => value !== null && typeof value === 'object' && !Array.isArray(value)

export const copyRule = rule => (isObject(rule) ? JSON.parse(JSON.stringify(rule)) : {})
export const ruleArray = value => (Array.isArray(value) ? value : [])

const autoAgent = () => ({ type: 'agent', agent_ids: [] })
const toolHandler = handler => ({
  type: 'tool',
  name: typeof handler.name === 'string' ? handler.name : '',
  arguments: isObject(handler.arguments) ? handler.arguments : {}
})

// pre_dispatch directives: stop the turn, ask before it, or add context.
export const DIRECTIVE_TYPES = ['block', 'ask', 'context']
const directiveHandler = (handler, type) => {
  const directive = { type }
  if (typeof handler.reason === 'string') directive.reason = handler.reason
  if (type === 'context') directive.content = typeof handler.content === 'string' ? handler.content : ''
  return directive
}

// Hook events run every matching rule instead of routing to a responder;
// each starts with its own default handler.
const HOOK_DEFAULT_HANDLERS = { post_response: 'tool', pre_dispatch: 'block' }
export const HOOK_EVENTS = Object.keys(HOOK_DEFAULT_HANDLERS)
export const PR_URL_PATTERN = 'https://github\\.com/[\\w.-]+/[\\w.-]+/pull/\\d+'
// Options that only shape a routed execution; hook rules drop them.
const ROUTING_OPTIONS = ['emits', 'topic_name', 'topic_seed', 'run']

// Starting points offered when a creative becomes a rule.
export function templateRule(key, labels = {}) {
  if (key === 'child_added') {
    return {
      on: 'child_added', handler: autoAgent(), when: { scope: 'direct' },
      topic_name: labels.template_topic_name, topic_seed: 'branch_main',
      run: { mode: 'until_done', max: 10, cooldown: 30 }
    }
  }
  if (key === 'pr_monitor') {
    return {
      on: 'post_response',
      handler: toolHandler({ name: 'pr_monitor', arguments: { topic_id: '{{ topic.id }}', pr_url: '{{ match }}' } }),
      when: { body_pattern: PR_URL_PATTERN }
    }
  }
  if (key === 'comment') return { on: 'comment_created', handler: autoAgent(), when: { body_contains: ['/pull/'] } }
  return { on: 'comment_created', handler: autoAgent() }
}

// Sets `key` or `group.key`; undefined deletes, and an emptied group is dropped.
export function setPath(rule, path, value) {
  const [key, child] = path.split('.')
  if (!child) {
    if (value === undefined) delete rule[key]
    else rule[key] = value
    return rule
  }
  const group = isObject(rule[key]) ? rule[key] : {}
  if (value === undefined) delete group[child]
  else group[child] = value
  if (Object.keys(group).length) rule[key] = group
  else delete rule[key]
  return rule
}

// Auto (empty agent_ids) and specific agents exclude each other.
export function toggleAgent(rule, id, checked) {
  const handler = isObject(rule.handler) ? rule.handler : {}
  const current = ruleArray(handler.agent_ids)
  let ids = []
  if (id !== null) ids = checked ? [...new Set([...current, id])] : current.filter(value => value !== id)
  rule.handler = { ...handler, type: 'agent', agent_ids: ids }
  return rule
}

export function setHandlerType(rule, type) {
  const handler = isObject(rule.handler) ? rule.handler : {}
  if (type === 'agent') rule.handler = { ...handler, type, agent_ids: ruleArray(handler.agent_ids) }
  else if (type === 'tool') rule.handler = toolHandler(handler)
  else if (DIRECTIVE_TYPES.includes(type)) rule.handler = directiveHandler(handler, type)
  else rule.handler = { type }
  return rule
}

// child_added carries no comment, so conditions on the comment never match it.
export const COMMENT_CONDITIONS = ['when.author_agent', 'when.body_contains', 'when.body_pattern']

// Scope only applies to child_added; other events drop it, and child_added
// drops the comment conditions.
// Moving to a hook event switches to its default handler and drops routing
// options; leaving it switches back to auto and drops judge.
export function setEvent(rule, event) {
  const wasHook = HOOK_EVENTS.includes(rule.on)
  rule.on = event
  const dropped = event === 'child_added' ? COMMENT_CONDITIONS : ['when.scope']
  dropped.forEach(path => setPath(rule, path, undefined))
  if (HOOK_EVENTS.includes(event)) {
    ROUTING_OPTIONS.forEach(key => setPath(rule, key, undefined))
    setHandlerType(rule, HOOK_DEFAULT_HANDLERS[event])
  } else if (wasHook) {
    setPath(rule, 'when.judge', undefined)
    rule.handler = autoAgent()
  }
  return rule
}

const blankToUndefined = value => (value.trim() === '' ? undefined : value)
const integerOrUndefined = value => (value.trim() === '' ? undefined : Number(value))
// Throws SyntaxError on invalid JSON or a non-object; the panel reports it.
const jsonObject = value => {
  if (value.trim() === '') return undefined
  const parsed = JSON.parse(value)
  if (!isObject(parsed)) throw new SyntaxError('Expected a JSON object')
  return parsed
}
const lines = value => {
  const phrases = value.split('\n').map(line => line.trim()).filter(Boolean)
  return phrases.length ? [...new Set(phrases)] : undefined
}

const VALUE_READERS = {
  'when.scope': value => value,
  'when.author_agent': value => ({ yes: true, no: false })[value],
  'when.body_contains': lines,
  'when.liquid': blankToUndefined,
  'when.body_pattern': blankToUndefined,
  'when.judge': jsonObject,
  'handler.name': value => value.trim(),
  'handler.arguments': value => jsonObject(value) || {},
  'handler.reason': blankToUndefined,
  'handler.content': value => value,
  topic_name: value => blankToUndefined(value) && value.trim(),
  'run.max': integerOrUndefined,
  'run.cooldown': integerOrUndefined
}

const SETTERS = {
  on: setEvent,
  'handler.type': setHandlerType,
  topic_seed: (rule, checked) => setPath(rule, 'topic_seed', checked ? 'branch_main' : undefined),
  'run.until_done': (rule, checked) => setPath(rule, 'run.mode', checked ? 'until_done' : undefined)
}

// Applies one control's value; returns false for fields it does not own.
export function applyField(rule, field, value) {
  const setter = SETTERS[field]
  const reader = VALUE_READERS[field]
  if (setter) setter(rule, value)
  else if (reader) setPath(rule, field, reader(value))
  return Boolean(setter || reader)
}

export function setSources(rule, sources) {
  return setPath(rule, 'when.source', sources.length ? sources : undefined)
}
