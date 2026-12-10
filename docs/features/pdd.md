# PPT Driven Development (PDD)

PDD turns a creative into a slide deck that an AI agent writes and people
review slide by slide before anything is implemented. It adds no models: a
deck is a creative subtree, and the slide view (`creatives/:id/slide_view`)
already presents it.

## Flow

1. A writer opens the creative's slide view and clicks **PDD** in the controls
   under the slide, right after the chat button. The button appears for writers
   on creatives that are not already a deck, a slide, a workflow rule, an inbox
   or a PDD template. The creative list (the tree) has no PDD button; PDD
   start and slide approval both live in the slide view.
2. `POST /creatives/:id/pdd_start` (`Creatives::PddStartsController`,
   `Pdd::Starter`) requires write access to the placement and its origin. It:
   - changes the origin's type to `deck` through the ordinary type transition,
     under the origin row lock;
   - posts the system notice "Set up the PDD template and workflow rules. You
     can start the review." in the deck's main topic (the template and its
     rules are in place by then);
   - posts, as the user, an instruction asking the agent to write the deck from
     the creative's current description, following the PDD template. Ordinary
     routing then starts the agent.
3. The slide view reloads as a deck (with its Approve controls) and opens its
   chat on the deck's main topic, where the kickoff messages are. The agent creates one child per slide. Untyped creatives
   created under a deck, or under a slide inside a deck, become `slide`
   automatically (`Creative::Deckable`). An explicit type, a linked creative
   and a slide outside any deck keep their type.
