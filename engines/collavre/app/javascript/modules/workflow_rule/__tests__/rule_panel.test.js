/** @jest-environment jsdom */
import { jest } from '@jest/globals'

const csrfFetch = jest.fn()
jest.unstable_mockModule('../../../lib/api/csrf_fetch', () => ({ default: csrfFetch }))
const { WorkflowRulePanel } = await import('../rule_panel')
const { renderEvents, renderSources, labelScopes } = await import('../rule_panel_view')

const LABELS = {
  auto: 'Auto', agent_unavailable: 'Unavailable agent', loading: 'Loading', load_failed: 'Load failed',
  saving: 'Saving', saved: 'Saved', save_failed: 'Save failed', read_only: 'Read only',
  template_topic_name: 'Automation', invalid_json: 'Invalid JSON',
  events: {
    comment_created: 'Comment created', child_added: 'Child item added', post_response: 'After an agent replies',
    pre_dispatch: 'Before an agent receives a message'
  },
  source_labels: { cron: 'Schedule' },
  scopes: { direct: 'Only directly under the linked item', subtree: 'Anywhere in the linked subtree' },
  pre_dispatch_scopes: { direct: 'Only turns on the linked item itself', subtree: 'Anywhere in the linked subtree' },
  completed_scopes: { direct: 'Only the linked item itself', subtree: 'The linked item or anything in its subtree' }
}

function panelHtml(labels = LABELS) {
  return `<section data-workflow-rule-panel hidden data-url-template="/creatives/RULE_ID/workflow_rule"
      data-labels='${JSON.stringify(labels)}'>
    <div data-role="templates" hidden>
      <button type="button" data-template="child_added"><strong>Child</strong></button>
      <button type="button" data-template="blank">Blank</button>
    </div>
    <fieldset data-role="controls">
      <select data-field="on"></select>
      <div data-role="who-row"><div data-role="agents"></div></div>
      <p data-role="pre-dispatch-row"></p>
      <label data-role="pre-dispatch-row"><select data-field="handler.action"><option value="block"></option><option value="ask"></option><option value="context"></option></select></label>
      <label data-role="reason-row"><input type="text" data-field="handler.reason"></label>
      <label data-role="content-row"><textarea data-field="handler.content"></textarea></label>
      <label data-role="tool-row"><input type="text" data-field="handler.name"></label>
      <label data-role="tool-row"><textarea data-field="handler.arguments"></textarea></label>
      <label data-role="handler-row"><select data-field="handler.type"><option value="agent"></option><option value="human"></option><option value="none"></option><option value="tool"></option><option value="block"></option><option value="ask"></option><option value="context"></option></select></label>
      <label data-role="scope-row"><select data-field="when.scope"><option value="direct"></option><option value="subtree"></option></select></label>
      <div data-role="sources"></div>
      <label data-role="comment-condition"><select data-field="when.author_agent"><option value="any"></option><option value="yes"></option><option value="no"></option></select></label>
      <label data-role="comment-condition"><textarea data-field="when.body_contains"></textarea></label>
      <label data-role="comment-condition"><input type="text" data-field="when.body_pattern"></label>
      <textarea data-field="when.liquid"></textarea>
      <label data-role="hook-only"><textarea data-field="when.judge"></textarea></label>
      <label data-role="routing-option"><input type="text" data-field="topic_name"></label>
      <input type="checkbox" data-field="topic_seed">
      <input type="checkbox" data-field="run.until_done">
      <input type="number" data-field="run.max">
      <input type="number" data-field="run.cooldown">
      <input type="text" data-unknown>
    </fieldset>
    <div data-role="errors"></div><div data-role="warnings"></div><span data-role="status"></span>
  </section>`
}

