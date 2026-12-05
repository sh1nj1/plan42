# frozen_string_literal: true

module Collavre
  # The single access point for repeat-loop state (`/keep`, the keep MCP tool,
  # rule `run: until_done`, and Drop Trigger loops started before it became a
  # child_added rule). Nothing outside this module touches the storage.
  #
  # == Storage
  #
  # Each loop is a LoopRun row keyed by its topic: a topic has at most one
  # live run, and several topics of one creative loop independently. The row
  # carries the loop config Hash plus the loop-scoped sidecars (queued keep
  # dispatch reservations and the reconcile recovery marker). Clearing or
  # superseding a run archives the row, which keeps the topic's keep
  # generations monotonic.
  #
  # == Contract
  #
  # * Per-loop readers and writers take the loop's topic (+topic:+, a Topic or
  #   a topic id). A nil topic has no loop. Creative-level displays use
  #   #primary, the creative's most relevant live run.
  # * Readers return the string-keyed config Hash built by TriggerLoopConfig
  #   (state, current_iteration, max_iterations, cooldown_seconds, source,
  #   generation, control_version, trigger_topic_id, start_comment_id,
  #   current_comment_id, agent_id, goal, ...) or nil, freshly read from the
  #   database. Persist changes through #update!, #replace!, #start_keep! ...
  # * Writers never lock. Callers keep the established Topic -> Creative order:
  #   Comments::TopicMutation (topic row) first, then #with_lock (creative row).
  module LoopState
    ACTIVE_STATES = %w[running pending_verification].freeze
    DEFAULT_MAX_ITERATIONS = 10
    DEFAULT_COOLDOWN_SECONDS = 10
    # Queued keep dispatches of the current turn (see Orchestration::KeepQueuedDispatches).
    QUEUED_DISPATCHES = "keep_queued_dispatches"
    # Orphaned-turn evidence kept by KeepLoopReconcileJob.
    RECOVERY = "keep_loop_recovery"
    SIDECARS = { QUEUED_DISPATCHES => :queued_dispatches, RECOVERY => :recovery }.freeze

    module_function

    # --- Reads -------------------------------------------------------------

    def read(creative, topic:)
      creative && fetch(creative.id, topic: topic)
    end

    # Fresh read by creative id.
    def fetch(creative_id, topic:)
      run_for(creative_id, topic)&.config
    end

    def snapshot(creative, topic:)
      read(creative, topic: topic)
    end

    def state(creative, topic:)
      read(creative, topic: topic)&.dig("state")
    end

    def running?(creative, topic:)
      state(creative, topic: topic) == "running"
    end

    # Running or awaiting verification: the loop owns its slot.
    def active?(creative, topic:)
      ACTIVE_STATES.include?(state(creative, topic: topic))
    end

    def keep?(creative, topic:)
      read(creative, topic: topic)&.dig("source") == "keep"
    end

    def rule?(creative, topic:)
      read(creative, topic: topic)&.dig("source") == "rule"
    end

    # +payload+ for a loop continuation: a rule loop keeps the human
    # principal it started for (Workflow::Invocation#loop_principal), even
    # when that is nil, rather than its author's (the creative owner's).
    def continuation_payload(payload, config)
      return payload unless config&.key?("workspace_user_id")

      payload.merge(workspace_user_id: config["workspace_user_id"])
    end

    def current_comment_id(creative, topic:)
      read(creative, topic: topic)&.dig("current_comment_id")
    end

    def agent_id(creative, topic:)
      read(creative, topic: topic)&.dig("agent_id")
    end

    def goal(creative, topic:)
      read(creative, topic: topic)&.dig("goal")
    end

    # Last write to the loop (its activity clock), nil without a loop.
    def updated_at(creative, topic:)
      creative && run_for(creative.id, topic)&.updated_at
    end

    # The creative's most relevant live loop for creative-level displays: an
    # active one first, then the most recently updated.
    def primary(creative)
      primary_run(creative)&.config
    end

    # The topic of #primary.
    def primary_topic_id(creative)
      primary_run(creative)&.topic_id
    end

    # Last write to #primary.
    def primary_updated_at(creative)
      primary_run(creative)&.updated_at
    end

    # The keep identity of a comment: its loop generation when it is the
    # keep loop's current turn, otherwise nil.
    def keep_turn_generation(config, comment_id)
      return unless config && config["source"] == "keep" && config["current_comment_id"] == comment_id

      config["generation"] || 0
    end

    # A rule loop's comment turn: the comment is the running rule loop's
    # current turn. A queued turn runs only while this still holds, so Stop
    # or a later turn fences it.
    def rule_turn?(config, comment_id)
      config.present? && config["source"] == "rule" && config["state"] == "running" &&
        config["current_comment_id"] == comment_id
    end

    def iteration(config)
      config&.dig("current_iteration") || 0
    end

    def max_iterations(config)
      config&.dig("max_iterations") || DEFAULT_MAX_ITERATIONS
    end

    def cooldown_seconds(config)
      (config&.dig("cooldown_seconds") || DEFAULT_COOLDOWN_SECONDS).to_i
    end

    # True when a loop of the topic's creative runs in this topic.
    def bound_to_topic?(topic)
      LoopRun.live.exists?(topic_id: topic.id, creative_id: topic.creative_id)
    end

    # Yields (creative, topic_id) for every live keep loop (any state).
    # Keep and rule loops, the loops that continue with a saved agent.
    def each_keep_loop
      LoopRun.live.where(source: %w[keep rule]).includes(:creative).find_each do |run|
        yield run.creative, run.topic_id
      end
    end

    def sidecar(creative, key, topic:)
      creative && run_for(creative.id, topic)&.public_send(SIDECARS.fetch(key))
    end

    # --- Locking -----------------------------------------------------------

    # Row lock guarding loop state. Acquire after the topic lock.
    def with_lock(creative, topic:, &block)
      creative.with_lock(&block)
    end

    # --- Writes (caller holds #with_lock) -----------------------------------

    def build(topic, **options)
      TriggerLoopConfig.build(topic_id(topic), **options)
    end

    # Starts a keep loop under a fresh generation, superseding the topic's
    # previous loop.
    def start_keep!(creative, topic:, **options)
      id = required_topic_id(topic)
      LoopRun.live.where(topic_id: id).find_each(&:archive!)
      config = build(id, source: "keep", generation: next_generation_value(id), **options)
      LoopRun.create!(topic_id: id, creative_id: creative.id, config: config).config
    end

    # Whether an active loop (running or awaiting verification) owns the topic.
    def active_in?(topic)
      id = topic_id(topic)
      id.present? && LoopRun.live.where(topic_id: id, state: ACTIVE_STATES).exists?
    end

    # Starts a rule `run: until_done` loop. An active loop already owning the
    # topic is left alone (returns nil); an inactive one is superseded.
    def start_rule!(creative, topic:, **options)
      id = required_topic_id(topic)
      return if active_in?(id)

      LoopRun.live.where(topic_id: id).find_each(&:archive!)
      LoopRun.create!(topic_id: id, creative_id: creative.id, config: build(id, source: "rule", **options)).config
    end

    # Yields (config, run) on a copy of the topic's loop config and persists
    # it. Without a loop it is a no-op returning nil, unless +create+ starts
    # from an empty config. Returns the written config.
    def update!(creative, topic:, create: false)
      run = run_for(creative.id, topic)
      return if run.nil? && !create

      run ||= LoopRun.new(topic_id: required_topic_id(topic), creative_id: creative.id, config: {})
      config = run.config.deep_dup
      yield config, run
      run.config = config
      run.save!
      config
    end

    def replace!(creative, config, topic:)
      update!(creative, topic: topic, create: true) { |current| current.replace(config) }
    end

    # Hands the loop back to the user. +bump_control+ supersedes in-flight
    # evaluations of the previous state.
    def await_user!(creative, topic:, bump_control: true)
      update!(creative, topic: topic) do |config|
        config["state"] = "awaiting_user"
        bump_control_version(config) if bump_control
      end
    end

    def clear!(creative, topic:)
      run_for(creative.id, topic)&.archive!
    end

    # Sets (nil removes) a sidecar of the topic's live loop.
    def write_sidecar!(creative, key, value, topic:)
      run_for(creative.id, topic)&.update!(SIDECARS.fetch(key) => value)
    end

    def bump_control_version(config)
      config["control_version"] = config.fetch("control_version", 0) + 1
    end

    # Allocates the next keep generation of +run+'s topic and drops the run's
    # previous-generation sidecars (persisted when #update! saves the run).
    # Generations never repeat within a topic: archived runs keep theirs.
    def next_generation!(run)
      run.queued_dispatches = nil
      run.recovery = nil
      [ next_generation_value(run.topic_id), run.config["generation"].to_i + 1 ].max
    end

    def topic_id(topic)
      topic.respond_to?(:id) ? topic.id : topic
    end

    # --- Internals ---------------------------------------------------------

    def run_for(creative_id, topic)
      id = topic_id(topic)
      return unless creative_id && id

      LoopRun.live.find_by(topic_id: id, creative_id: creative_id)
    end

    def primary_run(creative)
      return unless creative&.id

      LoopRun.live.where(creative_id: creative.id)
             .order(Arel.sql(active_first_sql), updated_at: :desc, id: :desc).first
    end

    def required_topic_id(topic)
      topic_id(topic) || raise(ArgumentError, "a loop needs a topic")
    end

    def next_generation_value(topic_id)
      LoopRun.where(topic_id: topic_id).maximum(:generation).to_i + 1
    end

    def active_first_sql
      states = ACTIVE_STATES.map { |state| LoopRun.connection.quote(state) }.join(", ")
      "CASE WHEN state IN (#{states}) THEN 0 ELSE 1 END"
    end
  end
end
