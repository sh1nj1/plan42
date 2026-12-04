// Renders a workflow rule payload into the server-rendered panel controls.
import { ruleArray, HOOK_EVENTS } from './rule_draft'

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

function fillFields(root, rule) {
  const field = name => root.querySelector(`[data-field="${name}"]`)
  const when = isObject(rule.when) ? rule.when : {}
  const run = isObject(rule.run) ? rule.run : {}
  const handlerType = isObject(rule.handler) ? rule.handler.type : undefined
  field('handler.type').value = handlerType || 'agent'
  field('when.scope').value = when.scope || 'subtree'
  field('when.author_agent').value = authorValue(when.author_agent)
  field('when.body_contains').value = ruleArray(when.body_contains).join('\n')
  field('when.liquid').value = typeof when.liquid === 'string' ? when.liquid : ''
  field('when.body_pattern').value = typeof when.body_pattern === 'string' ? when.body_pattern : ''
  field('when.judge').value = isObject(when.judge) ? JSON.stringify(when.judge, null, 2) : ''
  field('handler.name').value = typeof rule.handler?.name === 'string' ? rule.handler.name : ''
  field('handler.arguments').value = isObject(rule.handler?.arguments) ? JSON.stringify(rule.handler.arguments, null, 2) : ''
  field('topic_name').value = typeof rule.topic_name === 'string' ? rule.topic_name : ''
  field('topic_seed').checked = rule.topic_seed === 'branch_main'
  field('run.until_done').checked = run.mode === 'until_done'
  field('run.max').value = Number.isInteger(run.max) ? run.max : ''
  field('run.cooldown').value = Number.isInteger(run.cooldown) ? run.cooldown : ''
  root.querySelector('[data-role="scope-row"]').hidden = rule.on !== 'child_added'
  root.querySelectorAll('[data-role="comment-condition"]').forEach(row => { row.hidden = rule.on === 'child_added' })
  root.querySelector('[data-role="who-row"]').hidden = (handlerType || 'agent') !== 'agent'
  const hook = HOOK_EVENTS.includes(rule.on)
  const toggle = (role, hidden) => root.querySelectorAll(`[data-role="${role}"]`).forEach(row => { row.hidden = hidden })
  toggle('tool-row', handlerType !== 'tool')
  toggle('hook-only', !hook)
  toggle('routing-option', hook)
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
}

export function showMessages(element, messages) {
  element.replaceChildren(...messages.map(message => {
    const paragraph = document.createElement('p')
    paragraph.textContent = message
    return paragraph
  }))
}