const EVENTS = [
  { name: 'comment_created', sources: ['comment_callback', 'cron'] },
  { name: 'child_added', sources: ['child_added'] },
  { name: 'post_response', sources: ['agent_reply'], hook: true },
  { name: 'pre_dispatch', sources: ['comment_callback'], hook: true }
]
const AGENTS = [{ id: 1, name: 'Claude' }, { id: 2, name: 'Codex' }]

function record(overrides = {}) {
  return {
    id: 9, rule: { on: 'comment_created', handler: { type: 'agent', agent_ids: [] } },
    errors: [], warnings: [], valid: true, can_manage: true, events: EVENTS, agents: AGENTS, ...overrides
  }
}

function respond(body, { ok = true, status = 200 } = {}) {
  return { ok, status, json: () => Promise.resolve(body) }
}

const flush = () => new Promise(resolve => setTimeout(resolve, 0))
const $ = selector => document.querySelector(selector)
const field = name => $(`[data-field="${name}"]`)
const text = role => $(`[data-role="${role}"]`).textContent

function change(input, value) {
  if (input.type === 'checkbox') input.checked = value
  else input.value = value
  input.dispatchEvent(new Event('change', { bubbles: true }))
}

function lastBody() {
  return JSON.parse(csrfFetch.mock.calls.at(-1)[1].body).workflow_rule
}

let form, panel
beforeEach(() => {
  csrfFetch.mockReset()
  document.body.innerHTML = `<form>${panelHtml()}</form>`
  form = $('form')
  panel = new WorkflowRulePanel(form)
})

async function openRule(data = record()) {
  csrfFetch.mockResolvedValueOnce(respond(data))
  panel.sync(9, 'workflow_rule')
  await flush()
}

test('does nothing without a panel in the form', () => {
  const empty = new WorkflowRulePanel(document.createElement('form'))
  expect(() => { empty.sync(1, 'workflow_rule'); empty.hide(); empty.dispose() }).not.toThrow()
  expect(() => new WorkflowRulePanel(undefined).sync(1, 'workflow_rule')).not.toThrow()
})

test('shows only for saved rules and loads their settings once', async () => {
  panel.sync(9, 'project')
  panel.sync(undefined, 'workflow_rule')
  expect($('[data-workflow-rule-panel]').hidden).toBe(true)
  expect(csrfFetch).not.toHaveBeenCalled()

  await openRule(record({ rule: { on: 'child_added', handler: { type: 'agent', agent_ids: [2, 7] }, when: { scope: 'direct', source: ['child_added'] }, topic_name: 'QA', topic_seed: 'branch_main', run: { mode: 'until_done', max: 3, cooldown: 5 } } }))
  expect(csrfFetch).toHaveBeenCalledWith('/creatives/9/workflow_rule', expect.objectContaining({ headers: expect.any(Object) }))
  expect($('[data-workflow-rule-panel]').hidden).toBe(false)
  expect($('[data-role="templates"]').hidden).toBe(true)
  expect($('[data-role="controls"]').hidden).toBe(false)
  expect(field('on').value).toBe('child_added')
  expect([...field('on').options].map(option => option.textContent)).toEqual(['Comment created', 'Child item added', 'After an agent replies', 'Before an agent receives a message'])
  const agents = [...document.querySelectorAll('[data-agent]')]
  expect(agents.map(box => [box.parentElement.textContent, box.checked]))
    .toEqual([['Auto', false], ['Claude', false], ['Codex', true], ['Unavailable agent (7)', true]])
  expect(field('when.scope').value).toBe('direct')
  expect($('[data-role="scope-row"]').hidden).toBe(false)
  expect([...document.querySelectorAll('[data-role="comment-condition"]')].map(row => row.hidden)).toEqual([true, true, true])
  expect($('[data-source="child_added"]').checked).toBe(true)
  expect(field('topic_name').value).toBe('QA')
  expect(field('topic_seed').checked).toBe(true)
  expect(field('run.until_done').checked).toBe(true)
  expect(field('run.max').value).toBe('3')
  expect(field('run.cooldown').value).toBe('5')

  panel.sync(9, 'workflow_rule')
  expect(csrfFetch).toHaveBeenCalledTimes(1)
  panel.sync(9, '')
  expect($('[data-workflow-rule-panel]').hidden).toBe(true)
})

