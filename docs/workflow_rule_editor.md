# Workflow rules

There is no workflow creative type. A workflow is a set of rules
(`data.kind = workflow_rule`) placed under an ordinary document. Rules are leaves:
the resolver never descends below a rule, and descendants of a rule are notes.
Saved rules route immediately; there is no shadow or opt-in mode.

## Create and edit

1. Under any ordinary document (not the root, an inbox or another rule), add a
   childless creative and set its type to "⚡ Workflow rule" in the inline type
   selector. This needs admin permission on the creative and on its parent. The
   conversion is one-way: a rule cannot be turned back into another type.
2. The rule's rich text is its instruction. Below it, the inline editor shows the
   rule settings panel. A rule without settings first offers starting templates
   (child item added, matching comment, PR monitor, block messages with secrets,
   add context to every turn, blank) that fill in and save the panel.
3. Basic settings are **When** (the event) and **Who**: Auto (empty `agent_ids`,
   ordinary routing picks the responder) or one or more agents. **Advanced**
   holds the handler type (agents, a person through the Inbox, or nobody), the
   scope for `child_added` (directly under the linked item or anywhere in its
   subtree) and `creative_completed` (the linked item itself or anything in its
   subtree), conditions (sources, whether the author is an agent, body phrases,
   Liquid), the execution topic name (blank uses Main) with the option to branch
   the new topic from Main (`topic_seed`), and run settings: repeat until done
   with max runs and interval. All configured conditions must match; source and
   body phrase lists each match any item. Liquid has no `agent` binding.
4. Each change saves immediately through `PATCH /creatives/:rule_id/workflow_rule`.
   Parser errors are shown inline and nothing is saved; warnings are shown
   without blocking. Users without admin on the rule and its document see the
   settings read-only.
5. Use the existing tree to rename or reorder rules. The first matching rule wins;
   a matched silent or ineligible handler never falls through to another rule or
   the agent defaults.

Updating a rule requires admin permission on the rule and on the document that
holds it: a rule applies wherever that document is connected as context, so admin
on just the rule (for example a writer who owns a child) cannot repurpose a
document others rely on. Invalid rules return parser errors and are not saved.
Liquid syntax is checked without rendering it; malformed conditions return 422 and
leave the stored rule unchanged. Advisory warnings, including unknown condition
keys and unknown `emits`, do not block saving. Unrelated metadata is preserved.
Saving rules never executes them.

## Scope and order

Rules apply through the chat context bar. Connect a document holding rules (or a
single rule) as a context of a creative; the connection is inherited by its
subtree, and disabling an inherited context turns it off for that item.

The resolver takes the context bar entries in display order (inherited entries in
the ancestors' order, then this creative's own), skipping disabled entries and the
creative itself, and resolves each to its effective origin. Each entry's subtree is
walked depth-first in pre-order: a node, then its children by `sequence, id`, fully
descending before the next sibling. Entries are walked one after another, so
evaluation order is the top-to-bottom visual order. An entry that is itself a rule
contributes just that rule. Links inside a subtree are not followed. A rule reached
from several entries counts once, at its first position. The walk stops after 2,000
nodes and keeps at most 200 valid rules; both limits log a warning.

Rules and documents holding nothing but rules are configuration: they are never
put into an AI prompt. A connected document whose active subtree consists only of
rules is dropped entirely; a document that mixes rules with content keeps its
content and omits the rules.

Each actual target creative's permissions still decide whether an agent can
respond; connecting rules grants no permissions. A workflow miss retains topic
assignment, then agent defaults. Routing precedence is review author → explicit
mention → matching rule → topic primary agent → agent defaults. Session topics
(with `session_id`) retain primary-agent routing before workflows: their immutable
pin identifies the registered client. They skip workflow evaluation; explicit
mentions and review routing retain their precedence. Matched human, none, or
ineligible workflow handlers block ordinary topic assignment too. Durable workflow
admissions retain this precedence when queued or resumed; current scope and
permissions still gate execution.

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
Rule-only events (`child_added`, `creative_completed`, `github_pr_*`) instead fall
back to an agent shared on the event's creative before sealing, the nearest
share winning: a write agent of the new child's parent for `child_added`;
otherwise a write agent of the event creative itself, then one with feedback
(the permission ordinary routing needs to respond).

