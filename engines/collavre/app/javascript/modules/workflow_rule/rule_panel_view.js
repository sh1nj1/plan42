// Renders a workflow rule payload into the server-rendered panel controls.
import { ruleArray, HOOK_EVENTS, SCOPED_EVENTS, COMMENTLESS_EVENTS, DECISION_HANDLERS, handlerTypesFor } from './rule_draft'

const isObject = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const labelFor = (labels, key) => (typeof labels?.[key] === 'string' ? labels[key] : String(key))

function choice(text, attributes, checked) {
  const label = document.createElement('label')
  label.className = 'workflow-rule-choice'
  const input = document.createElement('input')
  input.type = 'checkbox'
  input.checked = checked
  Object.entries(attributes).forEach(([key, value]) => { input.dataset[key] = value })
  label.append(input, document.createTextNode(text))
  return label
}

const choiceKey = attributes => JSON.stringify(attributes)

// Keeps the existing checkboxes when the same choices are shown again, so a
// re-render triggered by another field's change (e.g. a text field's blur)
// does not remove the checkbox being clicked or drop its focus.
function renderChoices(container, items) {
  const current = [...container.children]
  const same = current.length === items.length &&
    current.every((label, index) => label.dataset.choiceKey === choiceKey(items[index].attributes))
  if (!same) {
    return container.replaceChildren(...items.map(({ text, attributes, checked }) => {
      const label = choice(text, attributes, checked)
      label.dataset.choiceKey = choiceKey(attributes)
      return label
    }))
  }
  current.forEach((label, index) => {
    label.querySelector('input').checked = items[index].checked
    label.lastChild.textContent = items[index].text
  })
}

export function renderEvents(select, events, selected, labels) {
  const names = events.map(event => event.name)
  if (typeof selected === 'string' && !names.includes(selected)) names.push(selected)
  select.replaceChildren(...names.map(name => {
    const option = document.createElement('option')
    option.value = name
    option.textContent = labelFor(labels.events, name)
    return option
  }))
  select.value = typeof selected === 'string' ? selected : ''
}

// "Auto" (empty agent_ids) comes first; unknown saved ids stay visible.
export function renderAgents(container, agents, ids, labels) {
  const names = new Map(agents.map(agent => [agent.id, agent.name]))
  ids.forEach(id => { if (!names.has(id)) names.set(id, `${labels.agent_unavailable} (${id})`) })
  const auto = { text: labels.auto, attributes: { agent: '' }, checked: ids.length === 0 }
  const options = [...names].map(([id, name]) => ({ text: name, attributes: { agent: String(id) }, checked: ids.includes(id) }))
  renderChoices(container, [auto, ...options])
}

export function renderSources(container, sources, selected, labels) {
  const all = [...new Set([...sources, ...selected])]
  renderChoices(container, all.map(source => ({
    text: labelFor(labels.source_labels, source), attributes: { source }, checked: selected.includes(source)
  })))
}

function authorValue(value) {
  if (value === true) return 'yes'
  return value === false ? 'no' : 'any'
}

const jsonText = value => (isObject(value) ? JSON.stringify(value, null, 2) : '')
const stringOr = (value, fallback = '') => (typeof value === 'string' ? value : fallback)

function fillHookFields(field, rule, when) {
  const handler = isObject(rule.handler) ? rule.handler : {}
  field('when.body_pattern').value = stringOr(when.body_pattern)
  field('when.judge').value = jsonText(when.judge)
  field('handler.name').value = stringOr(handler.name)
  field('handler.arguments').value = jsonText(handler.arguments)
  field('handler.action').value = DECISION_HANDLERS.includes(handler.type) ? handler.type : ''
  field('handler.reason').value = stringOr(handler.reason)
  field('handler.content').value = stringOr(handler.content)
}