test('renders defaults for sparse or malformed rules and shows stored diagnostics', async () => {
  await openRule(record({ rule: { on: 'workflow_step_completed', handler: 'x', when: { author_agent: false, body_contains: ['a', 'b'], liquid: 'x' }, run: 'y' }, events: undefined, agents: undefined, valid: false, errors: ['Bad rule'], warnings: ['Careful'] }))
  expect(field('on').value).toBe('workflow_step_completed')
  expect(field('handler.type').value).toBe('agent')
  expect(field('when.scope').value).toBe('subtree')
  expect($('[data-role="scope-row"]').hidden).toBe(true)
  expect([...document.querySelectorAll('[data-role="comment-condition"]')].map(row => row.hidden)).toEqual([false, false, false])
  expect(field('when.author_agent').value).toBe('no')
  expect(field('when.body_contains').value).toBe('a\nb')
  expect(field('when.liquid').value).toBe('x')
  expect(field('run.max').value).toBe('')
  expect(text('errors')).toBe('Bad rule')
  expect(text('warnings')).toBe('Careful')

  panel.hide()
  await openRule(record({ rule: { on: 'comment_created', handler: { type: 'human' }, when: 'x', topic_name: 1, when_extra: true }, errors: ['Unknown condition'], warnings: undefined }))
  expect($('[data-role="who-row"]').hidden).toBe(true)
  expect(field('when.author_agent').value).toBe('any')
  expect(field('topic_name').value).toBe('')
  expect(text('errors')).toBe('')
  expect(text('warnings')).toBe('Unknown condition')

  panel.hide()
  await openRule(record({ rule: { on: 'comment_created', handler: { type: 'agent' } }, errors: undefined, warnings: ['W'] }))
  expect(text('warnings')).toBe('W')
  expect(field('when.author_agent').value).toBe('any')
})

test('a new rule offers templates that prefill and save the panel', async () => {
  await openRule(record({ rule: null, valid: false, errors: ['Invalid'] }))
  expect($('[data-role="templates"]').hidden).toBe(false)
  expect($('[data-role="controls"]').hidden).toBe(true)
  expect(text('errors')).toBe('')

  csrfFetch.mockResolvedValueOnce(respond(record({ rule: { on: 'child_added' }, errors: [], warnings: [] })))
  $('[data-template="child_added"] strong').click()
  expect($('[data-role="templates"]').hidden).toBe(true)
  expect($('[data-role="controls"]').hidden).toBe(false)
  expect(text('status')).toBe('Saving')
  await flush()
  expect(csrfFetch).toHaveBeenLastCalledWith('/creatives/9/workflow_rule', expect.objectContaining({ method: 'PATCH' }))
  expect(lastBody()).toEqual(expect.objectContaining({ on: 'child_added', topic_name: 'Automation', topic_seed: 'branch_main' }))
  expect(text('status')).toBe('Saved')
  $('[data-role="controls"]').click()
  expect(csrfFetch).toHaveBeenCalledTimes(2)
})

test('readers without admin see disabled settings and no templates', async () => {
  await openRule(record({ rule: null, can_manage: false }))
  expect($('[data-role="templates"]').hidden).toBe(true)
  expect($('[data-role="controls"]').disabled).toBe(true)
  expect(text('status')).toBe('Read only')
  $('[data-template="blank"]').click()
  change(field('topic_name'), 'QA')
  expect(csrfFetch).toHaveBeenCalledTimes(1)
})

