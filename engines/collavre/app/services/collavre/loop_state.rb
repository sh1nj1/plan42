# frozen_string_literal: true

module Collavre
  # The single access point for repeat-loop state (`/keep`, the keep MCP tool
  # and Drop Trigger). Nothing outside this module touches the storage.
  #
  # == Storage seam
  #
  # Today the state is one Hash per creative at
  # <tt>creative.data["trigger"]["loop"]</tt>, plus loop-scoped sidecar entries
  # beside it in <tt>creative.data["trigger"]</tt>: the keep generation
  # counter, queued keep dispatch reservations and the reconcile recovery
  # marker. The planned storage is a per-topic +collavre_loop_runs+ table
  # (topic_id, creative_id, source keep|rule, rule_id, agent_id, state,
  # iteration, max, cooldown, generation, current_comment_id, goal) with at
  # most one active run per topic. To make that switch internal to this
  # module, every reader and writer already accepts the topic (+topic:+, a
  # Topic, a topic id or nil) even though the per-creative storage ignores it.
  #
  # == Contract
  #
  # * Readers return the string-keyed config Hash built by TriggerLoopConfig
  #   (state, current_iteration, max_iterations, cooldown_seconds, source,
  #   generation, control_version, trigger_topic_id, start_comment_id,
  #   current_comment_id, agent_id, goal, ...) or nil. Treat it as read-only:
  #   persist through #update!, #replace!, #start_keep!, #clear! ...
  # * Writers never lock. Callers keep the established Topic -> Creative order:
  #   Comments::TopicMutation (topic row) first, then #with_lock (creative row).
  # * "stage_*" writers change the in-memory record only; the caller saves.
  module LoopState
    TRIGGER = "trigger"
    LOOP = "loop"
    ACTIVE_STATES = %w[running pending_verification].freeze
    DEFAULT_MAX_ITERATIONS = 10
    DEFAULT_COOLDOWN_SECONDS = 10
    # Monotonic keep generation counter; it outlives loop deletion.
    GENERATION_COUNTER = "keep_generation"
    # Queued keep dispatches of the current turn (see Orchestration::KeepQueuedDispatches).
    QUEUED_DISPATCHES = "keep_queued_dispatches"
    # Orphaned-turn evidence kept by KeepLoopReconcileJob.
    RECOVERY = "keep_loop_recovery"

    module_function

    # --- Reads -------------------------------------------------------------

    def read(creative, topic: nil)
      from_data(creative&.data, topic: topic)
    end

    # Read from a raw creative data Hash (e.g. a lock-free `pick(:data)`).
    def from_data(data, topic: nil)
      data&.dig(TRIGGER, LOOP)
    end

    # Lock-free fresh read that bypasses any in-memory creative.
    def fetch(creative_id, topic: nil)
      from_data(Creative.where(id: creative_id).pick(:data), topic: topic)
    end

    def snapshot(creative, topic: nil)
      read(creative, topic: topic)&.deep_dup
    end

    def state(creative, topic: nil)
      read(creative, topic: topic)&.dig("state")
    end

    def running?(creative, topic: nil)
      state(creative, topic: topic) == "running"
    end

    # Running or awaiting verification: the loop owns its slot.
    def active?(creative, topic: nil)
      ACTIVE_STATES.include?(state(creative, topic: topic))
    end

    def keep?(creative, topic: nil)
      read(creative, topic: topic)&.dig("source") == "keep"
    end

    def current_comment_id(creative, topic: nil)
      read(creative, topic: topic)&.dig("current_comment_id")
    end

    def agent_id(creative, topic: nil)
      read(creative, topic: topic)&.dig("agent_id")
    end

    def goal(creative, topic: nil)
      read(creative, topic: topic)&.dig("goal")
    end

    # The keep identity of a comment: its loop generation when it is the
    # keep loop's current turn, otherwise nil.
    def keep_turn_generation(config, comment_id)
      return unless config && config["source"] == "keep" && config["current_comment_id"] == comment_id

      config["generation"] || 0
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

    # True when the topic is the conversation a loop on its creative runs in.
    def bound_to_topic?(topic)
      fetch(topic.creative_id, topic: topic)&.dig("trigger_topic_id").to_i == topic.id
    end

    # Creatives holding keep loop state (any state).
    def keep_creatives
      Creative.where("data -> 'trigger' -> 'loop' ->> 'source' = ?", "keep")
    end

    def sidecar(creative, key, topic: nil)
      creative&.data&.dig(TRIGGER, key)
    end

    # --- Locking -----------------------------------------------------------

    # Row lock guarding loop state. Acquire after the topic lock.
    def with_lock(creative, topic: nil, &block)
      creative.with_lock(&block)
    end

    # --- Writes (caller holds #with_lock) -----------------------------------

    def build(topic, **options)
      TriggerLoopConfig.build(topic_id(topic), **options)
    end

    # Starts a keep loop under a fresh generation.
    def start_keep!(creative, topic:, **options)
      data = (creative.data || {}).deep_dup
      data[TRIGGER] ||= {}
      generation = next_generation!(data)
      data[TRIGGER][LOOP] = build(topic, source: "keep", generation: generation, **options)
      creative.update!(data: data)
      data[TRIGGER][LOOP]
    end

    # Drop Trigger vs keep coexistence. An active keep loop owns the slot and
    # is preserved; an inactive keep loop is replaced by a fresh drop loop; an
    # initialized drop loop is left alone. Returns :preserved_keep,
    # :kept, :replaced_keep or :started.
    def start_drop_trigger!(creative, topic:)
      data = creative.data || {}
      trigger = data[TRIGGER] || {}
      existing = trigger[LOOP]
      keep = existing && existing["source"] == "keep"
      return :preserved_keep if keep && ACTIVE_STATES.include?(existing["state"])
      return :kept if existing.present? && !keep

      trigger[LOOP] = build(topic)
      data[TRIGGER] = trigger
      creative.update!(data: data)
      keep ? :replaced_keep : :started
    end

    # Yields (config, data) on a copy of the creative data and persists both.
    # Without a loop it is a no-op returning nil, unless +create+ starts from
    # an empty config. Returns the written config.
    def update!(creative, topic: nil, create: false)
      data = (creative.data || {}).deep_dup
      config = from_data(data)
      return if config.nil? && !create

      config ||= {}
      yield config, data
      (data[TRIGGER] ||= {})[LOOP] = config
      creative.update!(data: data)
      config
    end

    def replace!(creative, config, topic: nil)
      update!(creative, topic: topic, create: true) { |current| current.replace(config) }
    end

    # Hands the loop back to the user. +bump_control+ supersedes in-flight
    # evaluations of the previous state.
    def await_user!(creative, topic: nil, bump_control: true)
      update!(creative, topic: topic) do |config|
        config["state"] = "awaiting_user"
        bump_control_version(config) if bump_control
      end
    end

    def clear!(creative, topic: nil)
      data = (creative.data || {}).deep_dup
      data[TRIGGER]&.delete(LOOP)
      creative.update!(data: data)
    end

    def write_sidecar!(creative, key, value, topic: nil)
      data = (creative.data || {}).deep_dup
      trigger = data[TRIGGER] || {}
      value.nil? ? trigger.delete(key) : trigger[key] = value
      data[TRIGGER] = trigger
      creative.update!(data: data)
    end

    # In-memory only: the caller saves the creative.
    def stage(creative, config, topic: nil)
      (creative.data[TRIGGER] ||= {})[LOOP] = config
    end

    # In-memory only: the caller saves the creative. nil removes the entry.
    def stage_sidecar(creative, key, value, topic: nil)
      if value.nil?
        creative.data[TRIGGER]&.delete(key)
      else
        (creative.data[TRIGGER] ||= {})[key] = value
      end
    end

    def bump_control_version(config)
      config["control_version"] = config.fetch("control_version", 0) + 1
    end

    # The counter outlives loop deletion, preventing identity reuse. Invoke
    # inside the same creative transaction that starts or controls the loop.
    # Mutates +data+ (the creative data being written) and drops the
    # previous generation's sidecars.
    def next_generation!(data)
      trigger = data[TRIGGER] ||= {}
      value = [ trigger.fetch(GENERATION_COUNTER, 0).to_i, trigger.dig(LOOP, "generation").to_i ].max + 1
      trigger[GENERATION_COUNTER] = value
      trigger.delete(QUEUED_DISPATCHES)
      trigger.delete(RECOVERY)
      value
    end

    def topic_id(topic)
      topic.respond_to?(:id) ? topic.id : topic
    end
  end
end
