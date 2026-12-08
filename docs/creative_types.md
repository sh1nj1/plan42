# Creative types

The inline editor's footer offers General, Workflow rule and an explicit custom-type
addition. It shares the searchable popup with the agent model picker. Search text
is not submitted: selecting an option or choosing Add stages a type alongside the
body for the existing autosave/close save. Escape or Tab dismisses an uncommitted
search. Closing the editor flushes edits, as before; it is not a discard action.
The Cancel type change button restores the last acknowledged type without
discarding body edits. Cancel omits a reverted type from pending saves so an empty
new row is not created; independent body edits still save. If a request is already
in flight, the restored type remains pending for a follow-up save. Failed saves
retain both inputs for correction and retry.

Once a type change to Workflow rule is saved, the rule settings panel appears
below the rich text (see [Workflow rules](workflow_rule_editor.md)).

## Storage and authorization

`creative[creative_type]` is a dedicated virtual attribute on create/update;
`data.kind` remains protected from generic metadata writes. General is the empty
string and removes the kind key. Strings are normalized with Unicode NFKC,
leading/trailing whitespace removal, whitespace collapse, and lowercasing. The
canonical value must be at most 64 characters without control characters. Custom
values are classifications only. Canonically equal values are the same type; no
separate global registry is created. Existing custom values remain visible when
reopening their creative. Arbitrary JSON and null are rejected.

Type updates require write access to the actual placement and origin. Turning a
creative into a workflow rule additionally requires admin permission on it and on
its parent, matching rule management. Body, type, metadata and context requests lock and reload the origin before changing JSON data;
a rejected request rolls back linked placement changes as well. Archived and
externally managed creatives cannot change type. For linked updates, both the
requested placement and its effective origin must be unarchived; an unchanged type
remains a no-op.

## Known discriminators and reserved transitions

The source inventory across all engines identifies these Creative `data.kind`
values (as of the base commit e00fe7a5f):

| Value | Used by | Transition policy |
| --- | --- | --- |
| absent | Ordinary creative | General selection |
| `inbox` | `Creative.inbox_for`, `inbox?`, inbox scope and system topics | No entry or exit through the selector |
| `workflow_rule` | `Workflow::Rule`, `Workflow::Resolver`, rule update endpoint | One-way: admins may convert a childless, unlinked creative without trigger settings under an active ordinary document (not the root, an inbox or a rule); never converted back |
| `deck` | PPT Driven Development deck ([PDD](features/pdd.md)); becoming one links the user's PDD template as a system context | Free (`:none`); 📽️ icon; counts toward progress |
| `slide` | A creative under a deck; untyped creatives created under a deck or one of its slides get it automatically; its progress is its approval, and editing an approved slide resets it to 0 | Free (`:none`); 🖼️ icon; counts toward progress |
| `pdd_template` | The per-user PDD agent guide (`Pdd::Template`), with its approval and sync workflow rules | No entry or exit through the selector (`:both`); 📘 icon; not counted toward progress; used as prompt context |

The type selector lists General, Workflow rule, Deck and Slide.

`workflow` is no longer a system type. Former workflow creatives were migrated to
plain documents; the value is an ordinary free-form classification.

Topic `system_kind` and message/drag payload `kind` are separate discriminators.
Existing system types permit unchanged body edits. Generic metadata protections remain.

Any actual type change is refused if a `workflow_rule` metadata key exists (even
empty/invalid). This prevents activating dormant configuration. Documents holding
rules change type freely; their rules stay in place. No settings,
rules, execution history or receipts are deleted. Moving/removing settings is a
separate explicit action; there is no implicit cleanup or conversion operation.

Changing types/settings does not publish workflow events. Existing comment/task
publication, unmatched-rule fallback to `routing_expression`,
and terminal matched human/none/ineligible routing remain unchanged. The PR5
removal/seed plan and the existing task 21056 duration-test failure are excluded.

## Concurrent metadata writers

Read-modify-write operations must lock and reload the row **before reading** its
JSON. Locking only the final UPDATE cannot prevent an older snapshot from
replacing a newly committed type or unrelated settings.

| Writer | Serialization |
| --- | --- |
| Body/type, metadata, contexts | Effective origin row |
| Rule update | Parent row first; rule row second |
| Pause / resume / restart | Placement row holding the loop; eligibility checked after reload |
| Loop check / verify jobs | Placement row; merge only requested loop fields |
| Rule `run: until_done` start | Topic first, then child row; an active loop in the topic is left alone |
| MCP body update | Effective origin row before preparing Markdown |
| Attachment embed / removal | Effective origin row before deriving body and Markdown demotion |

Trigger loops remain placement-local. Loop starts take the topic lock before the
creative row, the same order as topic moves.

The writer audit additionally found existing serialization in human-comment loop
resumption (`creative.with_lock`) and History application (locked rows before
snapshot validation).
GitHub Markdown source updates affect externally managed, read-only creatives,
which cannot enter the type-transition path. New creative/inbox/import creation
has no pre-existing row/type to overwrite. Any future writer on an existing
mutable creative, including a body writer whose callbacks change Markdown keys,
must follow the same lock-before-read contract.