### Jev arbitration

The `jev_bid` arbitration strategy applies when ordinary agent routing reaches
arbitration for an ambient comment. It filters ineligible candidates and asks
the Jev routing judge to choose a responder or nobody. A decision above the high
confidence threshold is applied if the selected agent has the required
capability and its machine has the required tool or label. Confidence below the
low threshold leaves the comment unanswered. Intermediate confidence, an
unavailable judge, or a selected agent lacking either requirement falls back to
heuristic bidding.

Agents that run through a CLI Proxy gateway are offered to the judge together
with the machine their gateway reported: OS and architecture, installed tools,
operator labels and GPUs (the values on the gateway's runtime card; never its
name or host). The same judge call also answers `required_runtime`: the one
tool or label the machine must have for the work to be possible, or `none`.
When a request needs several, the judge names the one hardest to get on another
machine, for example `xcode` over `docker`. The fallback bid then runs among the
agents that have both the required capability and the required tool or label,
and among every candidate when none does, so routing never blocks the work.
An agent whose gateway has not reported an environment, or that does not use a
gateway, stays a candidate but counts as lacking any machine requirement. The
question is omitted when no candidate's machine reported a tool or label.

To try it for one creative, add an arbitration override in **Admin →
Orchestration** with `scope_type: Creative`, the creative ID as `scope_id`, and
`strategy: jev_bid` in the configuration. Forced routes such as explicit mentions
and a pinned primary agent bypass this arbitration. Fresh judgments are recorded
as `routing_decision` activity entries, including the judged
`required_capability` and `required_runtime` and, when the pick was corrected,
the reason `pick_lacks_capability` or `pick_lacks_runtime`.

## Hook rules

Hook events act around an agent turn instead of routing it to a responder.
They allow only their own handler types, and the routing options `emits`,
`topic_name`, `topic_seed` and `run` are rejected on them (the panel hides
those fields and the Handled by row):

| Event | Runs | Allowed handlers |
|---|---|---|
| `post_response` | after an agent's final reply | `tool` |
| `pre_dispatch` | before a turn is handed to an agent | `block`, `ask`, `context` |
| routed events (`comment_created`, `workflow_step_completed`, `child_added`, `creative_completed`, `github_pr_*`) | — | `agent`, `human`, `none` |

Every matching hook rule runs; the first-match rule above applies to routed
events only.

### pre_dispatch

A `pre_dispatch` rule decides whether, and with what extra context, a turn
reaches its agent. Conditions are the usual `source`, `author_agent`,
`body_contains`, `body_pattern`, `liquid`, `scope` and `judge`.
`scope: direct` matches only turns on the creative whose context bar links the
rule (not its children); `subtree` (the default) matches turns anywhere below
it. The panel labels the scope options accordingly for this event.

```yaml
kind: workflow_rule
workflow_rule:
  on: pre_dispatch
  when:
    body_pattern: "(?:sk-[A-Za-z0-9_-]{20,}|AKIA[0-9A-Z]{16})"
  handler:
    type: block               # block | ask | context
    reason: "Remove the secret and send again."
```

| Handler | Effect | Fields |
|---|---|---|
| `block` | The turn is not delivered; the sender is notified with the reason. | `reason` optional (Liquid, at most 500 characters) |
| `ask` | The turn pauses until the agent's owner approves it. | `reason` optional (Liquid, at most 500 characters) |
| `context` | The rendered content is appended to the agent's turn. | `content` required (Liquid, at most 4,000 characters); `reason` is not used |

`content` is rejected on `block` and `ask`. When several rules match, the
strictest outcome wins: `block` > `ask` > `context` > allow.

In the panel, choosing **Before an agent receives a message** shows a **Then**
selector (block, ask, add context) with the reason field or the context text
area. Switching to this event starts as `context` with empty content, which the
server rejects until content is written, so picking the event never blocks or
pauses turns on its own. Server validation errors are shown inline.

