# Workflow rule editor

Workflow creatives own ordered routing rules. Their immediate children are rules;
descendants of a rule are notes. The editor uses the same schema as the routing
resolver. Saved rules route immediately; there is no shadow or opt-in mode.

## Open and edit

1. Create a creative and set `kind: workflow` in its existing metadata editor.
2. Open that workflow's tree and follow the workflow editor link.
3. Add a titled rule, choose an event and handler, and save. Agent handlers can
   select several responders, or Auto (the first option, the default when no agent
   is selected). Set an optional execution topic name; blank uses Main.
   Human and none handlers both silence AI routing.
4. Add optional conditions: source, whether the author is an agent, body phrases,
   and Liquid under Advanced. All configured conditions must match; source and
   body phrase lists each match any item. Liquid has no `agent` binding.
5. Reload to verify the saved rule. Use the existing tree to rename or reorder
   rules. The first matching rule wins; a matched silent or ineligible handler
   never falls through to another rule or the agent defaults.

Reading requires creative access; creating and updating rules require admin
permission. A collaborator with write permission can inspect the panel but cannot save.
New rules retain the workflow owner's ownership; creation history records the
administrator who created them. Each rule's controls reflect its own permissions.
Creation initializes inherited permissions before returning, so collaborators can
continue editing while background permission jobs are queued. It then enqueues the
standard creation broadcast for subscribed creative trees.
Invalid rules show parser errors and cannot be saved until repaired. The editor
checks Liquid syntax without rendering it; malformed conditions return 422 and
leave the stored rule unchanged. Both shorthand conditions and full Liquid
templates are supported. Advisory
warnings, including unknown condition keys and unknown `emits`, do not block
saving. The editor preserves fields outside its controls. Advanced rule data can repair
malformed values that the structured fields cannot express; changes are applied
explicitly before saving. Saving or previewing rules never executes them.

## Scope and rollout

Pin the workflow as a creative context to apply it in that creative's subtree.
Own pins precede inherited pins; disabled context pins remove the workflow from
that scope. Agent permission hints in the editor refer to the workflow creative.
Each actual target creative's permissions still decide whether an agent can
respond; pinning a workflow grants no permissions.

Matched rules always route; there is no routing mode policy. A workflow miss
retains topic assignment, then agent defaults. Routing precedence is review author →
explicit mention → matching enabled workflow → topic primary agent → agent defaults.
Session topics (with `session_id`) retain primary-agent routing before workflows:
their immutable pin identifies the registered client. They skip workflow evaluation;
explicit mentions and review routing retain their precedence.
Matched human, none, or ineligible workflow handlers block ordinary topic assignment too.
Durable workflow admissions retain this precedence when queued or resumed;
current scope and permissions still gate execution.

### Auto responders

An agent handler with empty `agent_ids` (shown as Auto) still owns the event: it
posts the rule instruction, records the execution and counts toward the chain. The
responders are chosen by ordinary routing for the triggering event — the topic
primary agent, otherwise agents whose routing expressions match. This applies to
`comment_created` and to `workflow_step_completed`, whose routing context is the
reply that completed the previous step (its topic and creative). When ordinary
routing finds nobody (for example an event without a topic and no agent with a
matching routing expression), no instruction is posted and the execution is sealed
with reason `no_eligible_agent`; the event does not fall through to another rule.

## Execution and recovery

Each admitted agent rule posts `@Agent name: rule content` as a public instruction
in the event creative's execution topic. `topic_name` is an optional string in
`workflow_rule`; omitted or blank selects Main. After trimming, names are limited
to the database column limit, or 255 characters when the adapter reports no limit.
This application limit is enforced when saving rules (including on SQLite).
Existing topics are reused, and missing topics are created. Archived, History, session, and inbox
System topics cannot be destinations. The instruction uses the triggering message's
author, preserves workspace attribution, and never reparses mentions or runs the
workflow matcher again. Multiple admitted agents receive a single message with
all their `@Name:` prefixes; scheduler-rejected agents are excluded. Mention metadata
is built from admitted agent IDs, so duplicate names or mentions within rule content
cannot change the recipients. Dispatch-suppressed instruction comments also leave any
trigger loop awaiting user input unchanged. The selected responders execute
against that persisted message, so their replies and activity logs appear in its topic. The original
message stays in place and is provided as authorized source context to the AI.
The source text is frozen at admission. Its creative links participate in prompt
context resolution after source authorization and linked-creative read permission
checks, using the existing subtree, deduplication, and workflow-exclusion rules.
When source and destination topics coincide, the source is excluded from history
before the history limit is applied; it appears once in the trigger and older
conversation can fill the history window. Source image attachments are read live
and included in the multimodal trigger only after dispatch identity, scope, and
current permissions are validated; withdrawn or deleted sources provide no images.

