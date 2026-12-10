# frozen_string_literal: true

module Collavre
  module Orchestration
    # Matcher determines which AI agents are qualified to respond to an event.
    #
    # Matching strategies (in priority order):
    # 1. Mention-based: If any user is @mentioned, route exclusively to the
    #    mentioned users
    #    - Every mentioned AI agent responds, in mention order
    #    - If only humans are mentioned → no AI agents respond
    # 2. Workflow rules: Optional first-match routing for the creative subtree
    # 3. Primary-agent assignment: If no workflow matches, use the topic's
    #    primary_agent (see #match_by_primary_agent)
    # 4. Agent defaults: Evaluate routing_expression and live channel presence
    #
    # Eligibility checks:
    # - All agents need feedback permission on the creative to respond
    # - Agents must have current online evidence to be selected
    # - searchable only affects discoverability, not response permission
    #
    class Matcher
      include WorkflowRouting

      # Login replays must remain selected by current routing at promotion,
      # execution, and approval resumption. Ordinary waiting turns retain their
      # assignment-only contract rather than re-evaluating routing expressions.
      # Return the validated payload so execution uses the same current anchor.
      # This includes coalesced survivors that inherited replay claims.
      def self.prepare_waiting_payload(context, agent)
        return CliProxy::ReplayRouting.prepare(context, agent) if CliProxy::ReplayClaims.ids(context).any?

        context if permits_assignment?(context, agent)
      end

      def self.prepare_waiting_task!(task)
        return false unless task.agent.supports?(:chat)

        if task.trigger_event_name.in?(%w[claude_channel_approval async_approval])
          return false unless task.creative&.has_permission?(task.agent, :feedback)
        end

        context = task.trigger_event_payload
        return true unless context&.key?("topic")

        prepared = prepare_waiting_payload(context, task.agent)
        return false unless prepared

        task.update!(trigger_event_payload: prepared) unless prepared == context
        true
      end

      # The one entry point for "may this agent answer, given the topic's
      # primary-agent assignment?", taking a raw trigger payload.
      #
      # Three paths re-ask this question about a waiting task — promotion
      # (AgentOrchestrator.revalidate_waiting_task!), the resumed AiAgentJob, and
      # approval resumption through it — and each one cancels the task on a
      # "no". They must ask the same question, because a direct @mention
      # outranks the assignment and coalescing moves that mention out of the
      # anchor and into "merged_comment_ids": judging the anchor alone cancels a
      # task that WAS explicitly addressed, and discards every comment it had
      # absorbed along with it. The mention still reaches the agent
      # (MergedTriggerComments folds it into the trigger), so it still counts.
      def self.permits_assignment?(context, agent)
        # Durable workflow admissions outrank topic pins; execution safety is
        # independently checked by TaskAdmission and FixedAnchor. A bare ID is insufficient.
        return true if Workflow::DispatchIdentity.valid?(context, agent.id)

        return true if new(SystemEvents::ContextBuilder.new(context).build)
                       .assignment_permits?(agent)

        merged_ids = Array(context[TaskCoalescer::PAYLOAD_KEY]).compact
        return false if merged_ids.empty?

        # Scoped to the turn, through the same predicate that decides what is
        # delivered. A merged mention moved to another creative while the task
        # waited is deliberately kept out of the trigger, so it cannot also be
        # the reason the turn is permitted: that would let a non-primary agent
        # answer an ambient anchor with no in-scope mention anywhere.
        AiAgent::MergedTriggerComments.in_turn(merged_ids, context).pluck(:content).any? do |content|
          probe = context.merge("chat" => { "content" => content })
          new(SystemEvents::ContextBuilder.new(probe).build).assignment_permits?(agent)
        end
      end

      # The permission every routing path in #match is gated on, asked on its
      # own — for a caller that names its agent instead of matching one.
      # DeliveryRecord.restore! is that caller: it puts back the dispatch this
      # matcher once produced, and nothing else on its way re-asks this.
      def self.permits_creative_access?(context, agent)
        new(SystemEvents::ContextBuilder.new(context).build).has_creative_permission?(agent)
      end

      # `policy_resolver` and `records` are the dispatch's own, when a dispatch
      # builds this matcher, so the policies and records it reads are read once
      # for the whole decision rather than once per component. Positional,
      # because callers pass the context as a brace-less hash.
      def initialize(context, policy_resolver = nil, records = nil)
        @context = context
        @policy_resolver = policy_resolver
        @records = records || DispatchRecords.new
      end

      # Returns Array of User (AI agents) that are qualified to respond
      def match
        # Priority 0: Review routing (exclusive)
        review_result = match_by_review_author
        return review_result unless review_result.nil?

        # Priority 1: Mention-based routing (exclusive)
        mentioned_result = match_by_mention
        return mentioned_result unless mentioned_result.nil?

        thread_result = match_by_inline_thread_author
        return thread_result unless thread_result.nil?

        # Priority 2: Workflow rules, then topic assignment and agent defaults
        match_with_workflow
      end

      # May this agent still take the floor in this topic, given the topic's
      # CURRENT primary-agent assignment?
      #
      # #match runs when an event is dispatched, but the agent it selects can
      # reach execution much later: a :deferred decision parks a queued Task
      # until the topic's blocker finishes, and a :delayed one sleeps in the job
      # queue. Neither path re-matches — AiAgentJob#perform runs the agent the
      # decision named — so an assignment created or moved during that window
      # would be bypassed by work scheduled moments before it, and a demoted
      # agent would speak in a topic that is now exclusively someone else's.
      #
      # Mirrors #match's precedence rather than re-deriving it: review and
      # mention are exclusive routings that outrank the assignment (see
      # #match_by_primary_agent), so those dispatches stay valid. Expression
      # routing does not, so it is revalidated. Only the assignment is rechecked
      # here — re-running the whole match would also re-evaluate each
      # routing_expression against the refreshed comment, silently dropping
      # deferred work for reasons that have nothing to do with the assignment.
      def assignment_permits?(agent)
        primary_id = effective_primary_agent&.id
        return true if primary_id.nil? || primary_id == agent.id

        # A review can only ever be applied in place by the author of the quoted
        # comment; no assignment can transfer it, so the alternative to running
        # it is not "the primary answers instead" but a dead Review button.
        return true if matched_comment&.review_message? &&
          matched_comment.quoted_comment&.user_id == agent.id

        # An inline thread on an agent's message is answered by that agent.
        return true if inline_thread_author&.id == agent.id

        SystemEvents::ContextBuilder.mentioned_ids_in(@context).include?(agent.id)
      end

      # Public because #match is not the only door onto a dispatch: a restore
      # names the agent the match once produced, and this is the gate every
      # branch of #match shares. One predicate, so the two doors cannot come to
      # disagree about what "may answer this creative" means.
      def has_creative_permission?(agent)
        # All agents need feedback permission on the creative to respond
        # searchable only affects discoverability, not response permission
        creative = matched_creative
        return false unless creative && agent.supports?(:chat)

        creative.has_permission?(agent, :feedback)
      end

      private

      # Returns [author] for a routable review message, [] for an unroutable one,
      # nil when this is not a review message.
      #
      # A review message can ONLY be handled by the author of the quoted comment:
      # ReviewHandler#eligible? requires quoted_comment.user_id == agent.id, so any
      # other agent would post a stray reply instead of the in-place review update.
      # Route exclusively to that author — independent of mention or
      # routing_expression — so the Review button is reliable even when the author
      # has none (e.g. /compress summaries authored by a primary agent resolved via
      # primary_agent_id). Without this the button renders but the feedback no-ops.
      #
      # Once this IS a review message, the only safe outcomes are exclusive-route or
      # block ([]) — never nil. ResponseFinalizer keys on review_message? regardless
      # of which agent the matcher picks, so a fall-through to mention/expression
      # routing would schedule an agent that ReviewHandler#handle then bails on,
      # producing the very stray reply this routing exists to prevent.
      def match_by_review_author
        return nil unless matched_comment&.review_message?

        author = matched_comment.quoted_comment&.user
        return [] unless author&.ai_user?

        # Mirror ReviewHandler#eligible?: if the handler would reject this quote
        # (private, or from another topic/creative), no agent can handle the review.
        # Block rather than fall through, so it can't become a stray normal reply.
        return [] unless Collavre::AiAgent::ReviewHandler.eligible?(matched_comment, author)

        return [] unless routable?(author)

        [ author ]
      end

      # An unaddressed message in an inline thread goes to the agent whose
      # message the thread hangs on — asking about a block of its answer is
      # asking it. nil (fall through to normal routing) for a human's message.
      def match_by_inline_thread_author
        author = inline_thread_author
        return nil unless author && routable?(author)

        [ author ]
      end

      def inline_thread_author
        return unless matched_comment&.inline_thread?

        author = matched_comment.quoted_comment&.user
        author if author&.ai_user?
      end

      # Returns Array of agents if mention found, nil if no mention
      # When mention IS found, this is exclusive routing
      #
      # Every mentioned agent is routed to, not just the first: "@someone:
      # report / @agent: your turn" is the shape the agent system prompt asks
      # for, and reading one mention makes the exclusivity below hinge on which
      # name happened to come first — a leading human silently swallowing the
      # handoff that follows it.
      #
      # So exclusivity keys on "no AI was mentioned" rather than "the mention
      # was a human": a mention that names only people still blocks every agent,
      # and an agent named alongside them is still invited.
      def match_by_mention
        mentioned_users = mentioned_users_in_order
        return nil if mentioned_users.empty?

        # Mention found — exclusive routing
        # If no mentioned user is an AI agent, no AI agents should receive it
        agents = mentioned_users.select(&:ai_user?)
        return [] if agents.empty?

        # Permission check for mentioned AI agents, plus inbox confinement: a
        # live Claude Channel session agent must not be pulled into an ordinary
        # inbox topic, even by an explicit @mention (see #eligible_in_inbox?).
        #
        # Dropping the ineligible ones still leaves this exclusive — an empty
        # result blocks rather than falling through, so an unroutable mention
        # cannot turn into an ambient event answered by someone else entirely.
        agents.select { |agent| routable?(agent) }
      end

      # The mentioned users, in mention order — empty when nobody was mentioned
      # or no mentioned name resolves to a user (which falls through to the next
      # routing strategy, exactly as an unresolvable single mention always has).
      #
      # Ordered explicitly: `where(id:)` returns rows in whatever order the
      # planner picks, and the order agents are matched in is the order they
      # take the floor.
      def mentioned_users_in_order
        ids = SystemEvents::ContextBuilder.mentioned_ids_in(@context)
        return [] if ids.empty?

        by_id = User.where(id: ids).index_by(&:id)
        ids.filter_map { |id| by_id[id] }
      end

      def effective_primary_agent
        matched_topic&.effective_primary_agent
      end

      # Returns [primary_agent] when the topic has one, nil when it does not.
      #
      # A topic's primary agent is an exclusive assignment: it is the only agent
      # that speaks on ambient events without a matching enabled workflow. This overrides
      # each agent's own routing_expression in BOTH directions:
      #
      # - The primary speaks even with no routing_expression (or one that
      #   evaluates false), so pinning an agent is enough to talk to it.
      # - Every other agent stays silent even when its expression matches, so a
      #   project-wide roster of agents does not all pile into one task.
      #
      # Other agents are not muted, only demoted to explicit invitation: an
      # @mention or matching enabled workflow can route to them before this tier.
      #
      # Ordinary pins invalidated by capability registration are ignored.
      # Returning [] (rather than nil) when the primary is otherwise ineligible is
      # intentional — falling through to expression routing would let exactly
      # the agents this assignment excludes take the floor instead.
      def match_by_primary_agent
        agent = effective_primary_agent
        return nil unless agent

        return [] unless agent.ai_user?
        return [] unless routable?(agent)

        [ agent ]
      end

      def match_by_expression
        # A Claude Channel agent is ambiently routable only while its cable
        # subscription has a live presence row. Its routing_expression remains
        # available for an explicitly configured Liquid rule, but is never used
        # as a session-liveness flag.
        expression_agents = User.where.not(llm_vendor: nil)
                                .where.not(routing_expression: [ nil, "" ])
        agents = expression_agents.or(User.where(id: live_claude_agent_ids)).order(:id)

        agents.select do |agent|
          next false unless routable?(agent)

          agent.routing_expression.blank? || evaluate_routing_expression(agent)
        end
      end

      # A Claude Channel session agent holds inbox-wide :feedback +
      # a live presence row, so within the user's Inbox it would otherwise
      # match EVERY topic. Confine it to its own registered session topic (the
      # topic it is primary_agent on, carrying a session_id) so ordinary inbox
      # topics — Main, Content, user threads — stay identical to a normal topic
      # and are never absorbed by a live session. Only the inbox is affected: on
      # work/project creatives the agent still matches while it is live.
      def eligible_in_inbox?(agent)
        return true unless matched_creative&.inbox?
        return true unless agent.claude_channel_agent?

        matched_topic&.session_id.present? && matched_topic.primary_agent_id == agent.id
      end

      def routable?(agent)
        return false unless has_creative_permission?(agent) && eligible_in_inbox?(agent)

        live_ids = live_claude_agent_ids if agent.claude_channel_agent?
        return true if agent.agent_online?(live_claude_agent_ids: live_ids)

        Rails.logger.debug { "[Matcher] Skipping offline agent #{agent.id}" }
        false
      end

      def live_claude_agent_ids
        @live_claude_agent_ids ||= AgentSubscription.live.pluck(:agent_id)
      end

      def evaluate_routing_expression(agent)
        expression = agent.routing_expression.strip

        # Wrap in if block if not already a Liquid tag
        unless expression.start_with?("{%")
          expression = "{% if #{expression} %}true{% endif %}"
        end

        # Add agent to context for self-reference
        agent_context = @context.merge("agent" => agent.as_json(only: [ :id, :name, :email ]))

        template = Liquid::Template.parse(expression)
        result = template.render(agent_context)

        result.strip == "true"
      rescue StandardError => e
        Rails.logger.error("[Matcher] Routing error for agent #{agent.id}: #{e.message}")
        false
      end

      def matched_creative
        return @matched_creative if defined?(@matched_creative)

        creative_id = @context.dig("creative", "id") || @context.dig(:creative, :id)
        @matched_creative = creative_id && @records.find(Creative, creative_id)
      end

      def matched_topic
        return @matched_topic if defined?(@matched_topic)

        topic_id = @context.dig("topic", "id") || @context.dig(:topic, :id)
        @matched_topic = topic_id && @records.find(Topic, topic_id)
      end

      def matched_comment
        return @matched_comment if defined?(@matched_comment)

        comment_id = @context.dig("comment", "id") || @context.dig(:comment, :id)
        @matched_comment = comment_id && @records.find(Comment, comment_id)
      end
    end
  end
end
