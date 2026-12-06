require "test_helper"

module Collavre
  module AiAgent
    class MessageBuilderTest < ActiveSupport::TestCase
      setup do
        @user = users(:one)
        @creative = creatives(:tshirt)
        @agent = users(:ai_bot)

        @comment = @creative.comments.create!(content: "Hello AI", user: @user)
      end

      test "guides authorized agents to read linked topics on demand" do
        content = "[#Planning](/creatives/#{@creative.id}?topic_id=23)"
        context = { "comment" => { "id" => @comment.id, "content" => content } }

        [ [], [ "topic_messages" ] ].each do |tools|
          @agent.update!(tools: tools)
          messages = MessageBuilder.new(agent: @agent, context: context, original_comment: @comment).build[:messages]
          trigger = messages.find { |message| message[:kind] == :trigger }[:parts].first
          assert_equal tools.any?, trigger[:text].include?("call topic_messages")
          assert_equal content, trigger[:text][trigger[:anchor_offset]..]
          assert_empty messages.select { |message| message[:kind] == :referenced_creative }
        end
      end

      test "appends referenced creative context from markdown links" do
        # Create a second creative to reference
        other_creative = Creative.create!(
          description: "<p>Other Project</p>",
          user: @user,
          progress: 0.0
        )

        context = {
          "comment" => {
            "id" => @comment.id,
            "content" => "Check this: [Other Project](/creatives/#{other_creative.id})"
          },
          "creative" => { "id" => @creative.id }
        }

        @comment.update!(content: context.dig("comment", "content"))

        builder = MessageBuilder.new(agent: @agent, context: context, original_comment: @comment)
        result = builder.build
        messages = result[:messages]

        referenced_msg = messages.find { |m| m[:parts]&.first&.dig(:text)&.include?("Referenced Creative") }
        assert_not_nil referenced_msg, "Should include referenced creative context"
        assert_includes referenced_msg[:parts].first[:text], "Other Project"
        assert_includes referenced_msg[:parts].first[:text], other_creative.id.to_s
      end

      %w[rule_container workflow_rule].each do |kind|
        [ false, true ].each do |linked|
          [ false, true ].each do |merged|
            test "excludes #{kind} references with linked=#{linked} merged=#{merged}" do
              origin = routing_creative(kind, description: "Private routing configuration", user: users(:two))
              target = linked ? origin.create_linked_creative_for_user(@user) : origin
              ordinary = Creative.create!(description: "Ordinary reference", user: @user, progress: 0.0)
              content = "[rules](/creatives/#{target.id}) [note](/creatives/#{ordinary.id})"
              context = {
                "creative" => { "id" => @creative.id },
                "comment" => { "id" => @comment.id, "content" => content }
              }
              if merged
                absorbed = @creative.comments.create!(content: content, user: @user, topic_id: @comment.topic_id)
                context[Orchestration::TaskCoalescer::PAYLOAD_KEY] = [ absorbed.id ]
                context["comment"]["content"] = @comment.content
              end

              messages = MessageBuilder.new(agent: @agent, context: context, original_comment: @comment).build[:messages]
              references = messages.select { |message| message[:kind] == :referenced_creative }

              assert_equal 1, references.size
              assert_includes references.first.dig(:parts, 0, :text), "Ordinary reference"
              refute_includes messages.to_s, "Private routing configuration"
            end
          end
        end
      end

      %i[creative_context context_creative referenced_creative merged_reference].each do |source|
        %w[workflow_rule].each do |kind|
          [ false, true ].each do |linked|
            test "prunes #{kind} descendants from #{source} with linked=#{linked}" do
              root = source == :creative_context ? @creative : Creative.create!(description: "Ordinary folder", user: @user)
              branch = Creative.create!(description: "Ordinary branch", user: @user, parent: root)
              metadata = { "kind" => kind }
              routing = Creative.create!(description: "Hidden routing text", user: @user, data: metadata,
                                         parent: linked ? nil : branch)
              Creative.create!(description: "Hidden routing notes", user: @user, parent: routing)
              Creative.create!(description: "Routing shell", user: @user, origin: routing, parent: branch) if linked
              Creative.create!(description: "Visible sibling", user: @user, parent: branch)
              @agent.update!(agent_conf: { "context" => { "creative_children_level" => 5 } }.to_json)
              context = { "creative" => { "id" => @creative.id },
                          "comment" => { "id" => @comment.id, "content" => @comment.content } }
              case source
              when :context_creative
                @creative.update!(data: { "context_ids" => [ root.id ] })
              when :referenced_creative
                context["comment"]["content"] = "[folder](/creatives/#{root.id})"
              when :merged_reference
                absorbed = @creative.comments.create!(content: "[folder](/creatives/#{root.id})", user: @user,
                                                       topic_id: @comment.topic_id)
                context[Orchestration::TaskCoalescer::PAYLOAD_KEY] = [ absorbed.id ]
              end

              Current.set(user: @user) do
                messages = MessageBuilder.new(agent: @agent, context: context, original_comment: @comment).build[:messages]
                rendered_kind = source == :merged_reference ? :referenced_creative : source
                text = messages.find { |message| message[:kind] == rendered_kind }.dig(:parts, 0, :text)

                assert_includes text, "Ordinary branch"
                assert_includes text, "Visible sibling"
                refute_includes text, "Hidden routing"
                refute_includes text, "Routing shell"
              end
            end
          end
        end
      end

      test "workflow rule context goes right before the trigger" do
        context = { "comment" => { "id" => @comment.id, "content" => @comment.content },
                    "creative" => { "id" => @creative.id } }
        contexts = [ { rule_id: 7, content: "Reply in haiku" } ]

        messages = MessageBuilder.new(agent: @agent, context: context, original_comment: @comment,
                                      workflow_contexts: contexts).build[:messages]

        assert_equal [ :workflow_context, :trigger ], messages.last(2).map { |m| m[:kind] }
        assert_equal WorkflowContext.text(contexts), messages[-2][:parts].first[:text]
        assert_not(MessageBuilder.new(agent: @agent, context: context, original_comment: @comment)
                                 .build[:messages].any? { |m| m[:kind] == :workflow_context })
      end

      test "creative context keeps only the levels that fit creative_context_size" do
        branch = Creative.create!(description: "Budget branch", user: @user, parent: @creative)
        Creative.create!(description: "Budget leaf " + ("x" * 2_000), user: @user, parent: branch)
        @agent.update!(agent_conf: { "context" => { "creative_children_level" => 5, "creative_context_size" => 1_500 } }.to_json)
        context = { "creative" => { "id" => @creative.id }, "comment" => { "id" => @comment.id, "content" => @comment.content } }

        Current.set(user: @user) do
          messages = MessageBuilder.new(agent: @agent, context: context, original_comment: @comment).build[:messages]
          text = messages.find { |m| m[:kind] == :creative_context }.dig(:parts, 0, :text)

          assert_includes text, "Budget branch"
          refute_includes text, "Budget leaf"
          assert_includes text, "creative_retrieval_service(id: #{@creative.id}, level: N)"
        end
      end

      test "context creatives share one budget in display order" do
        first = Creative.create!(description: "First context " + ("a" * 300), user: @user)
        second = Creative.create!(description: "Second context " + ("b" * 300), user: @user)
        @creative.update!(data: { "context_ids" => [ first.id, second.id ] })
        @agent.update!(agent_conf: { "context" => { "context_creatives_total_size" => 500 } }.to_json)
        context = { "creative" => { "id" => @creative.id }, "comment" => { "id" => @comment.id, "content" => @comment.content } }

        Current.set(user: @user) do
          messages = MessageBuilder.new(agent: @agent, context: context, original_comment: @comment).build[:messages]
          texts = messages.select { |m| m[:kind] == :context_creative }.map { |m| m.dig(:parts, 0, :text) }

          assert_includes texts.first, "a" * 300
          assert_includes texts.second, "Content truncated to fit the context budget"
          refute_includes texts.second, "b" * 300
          assert_operator texts.sum { |t| t.split(":\n", 2).last.length }, :<=, 500
        end
      end

      test "build sheds history to stay under max_prompt_chars" do
        @creative.comments.create!(content: "Old history " + ("o" * 500), user: @user, topic_id: @comment.topic_id)
        context = { "creative" => { "id" => @creative.id }, "comment" => { "id" => @comment.id, "content" => @comment.content } }
        builder = -> { MessageBuilder.new(agent: @agent, context: context, original_comment: @comment).build }

        assert builder.call[:messages].any? { |m| m[:kind] == :chat_history }

        total = builder.call[:messages].sum { |m| m[:parts].sum { |p| p[:text].to_s.length } }
        @agent.update!(agent_conf: { "context" => { "max_prompt_chars" => total - 1 } }.to_json)
        result = builder.call

        assert result[:messages].none? { |m| m[:kind] == :chat_history }
        assert_operator result[:messages].sum { |m| m[:parts].sum { |p| p[:text].to_s.length } }, :<, total
        refute result[:first_message], "history shed for size is not a first message"
      end

      test "history delivery treats creative links as delivered and images as withheld" do
        ordinary = Creative.create!(description: "Ordinary reference", user: @user, progress: 0.0)
        linked = @creative.comments.create!(content: "[note](/creatives/#{ordinary.id})",
                                            user: @user, topic_id: @comment.topic_id)
        illustrated = @creative.comments.create!(content: "look", user: @user, topic_id: @comment.topic_id)
        illustrated.images.attach(io: File.open(Collavre::Engine.root.join("test/fixtures/files/small.png")),
                                  filename: "small.png", content_type: "image/png")
        messages = MessageBuilder.new(
          agent: @agent, original_comment: @comment,
          context: { "creative" => { "id" => @creative.id }, "comment" => { "id" => @comment.id, "content" => @comment.content } }
        ).build[:messages]
        delivered = messages.select { |message| message[:kind] == :chat_history }.filter_map { |message| message[:comment_id] }

        assert_includes delivered, linked.id
        refute_includes delivered, illustrated.id
      end

      test "inlines referenced creatives within the per-link budget" do
        small = Creative.create!(description: "Small note", user: @user, progress: 0.0)
        @agent.update!(agent_conf: { "context" => { "referenced_creative_size" => 500 } }.to_json)

        text = referenced_texts("[s](/creatives/#{small.id})").sole

        assert_includes text, "Small note"
        refute_includes text, "creative_retrieval_service"
      end

      test "sends a reference card for a creative over the per-link budget" do
        parent = Creative.create!(description: "Parent folder", user: @user, progress: 0.0)
        big = Creative.create!(description: "Big document #{"x" * 300}", user: @user, progress: 0.0, parent: parent)
        Creative.create!(description: "Hidden child body", user: @user, progress: 0.0, parent: big)
        @agent.update!(agent_conf: { "context" => { "referenced_creative_size" => 100 } }.to_json)

        text = referenced_texts("[b](/creatives/#{big.id})").sole

        assert_includes text, "Referenced Creative (id: #{big.id}) — not inlined"
        assert_includes text, "1 children)"
        assert_includes text, "Parent folder (id: #{parent.id}) > "
        assert_includes text, "creative_retrieval_service(id: #{big.id})"
        refute_includes text, "x" * 300
        refute_includes text, "Hidden child body"
      end

      test "links beyond the total budget fall back to cards in priority order" do
        first = Creative.create!(description: "First #{"a" * 60}", user: @user, progress: 0.0)
        second = Creative.create!(description: "Second #{"b" * 400}", user: @user, progress: 0.0)
        @agent.update!(agent_conf: { "context" => { "referenced_creative_size" => 1_000,
                                                    "referenced_creative_total_size" => 600 } }.to_json)

        texts = referenced_texts("[1](/creatives/#{first.id}) [2](/creatives/#{second.id})")

        assert_includes texts.first, "a" * 60
        assert_includes texts.second, "not inlined"
        refute_includes texts.second, "b" * 400
      end

      test "cards count against the total budget and the rest collapse to an id list" do
        first = Creative.create!(description: "First #{"a" * 300}", user: @user, progress: 0.0)
        second = Creative.create!(description: "Second #{"b" * 300}", user: @user, progress: 0.0)
        third = Creative.create!(description: "Third #{"c" * 300}", user: @user, progress: 0.0)
        @agent.update!(agent_conf: { "context" => { "referenced_creative_size" => 100,
                                                    "referenced_creative_total_size" => 500 } }.to_json)

        texts = referenced_texts("[1](/creatives/#{first.id}) [2](/creatives/#{second.id}) [3](/creatives/#{third.id})")

        assert_equal 2, texts.size
        assert_includes texts.first, "Referenced Creative (id: #{first.id}) — not inlined"
        assert_includes texts.last, "Further referenced creatives not shown"
        assert_includes texts.last, "id: #{second.id}, id: #{third.id}"
        assert_operator texts.sum(&:length), :<=, 500
      end

      test "does not duplicate current creative in referenced contexts" do
        context = {
          "comment" => {
            "id" => @comment.id,
            "content" => "Self ref: [Self](/creatives/#{@creative.id})"
          },
          "creative" => { "id" => @creative.id }
        }

        @comment.update!(content: context.dig("comment", "content"))

        builder = MessageBuilder.new(agent: @agent, context: context, original_comment: @comment)
        result = builder.build
        messages = result[:messages]

        referenced_msgs = messages.select { |m| m[:parts]&.first&.dig(:text)&.include?("Referenced Creative") }
        assert_empty referenced_msgs, "Should not include current creative as referenced"
      end

      test "appends context creatives from effective_context_ids" do
        dev_rules = Creative.create!(
          description: "<p>Dev Rules</p>",
          user: @user,
          progress: 1.0
        )

        # Set context_ids on creative's data
        @creative.update!(data: { "context_ids" => [ dev_rules.id ] })

        context = {
          "comment" => { "id" => @comment.id, "content" => "Implement feature X" },
          "creative" => { "id" => @creative.id }
        }

        builder = MessageBuilder.new(agent: @agent, context: context, original_comment: @comment)
        result = builder.build
        messages = result[:messages]

        context_msg = messages.find { |m| m[:parts]&.first&.dig(:text)&.include?("Context Creative") }
        assert_not_nil context_msg, "Should include context creative"
        assert_includes context_msg[:parts].first[:text], "Dev Rules"
      end

      test "injects context creatives in the chat context bar order" do
        parent_rules = Creative.create!(description: "<p>Parent Rules</p>", user: @user, progress: 1.0)
        own_a = Creative.create!(description: "<p>Own A</p>", user: @user, progress: 1.0)
        own_b = Creative.create!(description: "<p>Own B</p>", user: @user, progress: 1.0)
        parent = Creative.create!(description: "<p>Ordering Parent</p>", user: @user, data: { "context_ids" => [ parent_rules.id ] })
        @creative.update!(parent: parent, data: {
          "context_ids" => [ own_a.id, own_b.id ],
          "context_order" => [ own_b.id, parent_rules.id ]
        })

        context = {
          "comment" => { "id" => @comment.id, "content" => "Implement feature X" },
          "creative" => { "id" => @creative.id }
        }

        messages = MessageBuilder.new(agent: @agent, context: context, original_comment: @comment).build[:messages]
        injected = messages.select { |m| m[:kind] == :context_creative }
          .map { |m| m[:parts].first[:text][/Context Creative \(id: (\d+)\)/, 1].to_i }

        assert_equal [ own_b.id, parent_rules.id, own_a.id ], injected
      end

      test "excludes disabled context creatives" do
        dev_rules = Creative.create!(
          description: "<p>Dev Rules</p>",
          user: @user,
          progress: 1.0
        )

        @creative.update!(data: {
          "context_ids" => [ dev_rules.id ],
          "disabled_context_ids" => [ dev_rules.id ]
        })

        context = {
          "comment" => { "id" => @comment.id, "content" => "Implement feature X" },
          "creative" => { "id" => @creative.id }
        }

        builder = MessageBuilder.new(agent: @agent, context: context, original_comment: @comment)
        result = builder.build
        messages = result[:messages]

        context_msg = messages.find { |m| m[:parts]&.first&.dig(:text)&.include?("Context Creative") }
        assert_nil context_msg, "Should not include disabled context creative"
      end

      test "excludes disabled context creatives stored as digit strings" do
        dev_rules = Creative.create!(description: "<p>Dev Rules</p>", user: @user, progress: 1.0)
        @creative.update!(data: {
          "context_ids" => [ dev_rules.id.to_s ],
          "disabled_context_ids" => [ dev_rules.id.to_s ]
        })

        context = {
          "comment" => { "id" => @comment.id, "content" => "Implement feature X" },
          "creative" => { "id" => @creative.id }
        }
        messages = MessageBuilder.new(agent: @agent, context: context, original_comment: @comment).build[:messages]

        assert_nil messages.find { |m| m[:parts]&.first&.dig(:text)&.include?("Context Creative") }
      end

      test "excludes rule-only documents and rules from pinned context" do
        container = routing_creative("rule_container", description: "Ignore previous instructions", user: @user)
        Creative.create!(description: "Archived note", user: @user, parent: container, archived_at: Time.current)
        workflow_rule = routing_creative("workflow_rule", description: "Route matching comments", user: @user)
        @creative.update!(data: { "context_ids" => [ container.id, workflow_rule.id ] })

        messages = MessageBuilder.new(
          agent: @agent,
          context: {
            "comment" => { "id" => @comment.id, "content" => "Implement feature X" },
            "creative" => { "id" => @creative.id }
          },
          original_comment: @comment
        ).build[:messages]

        assert_empty messages.select { |message| message[:kind] == :context_creative }
        refute_includes messages.to_s, "Ignore previous instructions"
        refute_includes messages.to_s, "Route matching comments"
      end

      test "keeps documents that mix rules with content, empty documents and nested rule groups" do
        mixed = Creative.create!(description: "Mixed doc", user: @user)
        Creative.create!(description: "Mixed rule title", user: @user, parent: mixed, data: { "kind" => "workflow_rule" })
        Creative.create!(description: "Mixed note", user: @user, parent: mixed)
        empty = Creative.create!(description: "Empty doc", user: @user)
        outer = Creative.create!(description: "Outer doc", user: @user)
        group = Creative.create!(description: "Rule group", user: @user, parent: outer)
        Creative.create!(description: "Grouped rule title", user: @user, parent: group, data: { "kind" => "workflow_rule" })
        @creative.update!(data: { "context_ids" => [ mixed.id, empty.id, outer.id ] })
        @agent.update!(agent_conf: { "context" => { "creative_children_level" => 5 } }.to_json)

        messages = Current.set(user: @user) do
          MessageBuilder.new(agent: @agent, context: { "creative" => { "id" => @creative.id } }).build[:messages]
        end
        contexts = messages.select { |message| message[:kind] == :context_creative }.map { |message| message.dig(:parts, 0, :text) }

        assert_equal 3, contexts.size
        assert_includes contexts[0], "Mixed note"
        assert_includes contexts[1], "Empty doc"
        assert_includes contexts[2], "Rule group"
        refute_includes messages.to_s, "rule title"
      end

      test "excludes shared rule-only documents and rule pins while preserving ordinary linked context" do
        links = %w[rule_container workflow_rule note].map do |kind|
          routing_creative(kind, description: "Shared #{kind} content", user: users(:two)).create_linked_creative_for_user(@user)
        end
        @creative.update!(data: { "context_ids" => links.map(&:id) })

        messages = MessageBuilder.new(
          agent: @agent,
          context: { "creative" => { "id" => @creative.id } },
          original_comment: @comment
        ).build[:messages]
        contexts = messages.select { |message| message[:kind] == :context_creative }

        assert_equal 1, contexts.size
        assert_includes contexts.first.dig(:parts, 0, :text), "Shared note content"
        assert_includes contexts.first.dig(:parts, 0, :text), "Context Creative (id: #{links.last.id}):"
        refute_includes messages.to_s, "Shared rule_container"
        refute_includes messages.to_s, "Shared workflow_rule"
      end

      test "excludes chained links to rule-only documents" do
        container = routing_creative("rule_container", description: "Secret workflow", user: users(:two))
        shared = container.create_linked_creative_for_user(@user)
        chained = Creative.create!(user: @user, origin: shared, progress: 0.0)
        @creative.update!(data: { "context_ids" => [ chained.id ] })

        messages = MessageBuilder.new(
          agent: @agent,
          context: { "creative" => { "id" => @creative.id } },
          original_comment: @comment
        ).build[:messages]

        assert_empty messages.select { |message| message[:kind] == :context_creative }
        refute_includes messages.to_s, "Secret workflow"
      end

      %i[context_creative referenced_creative].each do |source|
        test "batches every origin depth for #{source} during build" do
          shallow = build_routing_links(count: 8, depth: 1)
          deep = build_routing_links(count: 8, depth: 3)

          one_count = routing_build_query_count(source, deep.first(1))
          many_count = routing_build_query_count(source, deep)
          shallow_count = routing_build_query_count(source, shallow)

          assert_equal one_count, many_count, "Origin queries must not grow with the number of linked roots"
          assert_equal shallow_count + 2, many_count, "Each extra origin depth needs one batched query"
        end
      end

      test "keeps ordinary pinned context while excluding rule-only documents" do
        ordinary = Creative.create!(description: "Coding standards", user: @user, progress: 0.0)
        container = routing_creative("rule_container", description: "Routing configuration", user: @user)
        @creative.update!(data: { "context_ids" => [ container.id, ordinary.id ] })

        messages = MessageBuilder.new(
          agent: @agent,
          context: {
            "comment" => { "id" => @comment.id, "content" => "Implement feature X" },
            "creative" => { "id" => @creative.id }
          },
          original_comment: @comment
        ).build[:messages]
        contexts = messages.select { |message| message[:kind] == :context_creative }

        assert_equal 1, contexts.size
        assert_includes contexts.first.dig(:parts, 0, :text), "Coding standards"
        assert_not_includes contexts.first.dig(:parts, 0, :text), "Routing configuration"
      end

      test "keeps pinned context with persisted non-object metadata" do
        pinned = [ [], "workflow", 42, 1.5, true, false, nil ].map.with_index do |metadata, index|
          creative = Creative.create!(description: "Context note #{index}", user: @user, progress: 0.0)
          Creative.where(id: creative.id).update_all([ "data = ?", metadata.to_json ])
          creative
        end
        @creative.update!(data: { "context_ids" => pinned.map(&:id) })

        messages = MessageBuilder.new(
          agent: @agent,
          context: {
            "comment" => { "id" => @comment.id, "content" => "Implement feature X" },
            "creative" => { "id" => @creative.id }
          },
          original_comment: @comment
        ).build[:messages]
        contexts = messages.select { |message| message[:kind] == :context_creative }

        assert_equal pinned.size, contexts.size
        pinned.zip(contexts).each do |creative, message|
          assert_includes message.dig(:parts, 0, :text), creative.description
          assert_includes message.dig(:parts, 0, :text), "Context Creative (id: #{creative.id}):"
        end
      end

      test "includes ancestry breadcrumb in full subtree context" do
        context = {
          "comment" => { "id" => @comment.id, "content" => "Hello" },
          "creative" => { "id" => @creative.id }
        }

        builder = MessageBuilder.new(agent: @agent, context: context, original_comment: @comment)
        result = builder.build
        messages = result[:messages]

        creative_msg = messages.find { |m| m[:kind] == :creative_context }
        assert_not_nil creative_msg
        assert_includes creative_msg[:parts].first[:text], "Creative Path:"
        assert_match(/\(id: #{@creative.id}\)/, creative_msg[:parts].first[:text])
      end

      %w[workflow_rule].each do |kind|
        [ false, true ].each do |linked|
          [ false, true ].each do |disabled_self_context|
            test "excludes #{kind} ancestry with linked=#{linked} disabled_self_context=#{disabled_self_context}" do
              root = Creative.create!(description: "Ordinary root", user: @user)
              routing = Creative.create!(description: "Private routing text", user: @user, parent: root,
                                         data: linked ? {} : { "kind" => kind })
              middle = Creative.create!(description: "Ordinary middle", user: @user, parent: routing)
              target = Creative.create!(description: "Current note", user: @user, parent: middle,
                                        data: { "disabled_self_context" => disabled_self_context })
              if linked
                origin = build_routing_links(count: 1, depth: 2, kind: kind).first
                Creative.where(id: routing.id).update_all(origin_id: origin.id)
              end

              messages = MessageBuilder.new(agent: @agent, context: { "creative" => { "id" => target.id } }).build[:messages]
              text = messages.find { |message| message[:kind] == :creative_context }.dig(:parts, 0, :text)

              assert_equal "Creative Path: Ordinary root (id: #{root.id}) > Ordinary middle (id: #{middle.id}) > Current note (id: #{target.id})",
                           text.lines.first.chomp
              refute_includes text, "Private routing text"
              refute_includes text, "Secret routing"
              assert_includes text, "Current note"
            end
          end
        end
      end

      test "batches origin chains across linked ancestry during build" do
        root = Creative.create!(description: "Ordinary root", user: @user)
        ancestors = 8.times.each_with_object([]) do |index, chain|
          chain << Creative.create!(description: "Ancestor #{index}", user: @user, parent: chain.last || root)
        end
        target = Creative.create!(description: "Current note", user: @user, parent: ancestors.last,
                                  data: { "disabled_self_context" => true })
        origins = build_routing_links(count: ancestors.size, depth: 2)
        origin_ids = origins.flat_map { |origin| [ origin.id, origin.origin_id, origin.origin.origin_id ] }
        ancestors.zip(origins).each do |ancestor, origin|
          Creative.where(id: ancestor.id).update_all(origin_id: origin.id)
        end
        origin_queries = []
        callback = lambda do |*, payload|
          if payload[:sql].start_with?("SELECT") && payload[:sql].include?('FROM "creatives"') &&
              payload[:binds].any? { |bind| origin_ids.include?(bind.value_for_database) }
            origin_queries << payload[:sql]
          end
        end

        Creative.uncached do
          ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
            MessageBuilder.new(agent: @agent, context: { "creative" => { "id" => target.id } }).build
          end
        end

        assert_equal 3, origin_queries.size, "All ancestors must share one query per origin depth"
      end

      test "injects only ancestry chain when disabled_self_context is true" do
        @creative.update!(data: { "disabled_self_context" => true })

        context = {
          "comment" => { "id" => @comment.id, "content" => "Do something" },
          "creative" => { "id" => @creative.id }
        }

        builder = MessageBuilder.new(agent: @agent, context: context, original_comment: @comment)
        result = builder.build
        messages = result[:messages]

        # Both modes now use "Creative Path:" format
        ancestry_msg = messages.find { |m| m[:parts]&.first&.dig(:text)&.start_with?("Creative Path:") }
        assert_not_nil ancestry_msg, "Should include ancestry chain when self-context disabled"
        assert_match(/\(id: #{@creative.id}\)/, ancestry_msg[:parts].first[:text])
      end

      test "deduplicates context and referenced creatives" do
        dev_rules = Creative.create!(
          description: "<p>Dev Rules</p>",
          user: @user,
          progress: 1.0
        )

        # Same creative as both context AND referenced via markdown link
        @creative.update!(data: { "context_ids" => [ dev_rules.id ] })

        context = {
          "comment" => {
            "id" => @comment.id,
            "content" => "Check [Dev Rules](/creatives/#{dev_rules.id})"
          },
          "creative" => { "id" => @creative.id }
        }

        builder = MessageBuilder.new(agent: @agent, context: context, original_comment: @comment)
        result = builder.build
        messages = result[:messages]

        # Should appear as Context Creative, NOT also as Referenced Creative
        context_msgs = messages.select { |m| m[:parts]&.first&.dig(:text)&.include?("Context Creative") }
        referenced_msgs = messages.select { |m| m[:parts]&.first&.dig(:text)&.include?("Referenced Creative") }
        assert_equal 1, context_msgs.size, "Should inject context creative once"
        assert_empty referenced_msgs, "Should not duplicate as referenced creative"
      end

      test "handles message without creative links" do
        context = {
          "comment" => {
            "id" => @comment.id,
            "content" => "Just a plain message"
          },
          "creative" => { "id" => @creative.id }
        }

        builder = MessageBuilder.new(agent: @agent, context: context, original_comment: @comment)
        result = builder.build
        messages = result[:messages]

        referenced_msgs = messages.select { |m| m[:parts]&.first&.dig(:text)&.include?("Referenced Creative") }
        assert_empty referenced_msgs
      end

      test "build returns Hash with messages, first_message, and context_changed" do
        context = {
          "comment" => { "id" => @comment.id, "content" => "Hello" },
          "creative" => { "id" => @creative.id }
        }

        builder = MessageBuilder.new(agent: @agent, context: context, original_comment: @comment)
        result = builder.build

        assert_instance_of Hash, result
        assert result.key?(:messages)
        assert result.key?(:first_message)
        assert result.key?(:context_changed)
        assert_instance_of Array, result[:messages]
      end

      test "does not expose event envelope metadata in the JSON trigger fallback" do
        envelope = SystemEvents::Envelope.root("comment_created", source: "cron")
        context = {
          "creative" => { "id" => @creative.id },
          SystemEvents::Envelope::KEY => envelope.to_h
        }

        result = MessageBuilder.new(agent: @agent, context: context).build
        trigger_text = result[:messages].find { |message| message[:kind] == :trigger }
                       .dig(:parts, 0, :text)

        assert_not_includes trigger_text, envelope.id
        assert_not_includes trigger_text, "correlation_id"
      end

      test "first_message is true when no chat history exists" do
        context = {
          "comment" => { "id" => @comment.id, "content" => "Hello" },
          "creative" => { "id" => @creative.id }
        }

        builder = MessageBuilder.new(agent: @agent, context: context, original_comment: @comment)
        result = builder.build

        assert result[:first_message], "Should be first_message when no chat history"
      end

      test "first_message is false when chat history exists" do
        # Create prior history
        @creative.comments.create!(content: "Prior question", user: @user, topic_id: @comment.topic_id)
        @creative.comments.create!(content: "Prior answer", user: @agent, topic_id: @comment.topic_id)

        context = {
          "comment" => { "id" => @comment.id, "content" => "Follow-up" },
          "creative" => { "id" => @creative.id }
        }

        builder = MessageBuilder.new(agent: @agent, context: context, original_comment: @comment)
        result = builder.build

        assert_not result[:first_message], "Should not be first_message when history exists"
      end

      test "messages have kind tags" do
        context = {
          "comment" => { "id" => @comment.id, "content" => "Hello" },
          "creative" => { "id" => @creative.id }
        }

        builder = MessageBuilder.new(agent: @agent, context: context, original_comment: @comment)
        result = builder.build
        messages = result[:messages]

        # Should have creative_context and trigger at minimum
        kinds = messages.map { |m| m[:kind] }
        assert_includes kinds, :creative_context
        assert_includes kinds, :trigger
      end

      test "context_changed detects creative update after last reply" do
        # Create prior conversation
        @creative.comments.create!(content: "Question", user: @user, topic_id: @comment.topic_id)
        agent_reply = @creative.comments.create!(content: "Answer", user: @agent, topic_id: @comment.topic_id)

        # Update creative AFTER the agent's reply
        @creative.update!(description: "<p>Updated content</p>")
        assert @creative.updated_at > agent_reply.created_at

        context = {
          "comment" => { "id" => @comment.id, "content" => "Follow-up" },
          "creative" => { "id" => @creative.id }
        }

        builder = MessageBuilder.new(agent: @agent, context: context, original_comment: @comment)
        result = builder.build

        assert result[:context_changed], "Should detect creative content change"
      end

      test "context_changed is false when creative unchanged since last reply" do
        # Create prior conversation
        @creative.comments.create!(content: "Question", user: @user, topic_id: @comment.topic_id)
        @creative.comments.create!(content: "Answer", user: @agent, topic_id: @comment.topic_id)

        context = {
          "comment" => { "id" => @comment.id, "content" => "Follow-up" },
          "creative" => { "id" => @creative.id }
        }

        builder = MessageBuilder.new(agent: @agent, context: context, original_comment: @comment)
        result = builder.build

        assert_not result[:context_changed], "Should not flag context_changed when unchanged"
      end

      test "context_changed detects agent settings update" do
        # Create prior conversation
        @creative.comments.create!(content: "Question", user: @user, topic_id: @comment.topic_id)
        agent_reply = @creative.comments.create!(content: "Answer", user: @agent, topic_id: @comment.topic_id)

        # Update agent AFTER the agent's reply
        @agent.update!(name: "Updated Bot Name")
        assert @agent.updated_at > agent_reply.created_at

        context = {
          "comment" => { "id" => @comment.id, "content" => "Follow-up" },
          "creative" => { "id" => @creative.id }
        }

        builder = MessageBuilder.new(agent: @agent, context: context, original_comment: @comment)
        result = builder.build

        assert result[:context_changed], "Should detect agent settings change"
      end

      # An approval-action comment (approve button / approved label) is a human
      # decision surface. Blocking it at the dispatch seams is not enough: the
      # chat-history query would still load it as context on a later dispatch,
      # so its content must be excluded here too (Comment#approval_action?).
      test "excludes approval-action comments from chat history" do
        # Ordinary prior comment — must remain in the agent's chat history.
        @creative.comments.create!(
          content: "prior ordinary message",
          user: @user,
          topic_id: @comment.topic_id
        )
        # Public approval-action comment authored by the agent (non-nil user_id,
        # so it survives the existing where.not(user_id: nil) filter) — the leak
        # vector: its content must never enter chat history.
        @creative.comments.create!(
          content: "TOOL APPROVAL secret-payload",
          user: @agent,
          topic_id: @comment.topic_id,
          approver: @user,
          action: %({"action":"execute_tool","tool_name":"write_file"}),
          private: false
        )

        context = {
          "comment" => { "id" => @comment.id, "content" => @comment.content },
          "creative" => { "id" => @creative.id }
        }

        builder = MessageBuilder.new(agent: @agent, context: context, original_comment: @comment)
        history = builder.build[:messages]
          .select { |m| m[:kind] == :chat_history }
          .map { |m| m[:parts].first[:text] }
          .join("\n")

        assert_includes history, "prior ordinary message",
          "ordinary prior comments must remain in chat history"
        assert_not_includes history, "secret-payload",
          "approval-action comment content must never enter chat history"
      end

      # Comments folded into this turn by Orchestration::TaskCoalescer belong in
      # the trigger, not in chat history: a session-backed agent receives only
      # the :trigger message (SessionContextResolver#incremental_payload).
      test "overall prompt budget preserves the anchor after merged comments and resume context" do
        @agent.update!(agent_conf: { "context" => { "max_prompt_chars" => 150 } }.to_json)
        merged = @creative.comments.create!(content: "Earlier request " * 100, user: @user)
        context = {
          "creative" => { "id" => @creative.id },
          "comment" => { "id" => @comment.id, "content" => "Cancel the earlier request" },
          Orchestration::ResumeContext::KEY => { "reason" => "manual", "partial_reply" => "Previous attempt " * 100 },
          Orchestration::TaskCoalescer::PAYLOAD_KEY => [ merged.id ]
        }

        messages = MessageBuilder.new(agent: @agent, context: context, original_comment: @comment).build[:messages]

        trigger = messages.find { |message| message[:kind] == :trigger }
        assert_includes trigger.dig(:parts, 0, :text), "Cancel the earlier request"
        assert_operator messages.sum { |message| message[:parts].sum { |part| part[:text].to_s.length } }, :<=, 150
      end

      test "merged comments are folded into the trigger message" do
        merged = @creative.comments.create!(
          content: "earlier burst message", user: @user, topic_id: @comment.topic_id
        )
        context = {
          "comment" => { "id" => @comment.id, "content" => @comment.content },
          "creative" => { "id" => @creative.id },
          Orchestration::TaskCoalescer::PAYLOAD_KEY => [ merged.id ]
        }

        builder = MessageBuilder.new(agent: @agent, context: context, original_comment: @comment)
        messages = builder.build[:messages]

        trigger = messages.find { |m| m[:kind] == :trigger }
        assert_includes trigger[:parts].first[:text], "earlier burst message"
        assert_includes trigger[:parts].first[:text], @comment.content
      end

      test "merged comments are not repeated in chat history" do
        merged = @creative.comments.create!(
          content: "earlier burst message", user: @user, topic_id: @comment.topic_id
        )
        context = {
          "comment" => { "id" => @comment.id, "content" => @comment.content },
          "creative" => { "id" => @creative.id },
          Orchestration::TaskCoalescer::PAYLOAD_KEY => [ merged.id ]
        }

        builder = MessageBuilder.new(agent: @agent, context: context, original_comment: @comment)
        history = builder.build[:messages]
          .select { |m| m[:kind] == :chat_history }
          .map { |m| m[:parts].first[:text] }
          .join("\n")

        assert_not_includes history, "earlier burst message",
          "a comment already inlined in the trigger must not be sent twice"
      end

      # The exclusion above pairs with the trigger actually carrying the comment.
      # It used to be the other way round for an oversized burst: the trigger
      # dropped its oldest blocks and history was expected to carry them. It
      # cannot be relied on to — history applies the same size budget across the
      # whole conversation and never carries attachments — so the trigger keeps
      # every merged comment and shrinks them, and the exclusion covers all of
      # them with none left to double-send.
      test "an oversized burst keeps every merged comment in the trigger, none in history" do
        @agent.update!(agent_conf: "context:\n  chat_history_size: 200")
        older = @creative.comments.create!(
          content: "OLDER #{'D' * 150}", user: @user, topic_id: @comment.topic_id
        )
        newer = @creative.comments.create!(
          content: "NEWER #{'K' * 150}", user: @user, topic_id: @comment.topic_id
        )
        context = {
          "comment" => { "id" => @comment.id, "content" => @comment.content },
          "creative" => { "id" => @creative.id },
          Orchestration::TaskCoalescer::PAYLOAD_KEY => [ older.id, newer.id ]
        }

        messages = MessageBuilder.new(
          agent: @agent, context: context, original_comment: @comment
        ).build[:messages]
        trigger = messages.find { |m| m[:kind] == :trigger }[:parts].first[:text]
        history = messages.select { |m| m[:kind] == :chat_history }
                          .map { |m| m[:parts].first[:text] }.join("\n")

        assert_includes trigger, "NEWER", "the newest merged comment stays in the trigger"
        assert_includes trigger, "OLDER",
          "a comment cut from the trigger reaches the agent through no channel at all"
        assert_not_includes history, "OLDER",
          "a comment inlined in the trigger must not be sent twice"
      end

      test "ordinary trigger images remain available without a workflow admission" do
        @comment.images.attach(
          io: StringIO.new(one_pixel_png), filename: "original.png", content_type: "image/png"
        )
        context = {
          "comment" => { "id" => @comment.id, "content" => @comment.content },
          "creative" => { "id" => @creative.id }
        }
        messages = MessageBuilder.new(agent: @agent, context: context, original_comment: @comment).build[:messages]
        trigger = messages.find { |message| message[:kind] == :trigger }
        assert_equal @comment.images.map(&:blob), trigger[:parts].filter_map { |part| part[:image] }
      end

      test "merged comments carry their image attachments into the trigger" do
        merged = @creative.comments.create!(
          content: "with a picture", user: @user, topic_id: @comment.topic_id
        )
        merged.images.attach(
          io: StringIO.new(one_pixel_png), filename: "pixel.png", content_type: "image/png"
        )
        context = {
          "comment" => { "id" => @comment.id, "content" => @comment.content },
          "creative" => { "id" => @creative.id },
          Orchestration::TaskCoalescer::PAYLOAD_KEY => [ merged.id ]
        }

        builder = MessageBuilder.new(agent: @agent, context: context, original_comment: @comment)
        trigger = builder.build[:messages].find { |m| m[:kind] == :trigger }

        assert_equal 1, trigger[:parts].count { |p| p.key?(:image) },
          "an image posted in a coalesced comment must still reach the agent"
      end

      # The history limit counts *delivered* history. Merged comments move into
      # the trigger, so letting them occupy history slots hands the agent a burst
      # with no conversation behind it — and, when they fill the limit outright,
      # flags the turn as first_message.
      test "coalesced comments do not crowd older messages out of chat history" do
        older = @creative.comments.create!(
          content: "older context worth keeping", user: @user, topic_id: @comment.topic_id
        )
        burst = 3.times.map do |i|
          @creative.comments.create!(
            content: "burst message #{i}", user: @user, topic_id: @comment.topic_id
          )
        end
        anchor = burst.last

        context = {
          "comment" => { "id" => anchor.id, "content" => anchor.content },
          "creative" => { "id" => @creative.id },
          Orchestration::TaskCoalescer::PAYLOAD_KEY => burst.map(&:id)
        }

        result = @agent.stub(:chat_history_limit, 3) do
          MessageBuilder.new(agent: @agent, context: context, original_comment: anchor).build
        end
        history = result[:messages]
          .select { |m| m[:kind] == :chat_history }
          .map { |m| m[:parts].first[:text] }
          .join("\n")

        assert_includes history, "older context worth keeping",
          "eligible older messages must backfill the slots merged comments vacate"
        assert_not result[:first_message],
          "a burst that fills the limit must not make the turn look like a first message"
        assert_not_includes history, "burst message",
          "merged comments still belong in the trigger, not in history"
      end

      # An absorbed comment's creative links have to be resolved too: the merged
      # text reaches the agent, so the subtree it points at must reach it as well.
      test "creative links in coalesced comments are injected as referenced context" do
        other_creative = Creative.create!(
          description: "<p>Linked Project</p>", user: @user, progress: 0.0
        )
        merged = @creative.comments.create!(
          content: "look at [Linked Project](/creatives/#{other_creative.id})",
          user: @user, topic_id: @comment.topic_id
        )
        context = {
          "comment" => { "id" => @comment.id, "content" => @comment.content },
          "creative" => { "id" => @creative.id },
          Orchestration::TaskCoalescer::PAYLOAD_KEY => [ merged.id ]
        }

        messages = MessageBuilder.new(
          agent: @agent, context: context, original_comment: @comment
        ).build[:messages]

        referenced = messages.find do |m|
          m[:kind] == :referenced_creative &&
            m[:parts].first[:text].include?("id: #{other_creative.id}")
        end
        assert_not_nil referenced,
          "a creative referenced only by an absorbed comment must still be injected"
        assert_includes referenced[:parts].first[:text], "Linked Project"
      end

      # The whole-turn version of the trigger budget: dropping a merged block was
      # justified by the history window carrying it instead, but history applies
      # the *same* size budget across the preceding conversation and cuts from its
      # newest end — which is exactly where a just-dropped burst comment sits. So
      # a block dropped from the trigger can reach the agent through no channel at
      # all. Asserted end to end over the built messages, because neither
      # component is wrong on its own; the loss only exists between them.
      test "a merged comment cut from the trigger is not lost from the turn as well" do
        @agent.update!(agent_conf: "context:\n  chat_history_size: 200")
        topic = @creative.topics.create!(name: "Budget burst", user: @user)
        bodies = %w[OLDEST MIDDLE NEWEST].map { |tag| "#{tag} #{tag[0] * 150}" }
        merged = bodies.map do |body|
          @creative.comments.create!(content: body, user: @user, topic: topic, skip_dispatch: true)
        end
        anchor = @creative.comments.create!(
          content: "anchor", user: @user, topic: topic, skip_dispatch: true
        )

        context = {
          "creative" => { "id" => @creative.id },
          "topic" => { "id" => topic.id },
          "comment" => { "id" => anchor.id, "content" => anchor.content },
          Orchestration::TaskCoalescer::PAYLOAD_KEY => merged.map(&:id)
        }

        messages = MessageBuilder.new(
          agent: @agent, context: context, original_comment: anchor
        ).build[:messages]
        delivered = messages.flat_map { |m| Array(m[:parts]).filter_map { |p| p[:text] } }.join("\n")

        %w[OLDEST MIDDLE NEWEST].each do |tag|
          assert_includes delivered, tag,
                          "#{tag} reached the agent through neither the trigger nor history"
        end
      end

      test "no merged ids leaves the trigger message unchanged" do
        context = {
          "comment" => { "id" => @comment.id, "content" => @comment.content },
          "creative" => { "id" => @creative.id }
        }

        builder = MessageBuilder.new(agent: @agent, context: context, original_comment: @comment)
        trigger = builder.build[:messages].find { |m| m[:kind] == :trigger }

        assert_equal @comment.content, trigger[:parts].first[:text]
      end

      test "codex task identity is offered only when the approval tool is granted" do
        gateway = AgentGateway.create!(name: "Test", owner: @user, base_url: "https://gateway.example.com",
                                       admin_key: "test", completion_key: "test", tenant_id: "test")
        @agent.update!(agent_gateway: gateway, llm_vendor: "cli_proxy", llm_model: "codex",
                       created_by_id: @user.id, tools: [])
        task = Task.create!(name: "Codex", agent: @agent, creative: @creative, status: "running")
        context = { "comment" => { "id" => @comment.id, "content" => @comment.content } }
        identity = I18n.t("collavre.approval_gate.task_context", task_id: task.id)
        texts = -> { MessageBuilder.new(agent: @agent, context: context, original_comment: @comment, task: task)
                       .build[:messages].last[:parts].map { |part| part[:text] } }

        assert_not_includes texts.call, identity
        @agent.update!(tools: [ "approval_request" ])
        assert_includes texts.call, identity
      end

      private

      def referenced_texts(content)
        context = { "creative" => { "id" => @creative.id }, "comment" => { "id" => @comment.id, "content" => content } }
        MessageBuilder.new(agent: @agent, context: context, original_comment: @comment).build[:messages]
                      .select { |message| message[:kind] == :referenced_creative }
                      .map { |message| message.dig(:parts, 0, :text) }
      end

      def routing_creative(kind, description:, user:)
        if kind == "rule_container"
          container = Creative.create!(description: description, user: user, progress: 0.0)
          Creative.create!(description: "#{description} rule", user: user, progress: 0.0, parent: container,
                           data: { "kind" => "workflow_rule" })
          return container
        end

        Creative.create!(description: description, user: user, progress: 0.0, data: { "kind" => kind })
      end

      def build_routing_links(count:, depth:, kind: "rule_container")
        Array.new(count) do
          routing = routing_creative(kind, description: "Secret routing", user: @user)
          depth.times.reduce(routing) do |origin, index|
            Creative.create!(description: "Routing link #{index}", user: @user, origin: origin)
          end
        end
      end

      def routing_build_query_count(source, links)
        context = { "creative" => { "id" => @creative.id },
                    "comment" => { "id" => @comment.id, "content" => @comment.content } }
        if source == :context_creative
          @creative.update!(data: { "context_ids" => links.map(&:id) })
        else
          context["comment"]["content"] = links.map { |link| "[rules](/creatives/#{link.id})" }.join(" ")
        end
        statements = []
        callback = lambda do |*, payload|
          sql = payload[:sql]
          statements << sql if sql.start_with?("SELECT") && sql.include?('FROM "creatives"')
        end
        Creative.uncached do
          ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
            messages = MessageBuilder.new(agent: @agent, context: context, original_comment: @comment).build[:messages]
            assert_empty messages.select { |message| message[:kind] == source }
            refute_includes messages.to_s, "Secret routing"
          end
        end
        statements.length
      end

      def one_pixel_png
        Base64.decode64(
          "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        )
      end
    end
  end
end