test('control changes save the edited payload, including agents and sources', async () => {
  await openRule()
  csrfFetch.mockResolvedValue(respond(record({ errors: ['Unknown condition'], warnings: ['No feedback'] })))

  change($('[data-agent="2"]'), true)
  await flush()
  expect(lastBody().handler).toEqual({ type: 'agent', agent_ids: [2] })
  expect($('[data-agent=""]').checked).toBe(false)
  expect(text('warnings')).toBe('Unknown conditionNo feedback')

  change($('[data-agent=""]'), true)
  await flush()
  expect(lastBody().handler.agent_ids).toEqual([])

  change($('[data-source="cron"]'), true)
  await flush()
  expect(lastBody().when).toEqual({ source: ['cron'] })

  change(field('run.until_done'), true)
  await flush()
  expect(lastBody().run).toEqual({ mode: 'until_done' })

  const calls = csrfFetch.mock.calls.length
  change($('[data-unknown]'), 'x')
  await flush()
  expect(csrfFetch).toHaveBeenCalledTimes(calls)
})

test('changes made during a save are sent once it settles', async () => {
  await openRule()
  let resolveFirst
  csrfFetch.mockImplementationOnce(() => new Promise(resolve => { resolveFirst = resolve }))
  csrfFetch.mockResolvedValue(respond(record()))
  change(field('topic_name'), 'One')
  change(field('topic_name'), 'Two')
  change(field('topic_name'), 'Three')
  expect(csrfFetch).toHaveBeenCalledTimes(2)
  resolveFirst(respond(record()))
  await flush()
  await flush()
  expect(csrfFetch).toHaveBeenCalledTimes(3)
  expect(lastBody().topic_name).toBe('Three')
})

test('edits to a newly opened rule are saved after the previous rule\'s save settles', async () => {
  await openRule()
  let resolveFirst
  csrfFetch.mockImplementationOnce(() => new Promise(resolve => { resolveFirst = resolve }))
  change(field('topic_name'), 'Rule A')
  csrfFetch.mockResolvedValueOnce(respond(record({ id: 10 })))
  panel.sync(10, 'workflow_rule')
  await flush()
  csrfFetch.mockResolvedValue(respond(record({ id: 10 })))
  change(field('topic_name'), 'Rule B')
  expect(csrfFetch).toHaveBeenCalledTimes(3)
  resolveFirst(respond(record()))
  await flush()
  await flush()
  expect(csrfFetch).toHaveBeenCalledTimes(4)
  expect(csrfFetch.mock.calls.at(-1)[0]).toBe('/creatives/10/workflow_rule')
  expect(lastBody().topic_name).toBe('Rule B')
  expect(text('status')).toBe('Saved')
})

test('hiding the panel still saves changes queued behind an in-flight save', async () => {
  await openRule()
  let resolveFirst
  csrfFetch.mockImplementationOnce(() => new Promise(resolve => { resolveFirst = resolve }))
  change(field('topic_name'), 'One')
  change(field('topic_name'), 'Two')
  panel.hide()
  csrfFetch.mockResolvedValue(respond(record()))
  resolveFirst(respond(record()))
  await flush()
  await flush()
  expect(csrfFetch).toHaveBeenCalledTimes(3)
  expect(csrfFetch.mock.calls.at(-1)[0]).toBe('/creatives/9/workflow_rule')
  expect(lastBody().topic_name).toBe('Two')
})

test('switching rows keeps the outgoing rule\'s queued edits and saves both rules', async () => {
  await openRule()
  let resolveFirst
  csrfFetch.mockImplementationOnce(() => new Promise(resolve => { resolveFirst = resolve }))
  change(field('topic_name'), 'A1')
  change(field('topic_name'), 'A2')
  csrfFetch.mockResolvedValueOnce(respond(record({ id: 10 })))
  panel.sync(10, 'workflow_rule')
  await flush()
  csrfFetch.mockResolvedValue(respond(record({ id: 10 })))
  change(field('topic_name'), 'B1')
  resolveFirst(respond(record()))
  for (let i = 0; i < 4; i++) await flush()
  const saves = csrfFetch.mock.calls.filter(([, options]) => options?.method === 'PATCH')
    .map(([url, options]) => [url, JSON.parse(options.body).workflow_rule.topic_name])
  expect(saves).toEqual([
    ['/creatives/9/workflow_rule', 'A1'], ['/creatives/9/workflow_rule', 'A2'], ['/creatives/10/workflow_rule', 'B1']
  ])
  expect(text('status')).toBe('Saved')
})

