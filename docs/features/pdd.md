# PPT Driven Development (PDD)

PDD turns a creative into a slide deck that an AI agent writes and people
review slide by slide before anything is implemented. It adds no models: a
deck is a creative subtree, and the slide view (`creatives/:id/slide_view`)
already presents it.

## Flow

1. A writer clicks **PDD**, right after a creative's chat button. The button
   appears for writers on creatives that are not already a deck, a slide, a
   workflow rule, an inbox or a PDD template. On desktop it shows on row hover.
2. `POST /creatives/:id/pdd_start` (`Creatives::PddStartsController`,
   `Pdd::Starter`) requires write access to the placement and its origin. It:
   - changes the origin's type to `deck` through the ordinary type transition,
     under the origin row lock;
   - posts the system notice "Set up the PDD template and workflow rules. You
     can start the review." in the deck's main topic;
   - posts, as the user, an instruction asking the agent to write the deck from
     the creative's current description, following the PDD template. Ordinary
     routing then starts the agent.
3. The chat opens. The agent creates one child per slide. Untyped creatives
   created under a deck, or under a slide inside a deck, become `slide`
   automatically (`Creative::Deckable`). An explicit type, a linked creative
   and a slide outside any deck keep their type.
4. People review each slide in its own chat. A slide's progress is its approval
   state (0 = in review, 1 = approved), so the deck's progress is its approval
   rate. The template tells the agent to reset an approved slide to 0 when it
   edits it; nothing enforces this in code yet.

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

Because the guide is held in ordinary child creatives, workflow-rule children
(`data.kind = workflow_rule`) can be added to the same template later. The
template is then not a rule-only container, so its guide still reaches
prompts, while the rules themselves stay configuration that only
`Workflow::Resolver` reads (see [workflow rules](../workflow_rule_editor.md)).

An archived template is replaced by a new one on next use. The type is
protected (`:both`), so the selector cannot create or dissolve templates.

## System Creative Context

When a creative becomes a deck, through **PDD** or a type change, the acting
human user's template (the owner's, when an agent or no one is acting) is added
to the deck's `data["system_context_ids"]`. Adding it is idempotent, and later
edits of an existing deck do not add it again.

System contexts are part of the normal context model (`Creative::Contextual`):

- `effective_context_ids` and `ordered_context_ids` include them, and the
  subtree inherits them like ordinary contexts. AI prompts
  (`AiAgent::MessageBuilder`) and the workflow resolver read them through
  `ordered_context_ids`. Neither path, nor any agent system prompt, changed.
- They are always listed first, outermost ancestor first, before the contexts
  users arrange. They are order-locked.
- `update_context_settings` ignores them in `context_ids` and `context_order`,
  so they cannot be removed or reordered. They can be turned off through
  `disabled_context_ids` like any other context.
- `system_context_ids` is a reserved metadata key, so metadata edits keep it.
- Automation badges, the `child_added` trigger and workflow rule anchors treat
  them as contexts the deck links itself (`linked_context_ids`).

The chat context bar shows them first with a **System** badge, without a
remove button, and they cannot be dragged or used as drop targets. The on/off
toggle works as before.

## Session-backed agents

Agents with persistent sessions receive only the new turn unless
`MessageBuilder#build` reports `context_changed`. That check compares the
agent's last reply in the topic with `updated_at` of every injected creative,
their subtrees, and the ancestors of the chat's creative. Registering a system
context, or turning one off, saves the deck or the slide, which is the chat's
creative or one of its ancestors. Editing the template touches an injected
creative. Each case therefore sends the full context again; see
`message_builder_system_context_test.rb`.