Rules run before the system prompt-injection screening stage and can only make
dispatch stricter: no rule can skip, weaken or replace screening, and context a
rule appends is screened together with the rest of the turn. Screening itself is
configured only by admins (see [Prompt-injection screening](prompt_injection_screening.md))
and is not shown in the rule panel.

## Child-added rules (formerly Drop Trigger)

`child_added` fires when a creative is created under, or moved into, a parent.
Rules, inboxes and bulk imports never fire it. The rule runs on the new child:
its instruction is posted in the child's execution topic, followed by a link to
the added child. Only rules answer this event; without a matching rule nothing
runs.

- `when.scope: direct` matches only when the new child's parent is the creative
  whose context bar links the rule (or the document holding it); `subtree`
  (the default) matches anywhere below it.
- An Auto handler (empty `agent_ids`) falls back to the parent's writable AI
  agent when ordinary routing finds nobody.
- `run: { mode: until_done, max:, cooldown: }` keeps the first responder working
  through the repeat loop (`[STATUS: DONE/CONTINUE/BLOCKED]`, verification,
  Pause/Resume/Restart in the chat header) instead of answering once. `max` is
  1-1000 and `cooldown` 0-3600 seconds, like `/keep`.
- `topic_seed: branch_main` creates a missing named execution topic as a branch
  of the child's Main conversation.

Drop Trigger, the former per-container "on child enter" toggle, is now exactly
such a rule. To make a stage that processes everything dropped into it, add a
rule under the stage, link it in the stage's context bar, and configure:

```json
{
  "on": "child_added",
  "when": { "scope": "direct" },
  "handler": { "type": "agent", "agent_ids": [] },
  "run": { "mode": "until_done", "max": 10, "cooldown": 10 },
  "topic_name": "Drop Trigger",
  "topic_seed": "branch_main"
}
```

The upgrade converts every enabled Drop Trigger container this way: it adds the
rule above under the container (owned by the container's owner, with a default
instruction to process the added creative according to the stage's purpose),
links it in the container's context bar and removes `data.trigger.on_child_enter`.
Edit the rule's instruction to describe the stage. Loops that Drop Trigger
already started keep running and can still be paused, resumed or restarted.

## Completion rules

`creative_completed` fires when a creative with children reaches 100% rolled-up
progress from below 100%, for example when the last slide of a
[PDD deck](features/pdd.md) is approved. Leaves, linked placements, rules and
inboxes never fire it, a tree without any linked context does not even enqueue
the job (`CreativeCompletedJob`), and the job dispatches only when the creative
has an active context entry. Falling below 100% and reaching it again fires it
again. Only rules answer this event. The rule runs on the completed creative:
its instruction is posted in that creative's execution topic (`topic_name`,
blank for Main), followed by a link to the completed creative, and it speaks for
the creative's owner.

- `when.scope: direct` matches only the creative whose context bar links the
  rule (or the document holding it), so a rule linked on a deck runs for the
  deck and not for its completed sections; `subtree` (the default) matches any
  completed creative below it.
- Comment conditions (`author_agent`, `body_contains`, `body_pattern`) never
  match it; the panel hides them.
- An Auto handler falls back to the completed creative's writable AI agent when
  ordinary routing finds nobody.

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
attempts. `child_added` redelivery preserves its serialized job ID receipt; new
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

- `GET /creatives/:rule_id/workflow_rule`: the rule payload, diagnostics, warnings
  and `can_manage`, plus `events` (name and sources) and the `agents` the user may
  select. Needs read permission; a link row returns the rule it points to, whose
  `id` is where settings are saved.
- `PATCH /creatives/:rule_id/workflow_rule`: `{ workflow_rule }` replaces the
  rule payload while retaining its title and unrelated metadata, returning 200
  with the payload, parser diagnostics, warnings and `can_manage`.

Fatal validation returns 422; insufficient permissions return 403. A rule must be
active and placed under an active document that is not an inbox or another rule.
A direct linked child with its own rule metadata is interpreted and updated on that
direct row, matching the routing resolver.