test('reopening a rule while its save is in flight keeps the edited settings', async () => {
  await openRule()
  let resolveSave
  csrfFetch.mockImplementationOnce(() => new Promise(resolve => { resolveSave = resolve }))
  change(field('topic_name'), 'Edited')
  panel.hide()
  csrfFetch.mockResolvedValueOnce(respond(record()))
  panel.sync(9, 'workflow_rule')
  await flush()
  expect(field('topic_name').value).toBe('Edited')
  resolveSave(respond(record()))
  await flush()
  csrfFetch.mockResolvedValue(respond(record()))
  change(field('run.until_done'), true)
  await flush()
  expect(lastBody().topic_name).toBe('Edited')

  panel.hide()
  csrfFetch.mockResolvedValueOnce(respond(record({ rule: { on: 'child_added', handler: { type: 'human' } } })))
  panel.sync(9, 'workflow_rule')
  await flush()
  expect(field('topic_name').value).toBe('')
})

test('invalid saves show parser errors inline and keep the draft', async () => {
  await openRule()
  csrfFetch.mockResolvedValueOnce(respond({ errors: ['Liquid is invalid'] }, { ok: false, status: 422 }))
  change(field('when.liquid'), '{% if')
  await flush()
  expect(text('errors')).toBe('Liquid is invalid')
  expect(text('status')).toBe('')
  expect(field('when.liquid').value).toBe('{% if')

  csrfFetch.mockResolvedValueOnce(respond({ error: 'Forbidden' }, { ok: false, status: 403 }))
  change(field('topic_name'), 'QA')
  await flush()
  expect(text('errors')).toBe('Forbidden')

  csrfFetch.mockResolvedValueOnce({ ok: false, status: 500, json: () => Promise.reject(new Error('html')) })
  change(field('topic_name'), 'QB')
  await flush()
  expect(text('errors')).toBe('Save failed')

  csrfFetch.mockRejectedValueOnce(new Error('offline'))
  change(field('topic_name'), 'QC')
  await flush()
  expect(text('errors')).toBe('Save failed')
})

test('late responses for a rule that is no longer open are ignored', async () => {
  await openRule()
  let resolveSave
  csrfFetch.mockImplementationOnce(() => new Promise(resolve => { resolveSave = resolve }))
  change(field('topic_name'), 'QA')
  panel.hide()
  resolveSave(respond(record()))
  await flush()
  expect(text('status')).toBe('Saving')

  await openRule()
  csrfFetch.mockImplementationOnce(() => Promise.reject(new Error('offline')))
  let rejectLoad
  change(field('topic_name'), 'QB')
  panel.hide()
  await flush()
  expect(text('errors')).toBe('')

  csrfFetch.mockImplementationOnce(() => new Promise((_, reject) => { rejectLoad = reject }))
  panel.sync(9, 'workflow_rule')
  panel.hide()
  rejectLoad(new Error('offline'))
  await flush()
  expect(text('status')).toBe('Loading')

  let resolveLoad
  csrfFetch.mockImplementationOnce(() => new Promise(resolve => { resolveLoad = resolve }))
  panel.sync(9, 'workflow_rule')
  panel.dispose()
  resolveLoad(respond(record()))
  await flush()
  expect($('[data-role="controls"]').hidden).toBe(true)
})

