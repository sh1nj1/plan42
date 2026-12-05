# Offline and worker restart recovery

Interrupted work uses the same Task and the common suspension/resumption path.
The server never posts a new user request to restart an interrupted turn.

## Channel presence

`CancelOfflineDelegatedTasksJob` retains its name for already-persisted jobs,
but suspends work with `agent_offline` after the 30-second reconnect grace.
The presence check and suspension hold the agent row lock shared by subscribe
and unsubscribe. A reconnect either prevents suspension or observes it and
enqueues `ResumeSuspendedTasksJob` after its presence transaction commits.
Each task carries a `trigger_event_payload.offline_grace_until` deadline: reconnect clears the old
deadline and a new disconnect records a fresh one. Old queued cleanup jobs
therefore cannot shorten a later disconnect's grace period. Legacy queued
cleanup jobs without a deadline establish one before suspending.
Session topics require their original session; a live sibling may service
shared topics but cannot take over a disconnected private session topic.

`OfflineTaskSweepJob` runs every minute to cover ActionCable crashes that never
call unsubscribe. It schedules the same full grace period rather than
immediately suspending a turn during a transient disconnect. Endpoint and
gateway probes enqueue recovery for online agents that have suspended work.
Every positive probe can retry this trigger, so enqueue failure does not
require a second offline-to-online transition.

## Gateway restart during a turn

When the agent gateway interrupts an in-flight request, Collavre finalizes the
stream so far and suspends the same task with reason `gateway_restart`. A
positive gateway health probe can trigger resumption. The recurring sweep also
retries after the suspension delay. The resumed attempt receives context about
the partial response and completed actions.

## Solid Queue ownership

The implementation relies on the Solid Queue behavior described below. See
[Gemfile.lock](../Gemfile.lock) for the installed version.

- Workers claim jobs in `solid_queue_claimed_executions`, linked to a process.
- Process heartbeats default to 60 seconds. The alive threshold defaults to
  five minutes. The supervisor prunes expired processes and records
  `ProcessPrunedError` on their jobs; a known terminated worker produces
  `ProcessExitError`, orphaned claims produce `ProcessMissingError`, and an
  async worker thread exit produces `ThreadTerminatedError`.
- `SolidQueueWorkerWatchdogJob` (every minute, `default` queue) handles a
  worker whose poll loop wedges while its heartbeat thread keeps it registered,
  so the supervisor never replaces it (observed on the `ai_agents` worker after
  a Postgres restart). If a non-paused queue holds a ready execution older than
  three minutes, every same-host worker serving that queue with a fresh
  heartbeat, spare pool capacity and an age above the threshold receives
  `SIGKILL`. The supervisor forks a replacement and records `ProcessExitError`
  on the killed worker's claims, which the recovery below then resumes.
- The application records the Active Job ID in the task's
  `trigger_event_payload.execution_job_id` when execution starts.
- `RecoverInterruptedTasksJob` recovers `running` tasks and explicitly
  tracked pre-broadcast `delegated` channel tasks with
  a matching failed `Collavre::AiAgentJob` and one of those process
  failures. A surviving claim, missing owner metadata, missing job, ready job,
  or ordinary application error does not authorize recovery.
- Successful recovery records a permanent `RetiredTaskExecution` tombstone
  in the primary database, in the same transaction as suspension (or
  escalation), and discards the original failed queue job. The primary and
  queue databases commit separately in production and desktop: if the queue
  commit is lost, the primary tombstone still prevents execution of the old
  job after the suspended-task sweep resumes its replacement. Tombstones are
  indexed by Active Job ID, survive Task deletion, and must not be pruned while
  serialized jobs can still be replayed. Individual and bulk retries discard
  tombstoned queue jobs; the common `AiAgentJob` entry guard also rejects direct
  execution of their saved arguments.
  Solid Queue's manual
  retry uses the same failure lock: if retry wins, recovery leaves that job
  alone. Both individual and bulk manual retry reclaim the matching task
  under the failure lock before dispatch: running and current-generation
  pending handoffs become pending, preserving the job ID and retiring the old
  generation. Dispatch-form retries reuse that same task. Started/completed
  handoffs are not reclaimed. If recovery wins, the old failure is no longer
  retryable. Escalation
  at the resume limit also retires the old job.

