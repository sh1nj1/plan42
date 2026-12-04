# Prompt-injection screening

`Collavre::Screening` checks the text of an agent turn before the agent
receives it, when the turn runs on behalf of someone other than the agent's
owner. A shared agent runs on its owner's machine, credentials, and workspace,
so another collaborator's message is untrusted input to that agent.

Screening is off by default. Configure the Typesafe API key and optional base
URL in **Admin Settings → Integrations → LLM API Keys**. Environment variables
`TYPESAFE_API_KEY` and `TYPESAFE_API_BASE` provide the fallback values. Enable
screening under **Admin Settings → System**. The same section controls the
flagged and blocked thresholds, whether to screen owner requests, and what
happens when screening fails. Owner request screening is off by default.

## Workflow pre_dispatch rules

Screening is the mandatory system stage of dispatch. Workflow rules on the
`pre_dispatch` event (see [Workflow rules](workflow_rule_editor.md#pre_dispatch))
run before it and can only make dispatch stricter:

- a `block` rule ends the turn and an `ask` rule pauses it for the agent
  owner's approval before screening runs; an approved turn is still screened;
- a `context` rule's content is appended to the turn and screened with it, so
  rule-supplied text cannot bypass screening;
- no rule can skip, weaken or replace screening. Turning screening on or off,
  and its thresholds and error policy, are set only in **Admin Settings**; the
  rule panel does not show them.

## Which turns are screened

`Screening::Scope` screens a turn that carries text from anyone other than the
agent's owner. It checks both the turn's principal
(`AiAgent::WorkspaceAuthentication#workspace_user`, carried through A2A
chains) and the authors of the comments the turn carries: the anchor, the
merged comments and a workflow source message. The principal alone is not
enough: a cron or A2A comment can arrive with the owner as fallback principal
while another person's agent wrote it.

| Case | Result |
|---|---|
| Principal is another person | Screened |
| Carried but unverifiable principal (`workspace_user_id: nil`) | Screened |
| An author other than the owner, the agent, or the owner's other agents | Screened |
| Owner principal and trusted authors, or a system turn with neither | Skipped unless owner request screening is enabled |

## Who screens

`Screening::ScreenerResolver` always starts from the system screener (Typesafe
Jev with the deployment key). A judge-capable agent shared on the turn's
creative, or an ancestor, with feedback or higher can customize this:

- owned by the protected agent's owner: replaces the system screener;
- owned by anyone else: screens alongside it, and the stricter verdict wins.

A creative admin can share their own judge, so a judge owned by someone else
can only make screening stricter. The question and the policy are server
constants (`Screening::QUESTIONS`, `POLICY_VERSION`). A judge chooses only the
model.

## Verdicts

The screener answers a probability. `screening_threshold` (default 0.5) flags
and `screening_block_threshold` (default 0.9) blocks. A screener that fails,
times out, or answers malformed output yields `error`, never `passed`.
Severity is `blocked > error > flagged > passed`: a definite block by one
screener is not overridden by the owner's approval of another screener's error.

| Verdict | Delivery |
|---|---|
| passed | Delivered |
| flagged | Paused for the agent owner's approval |
| error | Follows the error policy; by default paused for the agent owner's approval |
| blocked | The task fails and the sender receives a notice |

A notice that cannot be posted is logged; the turn still ends as blocked.

### Error policy

`screening_error_policy` decides what an `error` verdict does:

| Policy | Delivery |
|---|---|
| `approval` (default) | Paused for the agent owner's approval |
| `pass` | Delivered without screening |
| `block` | The task fails and the sender receives a notice |

`pass` waives only the screening that went unanswered. When another screener
answered, its verdict stands: a flag still asks the owner and a block still
ends the turn. The pass is recorded as a `screening` task action with
`reason: "error_policy_pass"` next to the `error` verdict.

`pass` fails open: content reaches the agent unscreened for as long as the
screener is unavailable, and input that makes a screener fail or answer
malformed output is delivered. Use it only where availability matters more
than screening.

Each screener's verdict is recorded as a `screening` task action with the
model, policy version and a SHA-256 of the screened content. Verdicts are not
cached.

## Owner approval

A `flagged` verdict, or an `error` verdict under the `approval` error policy,
raises `ScreeningPendingError`. `AiAgent::ScreeningApprovalHandler`
pauses the task with `pending_tool_call.kind = "screening"` and posts an
approval-gate comment whose approver is the **agent's owner**. The creative
owner is not used: the sender may own the creative and must not approve their
own turn. An owner who cannot read the creative cannot decide, so the turn is
blocked instead of pausing until someone stops it.

When one screener errors and another flags, the approval request reports both
verdicts. A single approval covers delivery of that content.

Approving resumes the same task (`ApprovalGateResumeJob`). The approval
applies only to content with the recorded digest; changed content is
screened again. Denying fails the task and tells the sender, even if
screening was turned off while the turn waited.

## LLM turns

`AiAgentService#execute_llm_conversation` screens the resolved provider
payload (`SessionContextResolver` output) before it is recorded as delivered,
so the screened content is what is sent. That includes the trigger, merged
comments, creative context and history. The agent's own replies and the
owner's history entries (`MessageBuilder` tags history with `:author_id`) are
left out by default. Opting in to owner request screening includes the owner's
history entries. Screening covers text.

Approved delivery uses the usual tool approval policies. When RubyLLM
replays a tool-approval snapshot, it keeps any flag from a legacy turn or a
screened approval reason. A vendor adapter receiving freshly resolved
messages screens those messages even if an older snapshot exists.

An `approval_request` decision is replayed to the model as its tool result,
including the decider's reason. When a resumed turn replays a reason written
by someone other than the owner, the reason is screened. A flag flags the
turn and a block ends it. An unanswered screening follows the error policy:
it flags the turn under `approval`, is waived under `pass`, and ends the turn
under `block`. It cannot pause the
turn, because the conversation is already under way.

## Claude Channel

`AiAgentJob` screens a Claude Channel turn while it is still `running`,
before it marks the task `delegated`, so a flag or screening error can pause it for approval.
The adapter then sends exactly the screened text
(`ClaudeChannelAdapter.trigger_content`).