test('load failures are reported, aborts are silent', async () => {
  csrfFetch.mockResolvedValueOnce(respond({}, { ok: false, status: 403 }))
  panel.sync(9, 'workflow_rule')
  await flush()
  expect(text('status')).toBe('Load failed')

  const abort = Object.assign(new Error('aborted'), { name: 'AbortError' })
  csrfFetch.mockRejectedValueOnce(abort)
  panel.sync(10, 'workflow_rule')
  await flush()
  expect(text('status')).toBe('Loading')
})

test('Enter in a text field does not submit the creative form', async () => {
  await openRule()
  const enter = target => {
    const event = new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true })
    target.dispatchEvent(event)
    return event.defaultPrevented
  }
  expect(enter(field('topic_name'))).toBe(true)
  expect(enter(field('when.liquid'))).toBe(false)
  const other = new KeyboardEvent('keydown', { key: 'a', bubbles: true, cancelable: true })
  field('topic_name').dispatchEvent(other)
  expect(other.defaultPrevented).toBe(false)
})

test('view helpers fall back to raw keys and keep unknown selections', () => {
  const select = document.createElement('select')
  renderEvents(select, [{ name: 'a' }], 'b', { events: {} })
  expect([...select.options].map(option => option.textContent)).toEqual(['a', 'b'])
  renderEvents(select, [{ name: 'a' }], undefined, {})
  expect(select.value).toBe('')
  const box = document.createElement('div')
  renderSources(box, ['cron'], ['custom'], LABELS)
  expect(box.textContent).toBe('Schedulecustom')
})

test('agent authors, unlabeled panels and bare save responses render safely', async () => {
  await openRule(record({ rule: { on: 'comment_created', handler: { type: 'agent', agent_ids: [] }, when: { author_agent: true } } }))
  expect(field('when.author_agent').value).toBe('yes')
  csrfFetch.mockResolvedValueOnce(respond({ can_manage: true }))
  change(field('topic_name'), 'QA')
  await flush()
  expect(text('warnings')).toBe('')
  expect(text('status')).toBe('Saved')

  document.body.innerHTML = `<form>${panelHtml()}</form>`
  delete document.querySelector('[data-workflow-rule-panel]').dataset.labels
  expect(new WorkflowRulePanel(document.querySelector('form')).labels).toEqual({})
})

test('a link row saves onto the rule it points to', async () => {
  await openRule(record({ id: 42 }))
  csrfFetch.mockResolvedValueOnce(respond(record({ id: 42 })))
  change(field('topic_name'), 'QA')
  await flush()
  expect(csrfFetch).toHaveBeenLastCalledWith('/creatives/42/workflow_rule', expect.objectContaining({ method: 'PATCH' }))

  panel.hide()
  await openRule(record({ id: undefined }))
  csrfFetch.mockResolvedValueOnce(respond(record()))
  change(field('topic_name'), 'QB')
  await flush()
  expect(csrfFetch).toHaveBeenLastCalledWith('/creatives/9/workflow_rule', expect.objectContaining({ method: 'PATCH' }))
})

test('committing a text field keeps the checkboxes so a pending click still lands', async () => {
  await openRule()
  csrfFetch.mockResolvedValue(respond({}))
  const codex = $('[data-agent="2"]')
  const cron = $('[data-source="cron"]')
  codex.focus()

  // The text field's blur fires `change` before the checkbox click completes.
  change(field('topic_name'), 'Ops')
  expect($('[data-agent="2"]')).toBe(codex)
  expect($('[data-source="cron"]')).toBe(cron)
  expect(document.activeElement).toBe(codex)

  codex.click()
  await flush()
  expect(codex.checked).toBe(true)
  expect($('[data-agent=""]').checked).toBe(false)
  expect(lastBody()).toMatchObject({ topic_name: 'Ops', handler: { agent_ids: [2] } })

  // A different event shows other sources, so that list is rebuilt.
  change(field('on'), 'child_added')
  expect($('[data-source="cron"]')).toBeNull()
  expect($('[data-source="child_added"]')).not.toBeNull()
  expect($('[data-agent="2"]')).toBe(codex)
})

