// Rule settings panel under the inline editor's rich text. The rich text stays
// the rule's instruction (saved with the creative); this panel saves
// `data.workflow_rule` through PATCH /creatives/:id/workflow_rule on each change.
import csrfFetch from '../../lib/api/csrf_fetch'
import { copyRule, templateRule, applyField, toggleAgent, setSources } from './rule_draft'
import { renderRule, showMessages } from './rule_panel_view'

const JSON_HEADERS = { 'Content-Type': 'application/json', Accept: 'application/json' }

export class WorkflowRulePanel {
  constructor(form) {
    this.root = form?.querySelector('[data-workflow-rule-panel]')
    if (!this.root) return
    this.labels = JSON.parse(this.root.dataset.labels || '{}')
    this.queue = new Map()
    // Latest snapshot per rule until its save settles, so a rule reopened
    // meanwhile shows it instead of the settings stored before the save.
    this.unsaved = new Map()
    this.root.addEventListener('change', event => this.change(event.target))
    this.root.addEventListener('click', event => this.pickTemplate(event.target.closest('[data-template]')))
    // Enter in a text field must not submit the creative form.
    this.root.addEventListener('keydown', event => {
      if (event.key === 'Enter' && event.target.matches('input')) event.preventDefault()
    })
  }

  role(name) { return this.root.querySelector(`[data-role="${name}"]`) }
  url(id) { return this.root.dataset.urlTemplate.replace('RULE_ID', id) }
  get canManage() { return this.record?.can_manage === true }

  // Shows the panel for a saved rule and hides it for anything else.
  sync(id, type) {
    if (!this.root) return
    if (!id || type !== 'workflow_rule') return this.hide()
    if (String(id) !== this.id) this.open(String(id))
  }

  hide() {
    if (!this.root) return
    this.request?.abort()
    this.id = null
    this.record = null
    this.root.hidden = true
  }

  dispose() { this.hide() }

  async open(id) {
    this.request?.abort()
    const request = this.request = new AbortController()
    Object.assign(this, { id, record: null })
    this.root.hidden = false
    this.role('templates').hidden = true
    this.role('controls').hidden = true
    this.messages()
    this.status(this.labels.loading)
    try {
      const response = await csrfFetch(this.url(id), { signal: request.signal, headers: JSON_HEADERS })
      if (!response.ok) throw new Error(`HTTP ${response.status}`)
      const record = await response.json()
      if (this.id !== id) return
      this.status('')
      this.show(record)
    } catch (error) {
      if (error.name !== 'AbortError' && this.id === id) this.status(this.labels.load_failed)
    }
  }

  show(loaded) {
    const unsaved = this.unsaved.get(String(loaded.id ?? this.id))
    const record = this.record = unsaved ? { ...loaded, rule: unsaved } : loaded
    this.draft = copyRule(record.rule)
    this.render()
    if (record.rule == null) return this.messages()
    if (record.valid === false) return this.messages(record.errors, record.warnings)
    this.messages([], [...(record.errors || []), ...(record.warnings || [])])
  }

  // A rule without settings yet starts from a template.
  render() {
    const choosing = this.record.rule == null && this.canManage
    this.role('templates').hidden = !choosing
    this.role('controls').hidden = choosing
    this.role('controls').disabled = !this.canManage
    renderRule(this.root, this.draft, this.record, this.labels)
    if (!this.canManage) this.status(this.labels.read_only)
  }

  pickTemplate(button) {
    if (!button || !this.canManage) return
    this.draft = templateRule(button.dataset.template, this.labels)
    this.record = { ...this.record, rule: this.draft }
    this.render()
    this.save()
  }

  change(input) {
    if (!this.canManage) return
    if (input.dataset.agent !== undefined) {
      toggleAgent(this.draft, input.dataset.agent === '' ? null : Number(input.dataset.agent), input.checked)
    } else if (input.dataset.source !== undefined) {
      setSources(this.draft, [...this.role('sources').querySelectorAll('input:checked')].map(box => box.dataset.source))
    } else {
      try {
        if (!applyField(this.draft, input.dataset.field, input.type === 'checkbox' ? input.checked : input.value)) return
      } catch (error) {
        if (!(error instanceof SyntaxError)) throw error
        return this.messages([this.labels.invalid_json])
      }
    }
    renderRule(this.root, this.draft, this.record, this.labels)
    this.save()
  }

  // One request at a time. Each change queues a snapshot of its rule (the
  // latest per rule wins); queued snapshots are sent once the request
  // settles, even after another rule was opened or the panel was hidden.
  async save() {
    // A link row edits the rule it points to (the loaded record's id).
    const ruleId = this.record.id ?? this.id
    const rule = copyRule(this.draft)
    this.queue.set(String(ruleId), { id: this.id, ruleId, rule })
    this.unsaved.set(String(ruleId), rule)
    if (!this.saving) this.saving = this.drain().finally(() => { this.saving = null })
    return this.saving
  }

  async drain() {
    for (const [key, { id, ruleId, rule }] of this.queue) {
      this.queue.delete(key)
      if (this.id === id) this.status(this.labels.saving)
      await this.persist(id, ruleId, rule)
      if (this.unsaved.get(key) === rule) this.unsaved.delete(key)
    }
  }

  async persist(id, ruleId, rule) {
    try {
      const response = await csrfFetch(this.url(ruleId), {
        method: 'PATCH', headers: JSON_HEADERS, body: JSON.stringify({ workflow_rule: rule })
      })
      const result = await response.json().catch(() => ({}))
      if (this.id !== id) return
      if (!response.ok) return this.failed(result.errors || [result.error || this.labels.save_failed])
      this.record = { ...this.record, ...result }
      this.status(this.labels.saved)
      // Advisory parser diagnostics do not block saving; show them as warnings.
      this.messages([], [...(result.errors || []), ...(result.warnings || [])])
    } catch {
      if (this.id === id) this.failed([this.labels.save_failed])
    }
  }

  failed(errors) {
    this.status('')
    this.messages(errors)
  }

  messages(errors = [], warnings = []) {
    showMessages(this.role('errors'), errors)
    showMessages(this.role('warnings'), warnings)
  }

  status(text) { this.role('status').textContent = text || '' }
}