4. People review each slide in its own chat. A slide's progress is its approval
   state (0 = in review, 1 = approved), so the deck's progress is its approval
   rate. See [Approval](#approval) for how slides are approved and what happens
   when the deck reaches 100%.

## Slide layout

The slide view lays every creative out the same way (`modules/slide_layout.js`,
`slide_view.css`), so a deck written as plain Markdown still reads as slides:

- **Title**: a leading heading, or the first line of the first paragraph. A
  slide that is only a title (plus at most one more line) is shown as a cover.
- **Body**: regular weight. Lines of one paragraph (Markdown line breaks) are
  spaced like list items, and a bold-only line heads the lines after it.
- **Column**: one centered column of the same width on every slide; Korean
  wraps between words, and tables wrap inside the column.
- **Fit**: type follows the room the slide has (the window minus the chat) and
  shrinks, down to half size, until the slide fits without scrolling. Only a
  slide still too long at half size scrolls.

`.ppt-slide` HTML slides keep their own layout and are not rearranged.

## Approval

The slide view (`creatives/:id/slide_view`) of a deck shows the deck's approval
rate ("3/11 approved") next to the slide counter, and on each leaf slide an
**Approve** toggle for writers (`modules/slide_approval.js`).

- The toggle sets the slide's progress to 1 or back to 0 through the ordinary
  creative update (`PATCH /creatives/:id`), so its write-permission check and
  progress rollup apply. Slides with sub-slides take their progress from them
  and have no toggle; the deck itself has none either.
- The rate comes from `GET /creatives/:id/pdd_approval`
  (`Creatives::PddApprovalsController`, `Pdd::Approval`): the deck's active leaf
  slides the user can read, which of them are approved, and whether the user may
  approve (write on the deck). A placement of the deck answers for its origin.
- Every progress change of a slide is announced on `PddApprovalChannel` for its
  deck, and each open slide view reloads the rate, so other viewers see
  approvals live. The view also reloads after its own toggle.
- Slides added, moved, archived or removed are announced the same way, so the
  view also refetches its slide list (`GET /creatives/:id/slide_view.json`)
  and stays on the slide on screen. Slides the PDD writer creates after
  **PDD** reloaded the view can be navigated to and approved without a reload.
- Editing an approved leaf slide's description sets its progress back to 0 in
  the same save, unless that save sets the progress itself
  (`Creative::SlideApproval`). Re-approval is needed, and the deck drops below
  100%.

## Implementation

When the deck's rolled-up progress reaches 100% (the last slide is approved),
the deck raises the rule-only `creative_completed` event
([workflow rules](../workflow_rule_editor.md#completion-rules)). The template's
**approval rule** (`on: creative_completed`, `scope: direct`, Auto) matches the
deck root only, because the template is linked on the deck: completed sections
inside the deck do not match. Its instruction, posted in the deck's Main topic
for the deck's agent, asks it to:

1. Send `approval_request` to the deck owner with the approval question: the
   deck title, the default goal (implement to the deck's completion criteria in
   one final feature PR to main, with reviewed sub-PRs on the feature branch,
   pr_monitor on each PR, Codex review handling, preview verification; the user
   decides the final merge), and the note that the approval reason may change
   scope, priority or completion criteria.
2. On denial, do nothing further.
3. On approval, check the deck is still at 100%, find or create the deck's
   **Implementation** (구현) topic, post the goal adjusted by the approval
   reason there, and start `keep` once with that `topic_id`. The goal also tells
   the loop to ask for approval and wait when more decisions are needed, and to
   leave the work incomplete and report remaining work and PR status when keep
   reaches its maximum.

Slides reach the implementation through the deck's context, as for any creative.

## Sync

PRs are linked to a deck by registering them with `pr_monitor` on one of the
deck's topics (the Implementation topic, or a slide's). When such a PR is
merged, the webhook raises `github_pr_merged` on the creative that owns the
topic as well as on the creative the repository is linked to
(`WebhooksController#dispatch_channel_workflow_event`), so the rule is found
through the deck's contexts even when the repository is linked further up. The template's **sync rule** (`on: github_pr_merged`, Auto) asks the
agent to compare the merged change with the deck's slides, revise the slides the
implementation differs from (setting them back to 0 for re-approval), and report
what changed, so the deck stays honest about what was built. There is no
separate slide-to-PR link or UI.

## The PDD template

`Pdd::Template.for(user)` finds or creates one root-level creative of kind
`pdd_template` per user, owned by that user. It is created on first use, in the
user's locale, from `collavre.pdd.template` (`config/locales/pdd.{en,ko}.yml`):
the root description holds the title and purpose, and each section is a child:

- **Default structure**: Problem, Solution, Key decisions, User flow, Screens,
  Data/Structure, Edge cases, Completion criteria, Phase plan.
- **Slide rules**: one message per slide with a conclusion-style title; at most
  five bullets; comparisons as tables, structure as HTML/SVG diagrams;
  visually important slides as `.ppt-slide` HTML (layout through classes and
  `data-ppt-format`, inline `style` only for colors); suggest splitting
  overloaded slides; keep the deck at most two levels below its root; state
  open issues on the slide's last line.
- **Review and approval**: the progress rules above.

Two workflow-rule children (`data.kind = workflow_rule`) follow the guide: the
approval rule and the sync rule described above. Their instructions come from
`collavre.pdd.rules` in the owner's locale. Each carries a stable marker
(`data.pdd_rule`: `approval` or `sync`, a reserved metadata key), and
`Pdd::Template.for` adds any missing one, under the template row lock, so
templates created before the rules existed get them on next use (a PDD start or
a deck conversion). Present rules are never rewritten, so user edits stay, and an
archived rule counts as present. The template mixes guide and rules, so it is
not a rule-only container: the guide still reaches prompts, while the rules stay
configuration that only `Workflow::Resolver` reads (see
[workflow rules](../workflow_rule_editor.md)).

An archived template is replaced by a new one on next use. The type is
protected (`:both`), so the selector cannot create or dissolve templates.

## System Creative Context

When a creative becomes a deck, through **PDD** or a type change, a template
is added to the deck's `data["system_context_ids"]`. Its workflow rules run as
the deck owner, so the acting human user's template is used only when they are
an admin of the deck (the permission needed to change its contexts, as in
`CreativesController#update_contexts`); a writer, an agent or no one acting gets
the owner's template (`Creative::Deckable#pdd_template_owner`). Adding it is idempotent, and later
edits of an existing deck do not add it again.

System contexts are part of the normal context model (`Creative::Contextual`):

- `effective_context_ids` and `ordered_context_ids` include them, and the
  subtree inherits them like ordinary contexts. AI prompts
  (`AiAgent::MessageBuilder`) and the workflow resolver read them through
  `ordered_context_ids`. Neither path, nor any agent system prompt, changed.
- They are always listed first, outermost ancestor first, before the contexts
  users arrange. They are order-locked.
- `update_context_settings` ignores them in `context_ids` and `context_order`,
  so that request cannot add, remove or reorder them. They can be turned off
  through `disabled_context_ids` like any other context.
- A person with write access (not an agent) can remove one from the creative
  that registered it: `DELETE /creatives/:id/system_contexts/:context_id`
  (`Creatives::SystemContextsController`, `Creative#remove_system_context`).
  Its on/off state goes with it. On a descendant, where it is inherited, it can
  only be turned off. Removing the PDD template also takes its approval and
  sync rules off the deck; the deck keeps its type, slides and approvals.
  Nothing adds it back while the creative stays a deck: an admin can link the
  template again as an ordinary context.
- `system_context_ids` is a reserved metadata key, so metadata edits keep it.
- Automation badges, the `child_added` trigger and workflow rule anchors treat
  them as contexts the deck links itself (`linked_context_ids`).

The chat context bar shows them first with a **System** badge, and they cannot
be dragged or used as drop targets. The on/off toggle works as before. Writers
see a remove button (after a confirmation) on the creative that registered the
context.

## Session-backed agents

Agents with persistent sessions receive only the new turn unless
`MessageBuilder#build` reports `context_changed`. That check compares the
agent's last reply in the topic with `updated_at` of every injected creative,
their subtrees, and the ancestors of the chat's creative. Registering a system
context, or turning one off, saves the deck or the slide, which is the chat's
creative or one of its ancestors. Editing the template touches an injected
creative. Each case therefore sends the full context again; see
`message_builder_system_context_test.rb`.