test('a hook rule shows the tool fields, hides routing options and saves edited JSON', async () => {
  const judge = { questions: { q: { type: 'probability' } }, pass_if: { q: { gte: 0.5 } } }
  await openRule(record({
    rule: { on: 'post_response', handler: { type: 'tool', name: 'pr_monitor', arguments: { pr_url: '{{ match }}' } },
      when: { body_pattern: 'pull/\\d+', judge } }
  }))
  expect(field('handler.name').value).toBe('pr_monitor')
  expect(JSON.parse(field('handler.arguments').value)).toEqual({ pr_url: '{{ match }}' })
  expect(field('when.body_pattern').value).toBe('pull/\\d+')
  expect(JSON.parse(field('when.judge').value)).toEqual(judge)
  expect($('[data-role="tool-row"]').hidden).toBe(false)
  expect($('[data-role="who-row"]').hidden).toBe(true)
  expect($('[data-role="hook-only"]').hidden).toBe(false)
  expect($('[data-role="routing-option"]').hidden).toBe(true)

  csrfFetch.mockResolvedValue(respond(record()))
  change(field('handler.arguments'), '{"pr_url": "{{ match }}", "topic_id": "{{ topic.id }}"}')
  await flush()
  expect(lastBody().handler.arguments).toEqual({ pr_url: '{{ match }}', topic_id: '{{ topic.id }}' })

  const calls = csrfFetch.mock.calls.length
  change(field('when.judge'), '{not json')
  await flush()
  expect(csrfFetch).toHaveBeenCalledTimes(calls)
  expect(text('errors')).toBe('Invalid JSON')
})

test('a routed rule hides the hook-only fields and clears stale hook values', async () => {
  await openRule()
  expect($('[data-role="tool-row"]').hidden).toBe(true)
  expect($('[data-role="hook-only"]').hidden).toBe(true)
  expect($('[data-role="routing-option"]').hidden).toBe(false)
  expect(field('handler.name').value).toBe('')
  expect(field('handler.arguments').value).toBe('')
  expect(field('when.judge').value).toBe('')
})

test('non-syntax errors while applying a field are not swallowed', async () => {
  await openRule()
  const input = field('topic_name')
  Object.defineProperty(input, 'value', { get() { throw new TypeError('broken control') } })
  expect(() => panel.change(input)).toThrow(TypeError)
})

const offeredHandlers = () => [...field('handler.type').options].filter(option => !option.hidden).map(option => option.value)
const hidden = role => [...document.querySelectorAll(`[data-role="${role}"]`)].map(row => row.hidden)

test('a pre_dispatch rule offers block, ask and context with their fields and hides routing options', async () => {
  await openRule(record({
    rule: { on: 'pre_dispatch', handler: { type: 'block', reason: 'No secrets' }, when: { body_pattern: 'sk-\\w+', scope: 'direct' } }
  }))
  expect(field('on').value).toBe('pre_dispatch')
  expect(field('handler.action').value).toBe('block')
  expect(field('handler.reason').value).toBe('No secrets')
  expect(field('handler.content').value).toBe('')
  expect(field('when.body_pattern').value).toBe('sk-\\w+')
  expect(field('when.scope').value).toBe('direct')
  expect(hidden('pre-dispatch-row')).toEqual([false, false])
  expect(hidden('reason-row')).toEqual([false])
  expect(hidden('content-row')).toEqual([true])
  expect(hidden('scope-row')).toEqual([false])
  expect(hidden('comment-condition')).toEqual([false, false, false])
  expect(hidden('hook-only')).toEqual([false])
  expect(hidden('who-row')).toEqual([true])
  expect(hidden('tool-row')).toEqual([true, true])
  expect(hidden('handler-row')).toEqual([true])
  expect(hidden('routing-option')).toEqual([true])
  expect(offeredHandlers()).toEqual(['block', 'ask', 'context'])

  csrfFetch.mockResolvedValue(respond(record()))
  change(field('handler.action'), 'context')
  await flush()
  expect(lastBody().handler).toEqual({ type: 'context', content: '' })
  expect(hidden('reason-row')).toEqual([true])
  expect(hidden('content-row')).toEqual([false])

  change(field('handler.content'), 'Follow the topic rules.')
  await flush()
  expect(lastBody()).toEqual({
    on: 'pre_dispatch', handler: { type: 'context', content: 'Follow the topic rules.' },
    when: { body_pattern: 'sk-\\w+', scope: 'direct' }
  })

  change(field('handler.action'), 'ask')
  change(field('handler.reason'), 'Check first')
  await flush()
  await flush()
  expect(lastBody().handler).toEqual({ type: 'ask', reason: 'Check first' })
})

