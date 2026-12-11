# frozen_string_literal: true

module Collavre
  module AiAgent
    # Builds the message array for AI agent conversations.
    #
    # Extracts creative context, chat history, and the trigger comment
    # into the format expected by AiClient.
    class MessageBuilder
      DEFAULT_CREATIVE_CONTEXT_SIZE = 100_000
      DEFAULT_CONTEXT_CREATIVES_TOTAL_SIZE = 50_000

      # merged_trigger: the coalesced comments to render, when the caller
      # already read them (the snapshot the pre_dispatch rules judged).
      def initialize(agent:, context:, original_comment: nil, task: nil, workflow_contexts: [], merged_trigger: nil)
        @merged_trigger = merged_trigger
        @task = task
        @workflow_contexts = workflow_contexts
        @agent = agent
        @context = context
        @original_comment = original_comment
      end

      def build
        messages = []
        @injected_creative_ids = Set.new

        append_creative_context(messages)
        append_context_creatives(messages)
        append_referenced_creative_contexts(messages)
        had_history = append_chat_history(messages)
        # Right before the trigger, and kept with it for session-backed agents
        # (SessionContextResolver): rules add it to this turn only.
        messages << WorkflowContext.message(@workflow_contexts) if @workflow_contexts.any?
        append_trigger_message(messages)
        append_task_identity(messages)
        PromptBudget.enforce!(messages, @agent, history_notice: @history_notice)

        {
          messages: messages,
          # Whether the conversation has a past, not whether any of it fit: a
          # topic whose history was all omitted is not starting over, and
          # first_message tells session-backed adapters to start one.
          first_message: !had_history,
          context_changed: had_history && context_changed_since_last_reply?
        }.merge(@history_notice ? @history_notice.stats(messages) : HistoryNotice::NO_STATS)
      end

      private

      def append_task_identity(messages)
        return unless @task && @agent.cli_proxy_agent?
        return unless AgentToolPermission.allowed?("approval_request", agent: @agent)

        messages.last[:parts].unshift(text: I18n.t("collavre.approval_gate.task_context", task_id: @task.id))
      end

      def append_creative_context(messages)
        creative_id = @context.dig("creative", "id")
        return unless creative_id

        creative = Creative.find_by(id: creative_id)
        return unless creative && Kollavy::AccessScope.allowed?(creative, @agent)

        effective = creative.effective_origin(Set.new)
        topic = current_topic
        topic_info = topic ? "\nTopic: #{topic.name} (id: #{topic.id})" : ""

        ancestry = build_ancestry_chain(creative)

        if effective.data&.dig("disabled_self_context") == true
          # Self-context disabled: inject only the ancestry chain so the AI
          # knows where in the hierarchy the conversation is happening
          @injected_creative_ids << creative.id
          messages << { role: "user", kind: :creative_context, parts: [ { text: "Creative Path: #{ancestry}#{topic_info}" } ] }
        else
          # Full self-context: inject the creative subtree with ancestry breadcrumb
          markdown = tree_renderer.render(creative, context_size("creative_context_size", DEFAULT_CREATIVE_CONTEXT_SIZE))

          @injected_creative_ids << creative.id
          messages << { role: "user", kind: :creative_context, parts: [ { text: "Creative Path: #{ancestry}#{topic_info}\n#{markdown}" } ] }
        end
      end

      def build_ancestry_chain(creative)
        ancestors = creative.self_and_ancestors.reverse.select { |node| Kollavy::AccessScope.allowed?(node, @agent) }
        Creatives::OriginChainPreloader.preload(ancestors)
        ancestors.reject { |ancestor| workflow_context?(ancestor) }
                 .map { |ancestor| "#{ancestor.creative_snippet} (id: #{ancestor.id})" }.join(" > ")
      end

      def append_context_creatives(messages)
        creative_id = @context.dig("creative", "id")
        return unless creative_id

        creative = Creative.find_by(id: creative_id)
        return unless creative && Kollavy::AccessScope.allowed?(creative, @agent)

        effective_origin = creative.effective_origin(Set.new)
        # Same order as the chat context bar, so the prompt follows what the user arranged.
        context_ids = effective_origin.ordered_context_ids
        disabled_ids = effective_origin.effective_disabled_context_ids
        active_ids = context_ids - disabled_ids - [ creative_id, effective_origin.id ]
        return if active_ids.empty?

        creatives_by_id = load_prompt_context_creatives(active_ids)
        # One budget shared by all Context Creatives, claimed in display order.
        remaining = context_size("context_creatives_total_size", DEFAULT_CONTEXT_CREATIVES_TOTAL_SIZE)

        active_ids.each do |ctx_id|
          next if @injected_creative_ids.include?(ctx_id)

          ctx = creatives_by_id[ctx_id]
          next unless ctx

          @injected_creative_ids << ctx_id
          markdown = tree_renderer.render(ctx, remaining)
          remaining -= markdown.length

          messages << {
            role: "user",
            kind: :context_creative,
            parts: [ { text: "Context Creative (id: #{ctx.id}):\n#{markdown}" } ]
          }
        end
      end

      def tree_renderer
        @tree_renderer ||= BudgetedTreeRenderer.new(
          max_depth: 1 + @agent.creative_children_level, prune: method(:workflow_context?)
        )
      end

      def context_size(key, default)
        (@agent.parsed_agent_conf.dig("context", key) || default).to_i
      end

      # Workflow rules are machine-readable routing configuration. Only
      # Workflow::Resolver should consume them; prompt injection would expose
      # rule titles as noise and as a prompt-injection surface. A document that
      # holds nothing but rules is dropped entirely for the same reason.
      def load_prompt_context_creatives(active_ids)
        ids = active_ids.reject { |id| @injected_creative_ids.include?(id) }
        creatives = Creative.where(id: Kollavy::AccessScope.filter(ids, @agent)).to_a
        Creatives::OriginChainPreloader.preload(creatives)
        containers = Workflow::RuleContainers.ids(creatives.map { |creative| creative.effective_origin(Set.new).id })
        creatives.reject do |creative|
          workflow_context?(creative) || containers.include?(creative.effective_origin(Set.new).id) ||
            (Kollavy::AccessScope.restricted?(@agent) && !creative.has_permission?(@agent, :read))
        end.index_by(&:id)
      end

      def workflow_context?(creative)
        creative.effective_origin(Set.new).workflow_rule?
      end

      def append_referenced_creative_contexts(messages)
        # Comments coalesced into this turn are delivered with the trigger, so
        # their links point at creatives the agent is about to be asked about.
        # Scanning only the surviving anchor would drop the subtree that the
        # absorbed comment's own dispatch would have supplied.
        contents = [ @context.dig("comment", "content") ] + merged_trigger.blocks.map(&:text)
        contents = contents.compact
        return if contents.empty? && workflow_referenced_ids.empty?

        renderer = ReferencedCreativeRenderer.new(
          agent: @agent, max_depth: 1 + @agent.creative_children_level,
          prune: method(:workflow_context?), ancestry: method(:build_ancestry_chain)
        )

        # Order is priority: the trigger's own links claim the budget first,
        # then the coalesced comments, then the workflow source message.
        referenced_ids = (contents.flat_map { |c| referenced_creative_ids(c) } + workflow_referenced_ids).uniq
        referenced_ids.reject! { |cid| @injected_creative_ids.include?(cid) }
        creatives_by_id = load_prompt_context_creatives(referenced_ids)

        referenced_ids.each do |creative_id|
          creative = creatives_by_id[creative_id]
          next unless creative

          @injected_creative_ids << creative_id
          append_referenced_text(messages, renderer.render(creative))
        end
        append_referenced_text(messages, renderer.overflow_note)
      end

      def append_referenced_text(messages, text)
        messages << { role: "user", kind: :referenced_creative, parts: [ { text: text } ] } if text
      end

      def workflow_referenced_ids
        text = Workflow::SourceMessage.content(@context, @agent)
        referenced_creative_ids(text).select do |id|
          Creatives::PermissionChecker.current_allowed?(id, @agent, :read)
        end
      end

      # Creative ids linked from markdown like [title](/creatives/123).
      def referenced_creative_ids(text)
        text.to_s.scan(%r{\[[^\]]*\]\(/creatives/(\d+)\)}).flatten.map(&:to_i).uniq
      end

      # Whether a history entry carries its comment whole.
      #
      # A history entry is text: this window renders `content` and nothing
      # else. Only the blobs append_trigger_message attaches ride solely on the
      # trigger path, so a comment with images is *partly* delivered here and
      # the turn that swept it up is not a substitute for its own dispatch.
      #
      # A creative link is not withheld: the trigger path itself only promises
      # a reference card for it (see append_referenced_creative_contexts), and
      # the link text in this entry already tells the agent what to retrieve.
      #
      # Decided here rather than at Orchestration::DeliveryRecord, which reads
      # the :comment_id tag as a delivery claim: this is the only place that
      # knows what was rendered.
      def delivered_whole?(comment)
        !comment.images.attached?
      end

      # Appends the newest chat history that fits, oldest first, and returns
      # whether the conversation had any history to choose from.
      def append_chat_history(messages)
        creative_id = Kollavy::AccessScope.context_id(@context, @agent)
        return false unless creative_id

        scope = chat_history_scope(creative_id)
        # A session-backed agent already holds the conversation, and
        # SessionContextResolver strips history from what it is sent. Building
        # the window anyway would let PromptBudget spend the cap on entries and
        # a notice that never leave, shrinking the context that does.
        return session_history?(scope) if @agent.supports_session?

        @history_notice = HistoryNotice.new(topic_id: trigger_comment&.topic_id)
        window = ChatHistoryWindow.new(
          scope.order(created_at: :desc, id: :desc).limit(@agent.chat_history_limit).to_a, agent: @agent
        )

        @history_notice.omit(window.omitted_ids)
        messages << @history_notice.message if @history_notice.message
        window.picks.each do |pick|
          entry = history_entry(pick.comment, pick.role, pick.content, whole: !pick.truncated)
          messages << @history_notice.track(entry, pick.comment.id, truncated: pick.truncated)
        end

        window.picks.any? || window.omitted_ids.any? || scope.exists?
      end

      # A thread has a session of its own, which starts with the first message
      # posted in the thread — not with the answer a document quote's thread
      # opens with, which was written in the main chat's session. That answer
      # is handed over with the trigger (append_trigger_message).
      def session_history?(scope)
        return scope.exists? unless trigger_comment&.inline_thread?

        scope.where.not(user_id: @agent.id).exists?.tap { |asked| @thread_session_start = !asked }
      end

      def chat_history_scope(creative_id)
        scope = Comment.public_only.without_approval_action.where(creative_id: creative_id)
                       .where(topic_id: trigger_comment&.topic_id)
                       .where.not(user_id: nil)
                       .includes(:user, :images_attachments)
        # A thread turn sees its own thread; every other turn sees the main
        # chat without the threads (what they changed reaches it as a version).
        scope = trigger_comment&.inline_thread? ? scope.merge(trigger_comment.inline_thread_siblings) : scope.main_stream

        # Exclude before limiting, not after. The trigger and the comments folded
        # into it are delivered by append_trigger_message, so leaving them in the
        # limited window lets a burst eat every history slot — a burst as large as
        # the limit would leave no conversation at all and mark the turn
        # first_message. Dropping them first lets older messages backfill.
        excluded_ids = history_excluded_ids
        excluded_ids.any? ? scope.where.not(id: excluded_ids) : scope
      end

      # Tagged with the comment it came from so Orchestration::DeliveryRecord
      # can read, off the payload the adapter is actually handed, which
      # comments this turn delivered. Consumers key into :role and :parts;
      # the extra keys are inert to all of them.
      #
      # Only an entry that carries its comment whole wears the tag — the
      # tag is the delivery claim, and delivered_whole? is what makes it
      # true. An untagged entry still goes to the agent as context; it just
      # does not stand in for the comment's own dispatch.
      #
      # :author_id lets Screening leave the agent owner's own entries out.
      #
      # A truncated entry (ChatHistoryWindow shrank it to fit) is partly
      # delivered for the same reason a comment with images is.
      def history_entry(comment, role, content, whole: true)
        { role: role, kind: :chat_history, author_id: comment.user_id, parts: [ { text: content } ] }
          .tap { |entry| entry[:comment_id] = comment.id if whole && delivered_whole?(comment) }
      end

      def history_excluded_ids
        (merged_comment_ids + [ @context.dig("comment", "id"),
          Workflow::SourceMessage.comment_id(@context, @agent) ]).compact.map(&:to_i)
      end

      def append_trigger_message(messages)
        payload_text = ReviewHandler.prepend_context(trigger_payload_text, @original_comment, @agent)
        payload_text = CreativeQuoteContext.prepend_to(payload_text, @original_comment)
        payload_text = InlineThreadHistory.prepend_to(payload_text, @original_comment, @context, agent: @agent) if @thread_session_start
        payload_text = InlineThreadContext.prepend_to(payload_text, @original_comment, reviewed_by: @agent)

        sender_name = @context.dig("sender", "name")
        if sender_name
          payload_text = MentionParser.strip_self_mention(payload_text, @agent.name)
          payload_text = "[#{sender_name}]: #{payload_text}"
        end

        # Comments that were folded into this task by Orchestration::TaskCoalescer
        # (a burst of messages answered as one turn). They belong *in* the
        # trigger, not in chat history: a session-backed agent receives only the
        # :trigger message, so history-only placement would lose them entirely.
        anchor_size = payload_text.length
        merged_blocks = merged_trigger.blocks
        payload_text = (merged_blocks.map(&:text) + [ payload_text ]).join("\n\n") if merged_blocks.any?
        # A resumed turn is told what its interrupted attempt already did, in the
        # trigger for the same reason as the merged blocks above.
        payload_text = TopicReferenceHint.prepend_to(Orchestration::ResumeContext.prepend_to(payload_text, @context), @agent)

        trigger_parts = [ { text: payload_text, anchor_offset: payload_text.length - anchor_size } ]

        merged_blocks.each { |b| b.images.each { |blob| trigger_parts << { image: blob } } }

        append_trigger_images(trigger_parts)
        messages << { role: "user", kind: :trigger, parts: trigger_parts }
      end

      def append_trigger_images(parts)
        if @original_comment&.images&.attached?
          @original_comment.images.each { |image| parts << { image: image.blob } }
        end
        Workflow::SourceMessage.images(@context, @agent).each { |blob| parts << { image: blob } }
      end

      def trigger_payload_text
        text = @context.dig("comment", "content") || @context.except(SystemEvents::Envelope::KEY).to_json
        Workflow::SourceMessage.prepend_to(text, @context, @agent)
      end

      def merged_trigger
        @merged_trigger ||= MergedTriggerComments.new(@context, agent: @agent)
      end

      # Ids of the coalesced comments this turn actually renders into the
      # trigger (anchor excluded). Deliberately the rendered blocks rather than
      # every merged id: MergedTriggerComments drops the oldest of an oversized
      # burst, and excluding a comment that no longer appears in the trigger
      # would delete it from the turn outright. Leaving it in the history scope
      # lets that separately budgeted window carry it instead.
      def merged_comment_ids
        merged_trigger.blocks.filter_map { |b| b.comment&.id }
      end

      def trigger_comment
        @trigger_comment ||= Comment.find_by(id: @context.dig("comment", "id"))
      end

      def current_topic
        return unless trigger_comment&.topic_id

        Topic.find_by(id: trigger_comment.topic_id)
      end

      # Detects whether creative context or agent settings have changed
      # since the agent's last reply in this topic. Used to decide whether
      # to re-send system prompt and context to the Gateway.
      #
      # Checks the injected creatives AND their rendered subtrees (descendants
      # up to max_depth), since render_creative_tree_markdown includes children.
      def context_changed_since_last_reply?
        creative_id = @context.dig("creative", "id")
        return false unless creative_id

        topic_id = trigger_comment&.topic_id

        last_reply_at = Comment.where(creative_id: creative_id, topic_id: topic_id, user_id: @agent.id)
                               .maximum(:created_at)
        return true unless last_reply_at

        # Collect all IDs that were rendered (roots + their subtrees)
        all_rendered_ids = collect_rendered_creative_ids

        creative_changed = Creative.where(id: all_rendered_ids)
                                   .where("updated_at > ?", last_reply_at)
                                   .exists?
        agent_changed = @agent.updated_at > last_reply_at

        creative_changed || agent_changed
      end

      # Collects the IDs of all creatives whose content is included in the
      # rendered context: each injected root plus its full subtree.
      # This is slightly broader than what's actually rendered (which is
      # limited by children_level), but ensures no descendant change is missed.
      def collect_rendered_creative_ids
        roots = Creative.where(id: @injected_creative_ids.to_a).to_a
        found_ids = roots.map(&:id).to_set

        ids = roots.flat_map(&:subtree_ids)
                   .concat(@injected_creative_ids.reject { |rid| found_ids.include?(rid) })

        # Include ancestor IDs used in the breadcrumb so that changes to
        # ancestor titles are detected by context_changed?
        creative_id = @context.dig("creative", "id")
        if creative_id
          ancestor_ids = Creative.find_by(id: creative_id)&.ancestor_ids || []
          ids.concat(ancestor_ids)
        end

        ids.uniq
      end
    end
  end
end