// Offers only the handler types the event allows; a stored type outside them
// stays visible so the select still shows what the rule holds.
function limitHandlers(select, event, handlerType) {
  const allowed = handlerTypesFor(event)
  ;[...select.options].forEach(option => {
    const off = !allowed.includes(option.value) && option.value !== handlerType
    option.hidden = off
    option.disabled = off
  })
}

// Rows that only make sense for some events or handlers.
function toggleRows(root, rule, handlerType) {
  const toggle = (role, hidden) => root.querySelectorAll(`[data-role="${role}"]`).forEach(row => { row.hidden = hidden })
  const hook = HOOK_EVENTS.includes(rule.on)
  toggle('scope-row', !SCOPED_EVENTS.includes(rule.on))
  toggle('comment-condition', COMMENTLESS_EVENTS.includes(rule.on))
  toggle('who-row', handlerType !== 'agent')
  toggle('tool-row', handlerType !== 'tool')
  toggle('hook-only', !hook)
  toggle('routing-option', hook)
  toggle('handler-row', hook)
  toggle('pre-dispatch-row', rule.on !== 'pre_dispatch')
  toggle('reason-row', !['block', 'ask'].includes(handlerType))
  toggle('content-row', handlerType !== 'context')
}

function fillFields(root, rule) {
  const field = name => root.querySelector(`[data-field="${name}"]`)
  const when = isObject(rule.when) ? rule.when : {}
  const run = isObject(rule.run) ? rule.run : {}
  const handlerType = stringOr(isObject(rule.handler) ? rule.handler.type : undefined, 'agent')
  limitHandlers(field('handler.type'), rule.on, handlerType)
  field('handler.type').value = handlerType
  field('when.scope').value = when.scope || 'subtree'
  field('when.author_agent').value = authorValue(when.author_agent)
  field('when.body_contains').value = ruleArray(when.body_contains).join('\n')
  field('when.liquid').value = stringOr(when.liquid)
  field('topic_name').value = stringOr(rule.topic_name)
  field('topic_seed').checked = rule.topic_seed === 'branch_main'
  field('run.until_done').checked = run.mode === 'until_done'
  field('run.max').value = Number.isInteger(run.max) ? run.max : ''
  field('run.cooldown').value = Number.isInteger(run.cooldown) ? run.cooldown : ''
  fillHookFields(field, rule, when)
  toggleRows(root, rule, handlerType)
}

// "direct" means a different thing per event: under the linked item for
// child_added (the new child's parent), the linked item itself for
// pre_dispatch (the turn's creative) and creative_completed (the completed
// creative), so the option labels follow the event.
const SCOPE_LABEL_KEYS = { pre_dispatch: 'pre_dispatch_scopes', creative_completed: 'completed_scopes' }

export function labelScopes(select, event, labels) {
  const scopes = labels?.[SCOPE_LABEL_KEYS[event] || 'scopes']
  ;[...select.options].forEach(option => {
    if (typeof scopes?.[option.value] === 'string') option.textContent = scopes[option.value]
  })
}

export function renderRule(root, rule, record, labels) {
  const events = ruleArray(record.events)
  const handler = isObject(rule.handler) ? rule.handler : {}
  const when = isObject(rule.when) ? rule.when : {}
  const event = events.find(item => item.name === rule.on)
  renderEvents(root.querySelector('[data-field="on"]'), events, rule.on, labels)
  renderAgents(root.querySelector('[data-role="agents"]'), ruleArray(record.agents),
    ruleArray(handler.agent_ids).filter(Number.isInteger), labels)
  renderSources(root.querySelector('[data-role="sources"]'), ruleArray(event?.sources),
    ruleArray(when.source).filter(source => typeof source === 'string'), labels)
  fillFields(root, rule)
  labelScopes(root.querySelector('[data-field="when.scope"]'), rule.on, labels)
}

export function showMessages(element, messages) {
  element.replaceChildren(...messages.map(message => {
    const paragraph = document.createElement('p')
    paragraph.textContent = message
    return paragraph
  }))
}