test('choosing pre_dispatch switches to context and server validation errors show inline', async () => {
  await openRule()
  expect(offeredHandlers()).toEqual(['agent', 'human', 'none'])
  expect(hidden('pre-dispatch-row')).toEqual([true, true])
  expect(hidden('reason-row')).toEqual([true])
  expect(hidden('content-row')).toEqual([true])
  expect(field('handler.action').value).toBe('')

  csrfFetch.mockResolvedValueOnce(respond({ errors: ['Content is required'] }, { ok: false, status: 422 }))
  change(field('on'), 'pre_dispatch')
  await flush()
  expect(lastBody()).toEqual({ on: 'pre_dispatch', handler: { type: 'context', content: '' } })
  expect(field('handler.action').value).toBe('context')
  expect(text('errors')).toBe('Content is required')

  csrfFetch.mockResolvedValueOnce(respond(record()))
  change(field('on'), 'post_response')
  await flush()
  expect(lastBody().handler).toEqual({ type: 'tool', name: '', arguments: {} })
  expect(offeredHandlers()).toEqual(['tool'])
})

test('a stored handler type the event does not allow stays visible', async () => {
  await openRule(record({ rule: { on: 'comment_created', handler: { type: 'tool', name: 'x', arguments: {} } } }))
  expect(field('handler.type').value).toBe('tool')
  expect(offeredHandlers()).toEqual(['agent', 'human', 'none', 'tool'])
})

const scopeLabels = () => [...field('when.scope').options].map(option => option.textContent)

test('scope options describe the linked item itself for pre_dispatch and its children otherwise', async () => {
  await openRule(record({ rule: { on: 'pre_dispatch', handler: { type: 'context', content: 'x' }, when: { scope: 'direct' } } }))
  expect(scopeLabels()).toEqual(['Only turns on the linked item itself', 'Anywhere in the linked subtree'])

  csrfFetch.mockResolvedValue(respond(record()))
  change(field('on'), 'child_added')
  await flush()
  expect(scopeLabels()).toEqual(['Only directly under the linked item', 'Anywhere in the linked subtree'])
})

test('creative_completed describes the linked item itself and hides comment conditions', async () => {
  await openRule(record({ rule: { on: 'creative_completed', handler: { type: 'agent', agent_ids: [] }, when: { scope: 'direct' } } }))
  expect(scopeLabels()).toEqual(['Only the linked item itself', 'The linked item or anything in its subtree'])
  expect(document.querySelector('[data-role="scope-row"]').hidden).toBe(false)
  document.querySelectorAll('[data-role="comment-condition"]').forEach(row => expect(row.hidden).toBe(true))
})

test('scope options keep their text when labels are missing', () => {
  const select = document.createElement('select')
  select.innerHTML = '<option value="direct">Direct</option><option value="subtree">Subtree</option>'
  labelScopes(select, 'pre_dispatch', undefined)
  labelScopes(select, 'child_added', { scopes: { direct: 'Under' } })
  expect([...select.options].map(option => option.textContent)).toEqual(['Under', 'Subtree'])
})
