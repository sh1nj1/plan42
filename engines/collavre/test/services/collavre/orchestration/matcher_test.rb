# frozen_string_literal: true

require "test_helper"

module Collavre
  module Orchestration
    class MatcherTest < ActiveSupport::TestCase
      setup do
        @user = users(:one)
        @ai_agent = users(:ai_bot)
        @creative = creatives(:tshirt)

        # Default to searchable for most tests (permission tests override this)
        @ai_agent.update!(searchable: true, endpoint_health_status: :online, endpoint_health_checked_at: Time.current)

        # Grant feedback permission on the creative for AI agent
        # (searchable only affects discoverability, not response permission)
        share = CreativeShare.find_or_create_by!(creative: @creative, user: @ai_agent)
        share.update!(permission: "feedback")
        # Manually create cache entry (after_commit doesn't run in test transaction)
        CreativeSharesCache.find_or_create_by!(
          creative_id: @creative.id,
          user_id: @ai_agent.id,
          permission: :feedback
        )

        # Clear any existing routing expressions
        User.where.not(llm_vendor: nil).update_all(routing_expression: nil)
      end

      # --- Mention-based routing ---

      test "matches mentioned AI agent" do
        context = {
          "event_name" => "comment_created",
          "creative" => { "id" => @creative.id },
          "chat" => {
            "mentioned_user" => { "id" => @ai_agent.id }
          }
        }

        result = Matcher.new(context).match
        assert_equal [ @ai_agent ], result
      end

      test "a human mention routes a logged-out Codex agent on a reachable gateway" do
        gateway = AgentGateway.create!(owner: @user, name: "Local proxy", base_url: "https://proxy.example.com",
                                       admin_key: "admin", completion_key: "completion", identity_secret: "i" * 32)
        @ai_agent.update!(llm_vendor: "cli_proxy", llm_model: "paperclip/codex_local", agent_gateway: gateway, created_by_id: @user.id,
                          routing_expression: "true")
        gateway.update!(health_status: :degraded, health_checked_at: Time.current,
                        health_engines: { "mode" => "host", "items" => { "codex" => { "state" => "unauthenticated" } } })
        comment = Comment.create!(creative: @creative, user: @user, content: "Hello")
        context = { "event_name" => "comment_created", "creative" => { "id" => @creative.id },
                    "comment" => { "id" => comment.id } }

        assert_empty Matcher.new(context).match
        context["chat"] = { "mentioned_user" => { "id" => @ai_agent.id } }
        assert_empty Matcher.new(context).match

        comment.update!(content: "@#{@ai_agent.name}: Hello")
        context["chat"] = SystemEvents::ContextBuilder.reanchor_chat(comment.content)
        assert_equal [ @ai_agent ], Matcher.new(context).match

        gateway.update!(health_checked_at: nil)
        assert_empty Matcher.new(context).match
      end

      test "returns empty array when human is mentioned" do
        context = {
          "event_name" => "comment_created",
          "creative" => { "id" => @creative.id },
          "chat" => {
            "mentioned_user" => { "id" => @user.id }
          }
        }

        result = Matcher.new(context).match
        assert_empty result
      end

      test "returns empty array when mentioned AI agent lacks permission" do
        @ai_agent.update!(searchable: false)
        other_creative = Creative.create!(user: @user, description: "Other")

        context = {
          "event_name" => "comment_created",
          "creative" => { "id" => other_creative.id },
          "chat" => {
            "mentioned_user" => { "id" => @ai_agent.id }
          }
        }

        result = Matcher.new(context).match
        assert_empty result
      end

      # --- Multi-mention routing ---

      test "routes to the AI agent mentioned after a human" do
        # The shape the agent system prompt asks for: report to the requester,
        # then hand off. Keeping only the first mention drops the handoff.
        other = build_agent(routing_expression: nil)
        grant_feedback(other)

        context = {
          "event_name" => "comment_created",
          "creative" => { "id" => @creative.id },
          "chat" => {
            "mentioned_users" => [ { "id" => @user.id }, { "id" => other.id } ]
          }
        }

        assert_equal [ other ], Matcher.new(context).match
      end

      test "routes to every mentioned AI agent, in mention order" do
        other = build_agent(routing_expression: nil)
        grant_feedback(other)

        context = {
          "event_name" => "comment_created",
          "creative" => { "id" => @creative.id },
          "chat" => {
            "mentioned_users" => [ { "id" => other.id }, { "id" => @ai_agent.id } ]
          }
        }

        assert_equal [ other, @ai_agent ], Matcher.new(context).match
      end

      test "returns empty array when only humans are mentioned" do
        context = {
          "event_name" => "comment_created",
          "creative" => { "id" => @creative.id },
          "chat" => {
            "mentioned_users" => [ { "id" => @user.id }, { "id" => users(:two).id } ]
          }
        }

        assert_empty Matcher.new(context).match
      end

      test "drops only the mentioned agents that lack permission" do
        other = build_agent(routing_expression: nil)  # no feedback on @creative

        context = {
          "event_name" => "comment_created",
          "creative" => { "id" => @creative.id },
          "chat" => {
            "mentioned_users" => [ { "id" => other.id }, { "id" => @ai_agent.id } ]
          }
        }

        assert_equal [ @ai_agent ], Matcher.new(context).match
      end

      test "returns empty array when no mentioned AI agent is permitted" do
        # Blocked, not fallen through: an unroutable mention must not become an
        # ambient event that some other agent answers.
        other = build_agent(routing_expression: "true")
        grant_feedback(other)
        unpermitted = build_agent(routing_expression: nil)

        context = {
          "event_name" => "comment_created",
          "creative" => { "id" => @creative.id },
          "chat" => {
            "mentioned_users" => [ { "id" => unpermitted.id } ]
          }
        }

        assert_empty Matcher.new(context).match
      end

      test "falls through when no mentioned name resolves to a user" do
        @ai_agent.update!(routing_expression: "true")

        context = {
          "event_name" => "comment_created",
          "creative" => { "id" => @creative.id },
          "chat" => { "mentioned_users" => [ { "id" => -1 } ] }
        }

        assert_equal [ @ai_agent ], Matcher.new(context).match
      end

      test "assignment_permits? allows any agent named in a multi-mention" do
        other = build_agent(routing_expression: nil)
        grant_feedback(other)
        topic = @creative.topics.create!(name: "Assigned yet co-mentioned", user: @user)
        topic.set_primary_agent!(@ai_agent)

        matcher = Matcher.new(
          "creative" => { "id" => @creative.id },
          "topic" => { "id" => topic.id },
          "chat" => { "mentioned_users" => [ { "id" => @user.id }, { "id" => other.id } ] }
        )

        # Without this the second-named agent's deferred task is cancelled the
        # moment a pin lands, even though it was explicitly invited.
        assert matcher.assignment_permits?(other)
      end

      # --- Expression-based routing ---

      test "matches agent with matching routing expression" do
        @ai_agent.update!(routing_expression: 'event_name == "comment_created"')

        context = {
          "event_name" => "comment_created",
          "creative" => { "id" => @creative.id },
          "chat" => {}
        }

        result = Matcher.new(context).match
        assert_includes result, @ai_agent
      end

      test "does not match agent with non-matching expression" do
        @ai_agent.update!(routing_expression: 'event_name == "other_event"')

        context = {
          "event_name" => "comment_created",
          "creative" => { "id" => @creative.id },
          "chat" => {}
        }

        result = Matcher.new(context).match
        assert_not_includes result, @ai_agent
      end

      test "matches agent with complex Liquid expression" do
        @ai_agent.update!(
          routing_expression: 'chat.content contains "help" and event_name == "comment_created"'
        )

        context = {
          "event_name" => "comment_created",
          "creative" => { "id" => @creative.id },
          "chat" => { "content" => "I need help with this" }
        }

        result = Matcher.new(context).match
        assert_includes result, @ai_agent
      end

      test "agent can reference itself in expression" do
        @ai_agent.update!(routing_expression: "agent.id == #{@ai_agent.id}")

        context = {
          "event_name" => "comment_created",
          "creative" => { "id" => @creative.id },
          "chat" => {}
        }

        result = Matcher.new(context).match
        assert_includes result, @ai_agent
      end

      test "handles invalid Liquid expression gracefully" do
        @ai_agent.update!(routing_expression: "{% invalid %}")

        context = {
          "event_name" => "comment_created",
          "creative" => { "id" => @creative.id },
          "chat" => {}
        }

        # Should not raise, just return empty
        result = Matcher.new(context).match
        assert_not_includes result, @ai_agent
      end

      # --- Permission checks ---

      test "searchable agent does NOT match without creative permission" do
        @ai_agent.update!(searchable: true, routing_expression: 'event_name == "comment_created"')
        other_creative = Creative.create!(user: @user, description: "Other")
        # No permission granted on other_creative

        context = {
          "event_name" => "comment_created",
          "creative" => { "id" => other_creative.id },
          "chat" => {}
        }

        result = Matcher.new(context).match
        # searchable only affects discoverability, not response permission
        assert_not_includes result, @ai_agent
      end

      test "non-searchable agent requires creative permission" do
        @ai_agent.update!(searchable: false, routing_expression: 'event_name == "comment_created"')
        other_creative = Creative.create!(user: @user, description: "Other")

        context = {
          "event_name" => "comment_created",
          "creative" => { "id" => other_creative.id },
          "chat" => {}
        }

        result = Matcher.new(context).match
        assert_not_includes result, @ai_agent
      end

      # --- Review routing (Priority 0) ---

      test "routes review message exclusively to quoted comment author without routing expression" do
        # Summary authored by the AI agent (no routing_expression — setup clears it),
        # as produced by /compress when the agent is resolved via primary_agent_id.
        topic = @creative.topics.create!(name: "Review topic", user: @user)
        summary = @creative.comments.create!(user: @ai_agent, topic_id: topic.id, content: "AI summary")
        review = @creative.comments.create!(
          user: @user, topic_id: topic.id, content: "Make it shorter",
          quoted_comment_id: summary.id
        )

        context = {
          "event_name" => "comment_created",
          "creative" => { "id" => @creative.id },
          "topic" => { "id" => topic.id },
          "comment" => { "id" => review.id },
          "chat" => { "content" => "Make it shorter" }
        }

        # Without Priority 0 this returns [] (no mention, no routing_expression),
        # so the Review button would render but the feedback would never reach
        # the agent that authored the summary.
        assert_equal [ @ai_agent ], Matcher.new(context).match
      end

      test "review routing does not apply to question-type quotes" do
        topic = @creative.topics.create!(name: "Question topic", user: @user)
        summary = @creative.comments.create!(user: @ai_agent, topic_id: topic.id, content: "AI summary")
        question = @creative.comments.create!(
          user: @user, topic_id: topic.id, content: "Why this approach?",
          quoted_comment_id: summary.id, review_type: "question"
        )

        context = {
          "event_name" => "comment_created",
          "creative" => { "id" => @creative.id },
          "topic" => { "id" => topic.id },
          "comment" => { "id" => question.id },
          "chat" => { "content" => "Why this approach?" }
        }

        # A question quote is an ordinary reply: it must fall through to expression
        # routing (no routing_expression here → no match), not hijack to the author.
        assert_empty Matcher.new(context).match
      end

      test "review routing blocks all agents when quoted author lacks permission" do
        other_creative = Creative.create!(user: @user, description: "Other")
        topic = other_creative.topics.create!(name: "No-perm topic", user: @user)
        summary = other_creative.comments.create!(user: @ai_agent, topic_id: topic.id, content: "AI summary")
        review = other_creative.comments.create!(
          user: @user, topic_id: topic.id, content: "Revise",
          quoted_comment_id: summary.id
        )

        context = {
          "event_name" => "comment_created",
          "creative" => { "id" => other_creative.id },
          "topic" => { "id" => topic.id },
          "comment" => { "id" => review.id },
          "chat" => { "content" => "Revise" }
        }

        # Only the author can handle a review; if it can't (no feedback permission
        # on this creative), no other agent should post a stray reply.
        assert_empty Matcher.new(context).match
      end

      test "review routing blocks all agents when quoted comment is ineligible for in-place review" do
        # The quoted comment is private, so ReviewHandler#eligible? rejects it.
        # A review message is finalized through ReviewHandler regardless of which
        # agent the matcher picks (ResponseFinalizer keys on review_message?), so
        # letting it fall through to expression routing would schedule an agent
        # that ReviewHandler#handle then bails on → a stray normal reply. The
        # matcher must BLOCK (return []) an ineligible review, not fall through.
        topic = @creative.topics.create!(name: "Private quote topic", user: @user)
        summary = @creative.comments.create!(
          user: @ai_agent, topic_id: topic.id, content: "AI summary", private: true
        )
        review = @creative.comments.create!(
          user: @user, topic_id: topic.id, content: "Make it shorter",
          quoted_comment_id: summary.id
        )

        # An agent that WOULD match by expression — proves the ineligible review is
        # blocked outright, not merely "no expression happened to match".
        expression_agent = User.create!(
          email: "expr-agent@test.com", password: "password", name: "Expr Agent",
          llm_vendor: "gemini", llm_model: "gemini-3-flash-preview",
          searchable: true, routing_expression: "true",
          endpoint_health_status: :online, endpoint_health_checked_at: Time.current
        )
        CreativeShare.create!(creative: @creative, user: expression_agent, permission: "feedback")
        CreativeSharesCache.find_or_create_by!(
          creative_id: @creative.id, user_id: expression_agent.id, permission: :feedback
        )

        context = {
          "event_name" => "comment_created",
          "creative" => { "id" => @creative.id },
          "topic" => { "id" => topic.id },
          "comment" => { "id" => review.id },
          "chat" => { "content" => "Make it shorter" }
        }

        # Ineligible quote → blocked. The expression_agent must NOT be scheduled,
        # or clicking Review would produce a stray reply from it.
        assert_empty Matcher.new(context).match
      ensure
        expression_agent&.destroy
      end

      # --- Priority ---

      test "mention takes priority over expression matching" do
        other_agent = User.create!(
          email: "other-agent@test.com",
          password: "password",
          name: "Other Agent",
          llm_vendor: "gemini",
          llm_model: "gemini-3-flash-preview",
          searchable: true,
          endpoint_health_status: :online,
          endpoint_health_checked_at: Time.current,
          routing_expression: 'event_name == "comment_created"'
        )
        # Give other_agent permission on creative
        CreativeShare.create!(creative: @creative, user: other_agent, permission: "feedback")

        context = {
          "event_name" => "comment_created",
          "creative" => { "id" => @creative.id },
          "chat" => {
            "mentioned_user" => { "id" => @ai_agent.id }
          }
        }

        result = Matcher.new(context).match

        # Only mentioned agent, not the one matching by expression
        assert_equal [ @ai_agent ], result
      ensure
        other_agent&.destroy
      end

      # --- Inbox mention confinement (live Claude Channel session) ---
      #
      # A live Claude Channel session agent holds inbox-wide :feedback + a live
      # presence row. The expression path confines it to its own
      # registered session topic so ordinary inbox topics stay identical to a
      # normal topic. The mention path must apply the SAME confinement —
      # otherwise @mentioning the session agent in an ordinary inbox topic would
      # absorb that thread into the live session.

      def build_claude_inbox_session_agent(inbox)
        claude = User.create!(
          email: "matcher_claude_session@agent.collavre.local",
          name: "Claude Session",
          password: "password",
          llm_vendor: "anthropic",
          llm_model: "claude-code",
          created_by_id: @user.id
        )
        AgentSubscription.create!(agent_id: claude.id, token: SecureRandom.hex(8))
        CreativeShare.find_or_create_by!(creative: inbox, user: claude).update!(permission: "feedback")
        CreativeSharesCache.find_or_create_by!(
          creative_id: inbox.id, user_id: claude.id, permission: :feedback
        )
        claude
      end

      test "matches a live Claude Channel agent without a routing expression" do
        agent = build_claude_inbox_session_agent(@creative)
        project_topic = @creative.topics.create!(name: "Project work", user: @user)

        context = {
          "event_name" => "comment_created",
          "creative" => { "id" => @creative.id },
          "topic" => { "id" => project_topic.id },
          "chat" => {}
        }

        assert_equal [ agent ], Matcher.new(context).match
      end

      test "does not match a live Claude Channel agent whose expression is false" do
        agent = build_claude_inbox_session_agent(@creative)
        agent.update!(routing_expression: 'event_name == "other_event"')
        project_topic = @creative.topics.create!(name: "Project work", user: @user)

        context = {
          "event_name" => "comment_created",
          "creative" => { "id" => @creative.id },
          "topic" => { "id" => project_topic.id },
          "chat" => {}
        }

        assert_empty Matcher.new(context).match
      end

      test "does not match an offline Claude Channel agent whose expression is true" do
        agent = build_claude_inbox_session_agent(@creative)
        agent.update!(routing_expression: "true")
        AgentSubscription.where(agent_id: agent.id).delete_all
        project_topic = @creative.topics.create!(name: "Project work", user: @user)

        context = {
          "event_name" => "comment_created",
          "creative" => { "id" => @creative.id },
          "topic" => { "id" => project_topic.id },
          "chat" => {}
        }

        assert_empty Matcher.new(context).match
      end

      test "mentioned Claude session agent is confined out of an ordinary inbox topic" do
        inbox = Creative.create!(
          description: "Inbox", data: { "kind" => "inbox" }, user: @user, progress: 0.0
        )
        claude = build_claude_inbox_session_agent(inbox)
        ordinary_topic = inbox.topics.create!(name: "Main thread", user: @user)

        context = {
          "event_name" => "comment_created",
          "creative" => { "id" => inbox.id },
          "topic" => { "id" => ordinary_topic.id },
          "chat" => { "mentioned_user" => { "id" => claude.id } }
        }

        # Even on an explicit @mention, an ordinary inbox topic must not route
        # to the live session agent.
        assert_empty Matcher.new(context).match
      end

      test "mentioned Claude session agent matches in its own registered session topic" do
        inbox = Creative.create!(
          description: "Inbox", data: { "kind" => "inbox" }, user: @user, progress: 0.0
        )
        claude = build_claude_inbox_session_agent(inbox)
        session_topic = inbox.topics.create!(name: "Claude session-y", user: @user, session_id: "sess-y")
        session_topic.set_primary_agent!(claude)

        context = {
          "event_name" => "comment_created",
          "creative" => { "id" => inbox.id },
          "topic" => { "id" => session_topic.id },
          "chat" => { "mentioned_user" => { "id" => claude.id } }
        }

        assert_equal [ claude ], Matcher.new(context).match
      end

      # --- Topic primary agent assignment (exclusive) ---

      test "topic primary agent responds without any routing expression" do
        topic = @creative.topics.create!(name: "Assigned", user: @user)
        topic.set_primary_agent!(@ai_agent)

        context = {
          "event_name" => "comment_created",
          "creative" => { "id" => @creative.id },
          "topic" => { "id" => topic.id }
        }

        assert_equal [ @ai_agent ], Matcher.new(context).match
      end

      test "offline primary blocks expression fallback but an online mention still wins" do
        other = build_agent(routing_expression: "true")
        grant_feedback(other)
        topic = @creative.topics.create!(name: "Offline primary", user: @user)
        topic.set_primary_agent!(@ai_agent)
        @ai_agent.update!(endpoint_health_status: :offline)

        context = { "event_name" => "comment_created", "creative" => { "id" => @creative.id },
                    "topic" => { "id" => topic.id } }
        assert_empty Matcher.new(context).match

        context["chat"] = { "mentioned_users" => [ { "id" => @ai_agent.id }, { "id" => other.id } ] }
        assert_equal [ other ], Matcher.new(context).match
      end

      test "expired endpoint health excludes an expression responder" do
        @ai_agent.update!(routing_expression: "true",
                          endpoint_health_checked_at: (User::ENDPOINT_HEALTH_TTL + 1.second).ago)
        context = { "event_name" => "comment_created", "creative" => { "id" => @creative.id } }

        assert_empty Matcher.new(context).match
      end

      test "capability registration invalidates ordinary pins for routing and waiting assignments" do
        other = build_agent(routing_expression: "true")
        grant_feedback(other)
        topic = @creative.topics.create!(name: "Registry change", user: @user)
        topic.set_primary_agent!(@ai_agent)
        context = { "event_name" => "comment_created", "creative" => { "id" => @creative.id },
                    "topic" => { "id" => topic.id } }

        AiClient.stub(:vendor_capabilities, AiClient.vendor_capabilities.dup) do
          AiClient.register_vendor_capabilities(@ai_agent.llm_vendor, capabilities: [ :judge ])
          assert_equal [ other ], Matcher.new(context).match
          assert Matcher.permits_assignment?(context, other)
          [ nil, DispatchRecords.new.seed(topic) ].each do |records|
            resolver = PolicyResolver.new(context, records: records)
            assert_nil resolver.topic_primary_agent_id
            assert_equal [ other ], Selection.new(context, policy_resolver: resolver, records: records).call.agents
          end
          assert_equal @ai_agent.id, topic.reload.primary_agent_id
        end
      end

      test "capability registration keeps session topic routing exclusive" do
        other = build_agent(routing_expression: "true")
        grant_feedback(other)
        topic = @creative.topics.create!(name: "Registry session", user: @user,
                                         primary_agent: @ai_agent, session_id: "registry-session")
        context = { "event_name" => "comment_created", "creative" => { "id" => @creative.id },
                    "topic" => { "id" => topic.id } }

        AiClient.stub(:vendor_capabilities, AiClient.vendor_capabilities.dup) do
          AiClient.register_vendor_capabilities(@ai_agent.llm_vendor, capabilities: [ :judge ])
          assert_empty Matcher.new(context).match
          assert_not Matcher.permits_assignment?(context, other)
          [ nil, DispatchRecords.new.seed(topic) ].each do |records|
            resolver = PolicyResolver.new(context, records: records)
            assert_equal @ai_agent.id, resolver.topic_primary_agent_id
            assert_empty Arbiter.new(context, policy_resolver: resolver, records: records).select([ other ])
          end
        end
      end

      test "topic primary agent responds even when its own routing expression is false" do
        @ai_agent.update!(routing_expression: 'event_name == "never_fires"')
        topic = @creative.topics.create!(name: "Assigned false expr", user: @user)
        topic.set_primary_agent!(@ai_agent)

        context = {
          "event_name" => "comment_created",
          "creative" => { "id" => @creative.id },
          "topic" => { "id" => topic.id }
        }

        assert_equal [ @ai_agent ], Matcher.new(context).match
      end

      test "topic primary agent silences other agents whose expressions match" do
        other = build_agent(routing_expression: "true")
        grant_feedback(other)
        @ai_agent.update!(routing_expression: "true")

        topic = @creative.topics.create!(name: "Assigned exclusive", user: @user)
        topic.set_primary_agent!(@ai_agent)

        context = {
          "event_name" => "comment_created",
          "creative" => { "id" => @creative.id },
          "topic" => { "id" => topic.id }
        }

        result = Matcher.new(context).match
        assert_equal [ @ai_agent ], result
        assert_not_includes result, other
      end

      test "mention of a non-primary agent still routes to that agent" do
        other = build_agent(routing_expression: nil)
        grant_feedback(other)

        topic = @creative.topics.create!(name: "Assigned but mentioned", user: @user)
        topic.set_primary_agent!(@ai_agent)

        context = {
          "event_name" => "comment_created",
          "creative" => { "id" => @creative.id },
          "topic" => { "id" => topic.id },
          "chat" => { "mentioned_user" => { "id" => other.id } }
        }

        assert_equal [ other ], Matcher.new(context).match
      end

      test "no agent responds when the topic primary agent lacks feedback permission" do
        stranger = build_agent(routing_expression: "true")
        matching = build_agent(routing_expression: "true")
        grant_feedback(matching)

        topic = @creative.topics.create!(name: "Assigned no permission", user: @user)
        topic.set_primary_agent!(stranger)

        context = {
          "event_name" => "comment_created",
          "creative" => { "id" => @creative.id },
          "topic" => { "id" => topic.id }
        }

        # Falling back to expression routing here would hand the floor to exactly
        # the agents the assignment excludes.
        assert_empty Matcher.new(context).match
      end

      test "topics without a primary agent still route by expression" do
        @ai_agent.update!(routing_expression: "true")
        topic = @creative.topics.create!(name: "Unassigned", user: @user)

        context = {
          "event_name" => "comment_created",
          "creative" => { "id" => @creative.id },
          "topic" => { "id" => topic.id }
        }

        assert_equal [ @ai_agent ], Matcher.new(context).match
      end

      # --- Revalidating an already-scheduled dispatch (#assignment_permits?) ---

      test "assignment_permits? allows any agent when the topic has no primary" do
        other = build_agent(routing_expression: "true")
        grant_feedback(other)
        topic = @creative.topics.create!(name: "Unassigned revalidate", user: @user)

        matcher = Matcher.new(
          "creative" => { "id" => @creative.id }, "topic" => { "id" => topic.id }
        )

        assert matcher.assignment_permits?(other)
      end

      test "assignment_permits? allows the assigned primary agent" do
        topic = @creative.topics.create!(name: "Assigned revalidate", user: @user)
        topic.set_primary_agent!(@ai_agent)

        matcher = Matcher.new(
          "creative" => { "id" => @creative.id }, "topic" => { "id" => topic.id }
        )

        assert matcher.assignment_permits?(@ai_agent)
      end

      test "assignment_permits? refuses an agent the assignment now excludes" do
        other = build_agent(routing_expression: "true")
        grant_feedback(other)
        topic = @creative.topics.create!(name: "Reassigned mid-flight", user: @user)
        topic.set_primary_agent!(@ai_agent)

        matcher = Matcher.new(
          "creative" => { "id" => @creative.id }, "topic" => { "id" => topic.id }
        )

        assert_not matcher.assignment_permits?(other)
      end

      test "assignment_permits? allows a mentioned non-primary agent" do
        other = build_agent(routing_expression: nil)
        grant_feedback(other)
        topic = @creative.topics.create!(name: "Assigned yet mentioned", user: @user)
        topic.set_primary_agent!(@ai_agent)

        matcher = Matcher.new(
          "creative" => { "id" => @creative.id },
          "topic" => { "id" => topic.id },
          "chat" => { "mentioned_user" => { "id" => other.id } }
        )

        # Mirrors #match: a mention outranks the assignment, so a deferred
        # mention must not be cancelled when a pin lands while it waits.
        assert matcher.assignment_permits?(other)
      end

      test "assignment_permits? refuses a non-primary agent when someone else is mentioned" do
        other = build_agent(routing_expression: "true")
        mentioned = build_agent(routing_expression: nil)
        grant_feedback(other)
        grant_feedback(mentioned)
        topic = @creative.topics.create!(name: "Mention for someone else", user: @user)
        topic.set_primary_agent!(@ai_agent)

        matcher = Matcher.new(
          "creative" => { "id" => @creative.id },
          "topic" => { "id" => topic.id },
          "chat" => { "mentioned_user" => { "id" => mentioned.id } }
        )

        assert_not matcher.assignment_permits?(other)
      end

      test "assignment_permits? allows the quoted author of a review message" do
        other = build_agent(routing_expression: nil)
        grant_feedback(other)
        topic = @creative.topics.create!(name: "Review under assignment", user: @user)
        topic.set_primary_agent!(@ai_agent)

        quoted = @creative.comments.create!(
          content: "Draft from the other agent", user: other, topic: topic, private: false
        )
        review = @creative.comments.create!(
          content: "shorter please", user: @user, topic: topic, private: false,
          quoted_comment: quoted
        )

        matcher = Matcher.new(
          "creative" => { "id" => @creative.id },
          "topic" => { "id" => topic.id },
          "comment" => { "id" => review.id }
        )

        # Only the quoted author can apply a review in place, so no assignment
        # can transfer it — refusing here would leave a dead Review button.
        assert matcher.assignment_permits?(other)
      end

      test "assignment_permits? refuses a non-author agent on a review message" do
        author = build_agent(routing_expression: nil)
        other = build_agent(routing_expression: "true")
        grant_feedback(author)
        grant_feedback(other)
        topic = @creative.topics.create!(name: "Review by non-author", user: @user)
        topic.set_primary_agent!(@ai_agent)

        quoted = @creative.comments.create!(
          content: "Draft", user: author, topic: topic, private: false
        )
        review = @creative.comments.create!(
          content: "shorter please", user: @user, topic: topic, private: false,
          quoted_comment: quoted
        )

        matcher = Matcher.new(
          "creative" => { "id" => @creative.id },
          "topic" => { "id" => topic.id },
          "comment" => { "id" => review.id }
        )

        assert_not matcher.assignment_permits?(other)
      end

      private

      def build_agent(routing_expression:)
        User.create!(
          name: "Agent #{SecureRandom.hex(3)}",
          email: "agent_#{SecureRandom.hex(4)}@example.com",
          password: "password",
          llm_vendor: "openai",
          searchable: true,
          endpoint_health_status: :online,
          endpoint_health_checked_at: Time.current,
          routing_expression: routing_expression
        )
      end

      def grant_feedback(agent, creative: @creative)
        share = CreativeShare.find_or_create_by!(creative: creative, user: agent)
        share.update!(permission: "feedback")
        CreativeSharesCache.find_or_create_by!(
          creative_id: creative.id, user_id: agent.id, permission: :feedback
        )
      end
    end
  end
end