- A forced shutdown can also *release* a claim instead of failing it: when the
  supervisor's shutdown timeout is exceeded during a deploy it terminates the
  workers and returns their claimed jobs to the ready queue, so the same
  `AiAgentJob` runs again on the new worker with no failed execution left
  behind. `AiAgentJob` therefore checks at entry
  (`Orchestration::RedeliveredExecution`) whether a non-pending task already
  carries its job ID. A `running` task (or a `delegated` one whose handoff is
  still `pending`) is an attempt whose owner is gone: it is suspended with
  `server_restart`, the job ID is tombstoned and the task resumed, exactly as
  above. A task that already settled, or a delegated turn whose handoff
  started, is left alone and the re-run dispatches nothing. Pending (reclaimed
  by queue retry) and failed tasks keep the queue-retry rules.
  Recovery also retires the attempt's execution generation in the same lock,
  so a still-unwinding earlier thread finds itself superseded: its error path
  (`fail_turn!`) is locked and fenced like its other writes and neither marks
  the recovered turn `failed` nor records a failed execution for the job.
  Its `ensure` (`settle_attempt!`) likewise checks the fence and releases the
  agent slot under that task lock. The slot is keyed by task ID, so a release
  decided on an unlocked read could erase the reservation the resumed attempt
  just made; locked, the release either lands before the attempt is retired
  or is skipped as superseded.
  A re-run that finds its turn already ended (`done`/`failed`/`cancelled`/
  `escalated`) releases the agent slot and drains the topic queue: Stop may
  have cancelled it after the claim was released and before this run claimed
  it, in which case Stop saw this run as the live owner and left the drain to
  it.
- Stopping a `running` task from the UI drains its topic queue and releases
  the agent slot when `Orchestration::ExecutionOwner` finds no live owner for
  the recorded job (no claim, or a claim whose process heartbeat expired).
  With a live owner the worker's own `ensure` drains, as before. A task
  without recorded ownership, or whose job id has no `SolidQueue::Job` row, is
  treated as owned: `ApprovalGateResumeJob`, `InlineAgentReplayJob` and
  `Workflow::Materialization` run `AiAgentJob.perform_now` inside their own
  queued job, so that id never reaches the queue while its worker is alive.

Worker startup schedules recovery. The real `on_worker_stop` hook schedules
another sweep after the drain timeout. It does not install a signal handler:
Solid Queue retains control of TERM and forced termination. For AI workers,
the stop hook shuts down the execution pool and waits for it to drain before
process deregistration. The supervisor still applies its normal shutdown
timeout and forced exit. This prevents deregistration from returning a
still-executing job to the ready queue. A forced exit instead leaves ownership
evidence for recovery. Stop hooks run **before** the normal worker drain, so
suspending and immediately resuming there would race the provider call.

The recurring recovery sweep runs every minute. Known process exits can
recover on the next sweep. Unobserved machine loss waits for Solid Queue's
heartbeat failure detection; stale heartbeat alone is not treated as an
application authorization to steal work. Channel turns still in `running`
are recovered when their recorded worker has a confirmed process failure;
they have not reached delegation or broadcast. The delegation transition
atomically records `channel_handoff` as `pending` for the current execution
generation. The adapter persists `started` before its first broadcast and
`completed` after both broadcasts. A delegated turn is recoverable only when
its failed owner and current generation match a `pending` handoff; recovery
rechecks this under the task lock. Legacy delegated turns and `started` or
`completed` handoffs remain the responsibility of the presence policy.
A crash after `started` has uncertain delivery, even if the first broadcast
has not returned, so restart recovery never automatically replays it.
An unsupervised worker waits for its AI pool to finish; deployments should use
the configured supervisor to retain a bounded graceful shutdown.
Tasks started before execution ownership was recorded retain the existing
stuck-task fallback; boot does not guess which process owned them.