Selection snapshots the instruction from the same rule row as its handler and
destination configuration. Later rule edits cannot mix instruction versions with
the selected configuration; current reachability and permissions still gate admission.
The execution retains that instruction snapshot and stores its destination anchor
in `context.invocation`. Admission, message, and outboxes commit atomically;
redelivery reuses that message. Source and destination withdrawal stop pending
work. Scheduling uses destination policy.
Cross-topic child events retain their persisted parent chain and its cumulative
limits. Existing admissions without an invocation retain their original anchor.

Example rule data (the instruction itself is the rule creative's content):

```json
{
  "on": "comment_created",
  "handler": { "type": "agent", "agent_ids": [42] },
  "topic_name": "Analysis"
}
```

Set `emits` in Advanced rule data to a registered event, such as
`workflow_step_completed`. An agent rule publishes one child after every admitted
responder completes with a usable public reply. The child preserves correlation,
advances depth, and uses the reply from the lowest admitted agent ID as its anchor.
Generated text is not parsed again for explicit mentions. `comment_created` can
also be emitted as a logical routing event without creating another comment.

Human handlers create a generic, linked action-needed entry in the target
creative owner's Inbox and stop. None handlers ignore the event. Neither emits;
the editor warns when they have an `emits` value. Login cards, review-only updates
without an anchor, failed tasks and unusable replies stop continuation. A separate
login replay or manual retry cannot reopen a sealed workflow; send a new message.

Each scope-local chain allows relative depth 8, absolute depth 64, 16 admitted
agent tasks and 16 rule executions. A rule can run once per chain. Ordinary
mentions, topic primary agents and expression fallback retain their existing
routing and limits. Settings saves produce no workflow execution, child event or
handoff notice.

Executions freeze their rule and admitted responders. Durable outboxes and a
recurring workflow sweep recover scheduling/publication gaps with at most three
attempts. Drop Trigger redelivery preserves its serialized job ID receipt; new
jobs, cron invocations and deliberate restarts can create separate handoffs.
Current scope and permissions are rechecked. A topic move can stop pending
work without transferring its chain, and access restoration does not reopen it.

Workflow push is best effort. The Inbox entry survives push failure. Only an
explicitly disabled notification preference suppresses push; unset permits it.
A queue attempt has 30 minutes to start, followed by a five-minute transport lease,
with three total attempts. A lost job or pre-enqueue crash therefore waits for
queue expiry plus sweep and recovery delay. Repeated queue delays can exhaust
attempts with no transport calls, and a crash after transport acceptance can
produce a duplicate push. These deadlines are not delivery or recovery SLAs.

For diagnostics, inspect `Collavre::Workflow::Chain` by `correlation_id` and scope,
its `executions`, their `reason`, and `outboxes`. Tasks carry
`workflow_execution_id`; ordinary restored dispatches and separate login replays
do not inherit that reference. Execution logs include IDs, depths and reason
codes without copying message bodies.

## API

- `GET /creatives/:workflow_id/workflow`: ordered visible active direct rules,
  parser diagnostics, vocabulary options, agent options, and management state.
- `POST /creatives/:workflow_id/workflow_rule`: `{ description, workflow_rule }`
  creates one rule and returns 201.
- `PATCH /creatives/:rule_id/workflow_rule`: `{ workflow_rule }` replaces the
  rule payload while retaining its title and unrelated metadata, returning 200.

Fatal validation returns 422; insufficient permissions return 403. Workflow
links resolve to their origin. A direct linked child with its own rule metadata
is interpreted and updated on that direct row, matching the routing resolver.
