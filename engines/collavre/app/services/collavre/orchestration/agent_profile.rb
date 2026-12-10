# frozen_string_literal: true

module Collavre
  module Orchestration
    # A compact, server-built snapshot of what an agent is for, used by AI
    # routing (the future `jev_bid` strategy) to let a judge model choose among
    # candidates. Every field is derived here from stored data and length
    # limited; no free-form comment text ever reaches it.
    #
    #   profile = AgentProfile.for(agent)
    #   profile.tier              # => :light
    #   profile.as_judge_option   # => { "id" => 7, "name" => "...", ... }
    #
    # Snapshots are cached per agent and invalidated by an agent update
    # (updated_at is in the key) or by AgentProfile.invalidate!, which Task calls
    # when one of the agent's turns finishes, so recent work shows up at the
    # next routing decision. Routing only ever reads.
    #
    # A CLI Proxy agent's snapshot also carries the machine its gateway
    # reported (OS, tools, operator labels, GPUs). A fingerprint of those facts
    # is in the cache key, so a new report shows up at the next decision too.
    class AgentProfile
      CACHE_VERSION = 3
      CACHE_TTL = 1.hour
      NAME_LIMIT = 60
      ROLE_SUMMARY_LIMIT = 300
      MAX_CATEGORIES = 8
      TOOL_STATS_WINDOW = 30.days
      RECENT_TASK_LIMIT = 5
      PATH_DEPTH_LIMIT = 4
      PATH_LIMIT = 120
      TASK_NAME_LIMIT = 80

      # A label a machine condition can never be: it is the judge's "no condition" answer.
      RESERVED_FEATURE = "none"

      Snapshot = Data.define(
        :agent_id, :name, :role_summary, :capabilities, :categories, :tool_stats, :recent_tasks, :tier, :runtime
      ) do
        # The structure fed to the judge: string keys, plain values, nothing
        # that was not built and truncated by the server.
        def as_judge_option
          machine.empty? ? base_option : base_option.merge("machine" => machine)
        end
        alias_method :to_prompt_hash, :as_judge_option

        # Every tool and operator label the agent's machine reported, by name:
        # what a judged machine condition is checked against.
        def runtime_features
          (runtime.fetch(:tools, {}).keys + runtime.fetch(:labels, []) - [ RESERVED_FEATURE ]).uniq.sort
        end

        private

        def base_option
          {
            "id" => agent_id,
            "name" => name,
            "role" => role_summary,
            "tier" => tier.to_s,
            "capabilities" => capabilities.map { |c| "#{c[:category]}(#{c[:tools]})" },
            "tool_stats" => tool_stats.to_h { |s| [ s[:category].to_s, { "calls" => s[:count], "success_rate" => s[:success_rate] } ] },
            "recent_tasks" => recent_tasks.map { |t| { "path" => t[:path], "task" => t[:name] } }
          }
        end

        def machine
          runtime.to_h do |key, value|
            [ key.to_s, key == :tools ? value.map { |name, version| "#{name} #{version}" } : value ]
          end
        end
      end

      class << self
        def for(agent)
          attributes = Rails.cache.fetch(cache_key(agent), expires_in: CACHE_TTL) { new(agent).attributes }
          Snapshot.new(**deep_freeze(attributes))
        end

        # Drop every cached snapshot of this agent. Cheap enough for a commit
        # callback: one cache write, no queries.
        def invalidate!(agent_id)
          Rails.cache.write(generation_key(agent_id), SecureRandom.hex(8))
        end

        # What the agent's machine reported, from the validated manifest only:
        # no gateway name, host or address. Empty for an agent that does not
        # run through a gateway or whose gateway has not reported.
        def runtime_facts(agent)
          gateway = agent.agent_gateway if agent.cli_proxy_agent?
          return {} unless gateway&.runtime_reported?

          runtime = gateway.runtime
          {
            os: runtime.fetch("os", {}).values_at("family", "version", "arch").compact.join(" "),
            tools: gateway.runtime_tools, labels: gateway.runtime_labels,
            gpus: gateway.runtime_gpus.map { |gpu| gpu_label(gpu) }
          }.compact_blank
        end

        private

        def gpu_label(gpu)
          vram = gpu["vramMiB"]
          [ gpu["model"], ("(#{vram} MiB VRAM)" if vram) ].compact.join(" ")
        end

        def cache_key(agent)
          generation = Rails.cache.fetch(generation_key(agent.id)) { "0" }
          [ "collavre/agent_profile", CACHE_VERSION, agent.id, agent.updated_at&.to_fs(:usec), generation,
            runtime_fingerprint(agent) ].join("/")
        end

        def runtime_fingerprint(agent)
          facts = runtime_facts(agent)
          facts.empty? ? "-" : Digest::SHA256.hexdigest(facts.to_json).first(16)
        end

        def generation_key(agent_id)
          "collavre/agent_profile/generation/#{agent_id}"
        end

        # A cache read hands back a fresh copy, so freeze what it returned.
        def deep_freeze(value)
          case value
          when Hash then value.to_h { |key, item| [ key, deep_freeze(item) ] }.freeze
          when Array then value.map { |item| deep_freeze(item) }.freeze
          else value.freeze
          end
        end
      end

      def initialize(agent)
        @agent = agent
      end

      # The uncached snapshot fields. Plain data so the cache never has to
      # marshal a class that a deploy could rename.
      def attributes
        {
          agent_id: @agent.id,
          name: @agent.name.to_s.squish.truncate(NAME_LIMIT),
          role_summary: @agent.system_prompt.to_s.squish.truncate(ROLE_SUMMARY_LIMIT),
          capabilities: capabilities,
          categories: categories,
          tool_stats: tool_stats,
          recent_tasks: recent_tasks,
          tier: LlmTier.for(@agent.llm_model),
          runtime: self.class.runtime_facts(@agent)
        }
      end

      private

      # Prompt-sized view: the MAX_CATEGORIES categories with the most tools.
      def capabilities
        top_categories(category_counts).map { |category, count| { category: category, tools: count } }
      end

      # Every category the agent has a tool in, untruncated, so eligibility
      # checks never mistake a category cut from the prompt for a missing one.
      def categories
        category_counts.keys.map(&:to_s).sort
      end

      def category_counts
        @category_counts ||= begin
          names = Array(@agent.tools).compact_blank.map(&:to_s).uniq
          categories = categorize(names)
          names.map { |name| categories[name] }.tally
        end
      end

      def tool_stats
        rows = ToolUsage.where(agent_id: @agent.id, occurred_at: TOOL_STATS_WINDOW.ago..)
                        .group(:tool_name)
                        .pluck(:tool_name, Arel.sql("COUNT(*)"), Arel.sql("SUM(CASE WHEN succeeded THEN 1 ELSE 0 END)"))
        categories = categorize(rows.map(&:first))
        totals = Hash.new { |hash, key| hash[key] = [ 0, 0 ] }
        rows.each do |name, count, succeeded|
          total = totals[categories[name]]
          total[0] += count.to_i
          total[1] += succeeded.to_i
        end
        top_categories(totals.transform_values(&:first)).map do |category, count|
          { category: category, count: count, success_rate: (totals[category][1].to_f / count).round(2) }
        end
      end

      def recent_tasks
        tasks = Task.where(agent_id: @agent.id, status: "done").order(id: :desc).limit(RECENT_TASK_LIMIT)
                    .includes(:creative).to_a
        tasks.map { |task| { path: creative_path(task.creative), name: task.name.to_s.squish.truncate(TASK_NAME_LIMIT) } }
      end

      # Root-first breadcrumb of creative titles, each already a plain-text
      # label capped by Creative#creative_snippet. Only the nearest levels are
      # kept: they say what the work was, the roots mostly say whose it was.
      def creative_path(creative)
        return "" unless creative

        chain = creative.self_and_ancestors.to_a.reverse.select { |node| Kollavy::AccessScope.allowed?(node, @agent) }
        Creatives::OriginChainPreloader.preload(chain)
        chain.last(PATH_DEPTH_LIMIT).map(&:creative_snippet).join(" > ").truncate(PATH_LIMIT)
      end

      # Collavre's own tools group by name prefix; anything else the agent can
      # call is a user-defined (custom) tool when one is registered under that
      # name, and uncategorized otherwise (e.g. CLI-native tools in tool_usages).
      def categorize(names)
        system, other = names.partition { |name| system_tool_names.include?(name) }
        custom = other.empty? ? Set.new : McpTool.where(name: other).pluck(:name).to_set
        names.index_with do |name|
          next McpToolCategories.key_for(name) if system.include?(name)

          custom.include?(name) ? McpToolCategories::CUSTOM : McpToolCategories::OTHER
        end
      end

      def system_tool_names
        @system_tool_names ||= McpToolRegistry.system_names
      end

      def top_categories(counts)
        counts.sort_by { |category, count| [ -count, category.to_s ] }.first(MAX_CATEGORIES)
      end
    end
  end
end
