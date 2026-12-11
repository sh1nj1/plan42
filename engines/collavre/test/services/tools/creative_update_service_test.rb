require "test_helper"

module Collavre
  module Tools
    class CreativeUpdateServiceTest < ActiveSupport::TestCase
      setup do
        @user = User.create!(name: "Test User", email: "test_update@example.com", password: "password123")
        Current.user = @user
        @creative = Creative.create!(
          description: "<p>Original</p>",
          user: @user,
          progress: 0
        )
      end

      teardown do
        Current.user = nil
      end

      test "update rolls back when a split child fails validation" do
        markdown = "Title\nFirst child\n## \nAlpha\nBeta\nGamma\nDelta"
        original = @creative.description

        result = nil
        assert_no_difference("Creative.count") do
          result = CreativeUpdateService.new.call(id: @creative.id, description: markdown)
        end

        assert_equal I18n.t("collavre.tools.creative_block_split.child_save_failed"), result[:error]
        assert_not_empty result[:details]
        assert_equal original, @creative.reload.description
      end

      test "update refuses a split across a multiline link in the title" do
        markdown = "See [the guide](\nhttps://example.com/guide\n)\nMore details\nAnother line\nLast line"
        original = @creative.description

        result = nil
        assert_no_difference("Creative.count") do
          result = CreativeUpdateService.new.call(id: @creative.id, description: markdown)
        end

        assert_equal I18n.t("collavre.tools.creative_block_split.title_required", max: 100), result[:error]
        assert_equal @creative.id, result[:id]
        assert_equal original, @creative.reload.description
      end

      test "stale MCP body update preserves a newly committed type" do
        stale = Creative.find(@creative.id)
        Creative.where(id: stale.id).update_all(data: { "kind" => "project", "context_ids" => [ 123 ] })

        result = Creative.stub(:find_by, stale) do
          CreativeUpdateService.new.call(id: stale.id, description: "Updated body")
        end

        assert result[:success]
        assert_equal "project", @creative.reload.creative_type
        assert_equal [ 123 ], @creative.data["context_ids"]
        assert_equal "Updated body", @creative.data["markdown_source"]
      end

      test "updates description with HTML" do
        service = CreativeUpdateService.new

        result = service.call(
          id: @creative.id,
          description: "<p>Updated <em>content</em></p>"
        )

        assert result[:success], "Expected success but got: #{result[:error]}"
        @creative.reload
        assert_equal "<p>Updated <em>content</em></p>", @creative.description
      end

      test "update preserves task list checkboxes in an automatically split body" do
        markdown = <<~MD
          Example
          - [x] Finished
          - [ ] Next
            - [X] Nested
          - [ ] Later
          - [x] Done
        MD

        result = CreativeUpdateService.new.call(id: @creative.id, description: markdown)

        assert result[:success], result.inspect
        assert result[:split]
        fragment = Nokogiri::HTML.fragment(@creative.reload.children.sole.description)
        checkboxes = fragment.css('li > input[type="checkbox"][disabled]')
        assert_equal [ true, false, true, false, true ], checkboxes.map { |input| input.key?("checked") }
        assert_equal 1, fragment.css("ul ul input[checked]").size
      end

      test "update preserves an HTML table in an automatically split body" do
        markdown = <<~MD
          Example

          <table>
          <tr>
          <td><strong>First</strong></td>
          <td>Second</td>
          </tr>
          </table>

          After the table.
        MD

        result = CreativeUpdateService.new.call(id: @creative.id, description: markdown)

        assert result[:success], result.inspect
        assert result[:split]
        title = @creative.reload
        assert_equal "<p>Example</p>", title.description
        children = title.children.order(:sequence).to_a
        assert_equal 2, children.size
        table = Nokogiri::HTML.fragment(children.first.description)
        assert_equal [ "First", "Second" ], table.css("table tr td").map(&:text)
        assert_equal "First", table.at_css("td strong").text
        assert_equal "After the table.", Collavre::HtmlText.plain(children.last.description)
      end

      test "update preserves image definitions inside fenced code in an automatically split body" do
        code = "[example]: data:image/png;base64,AAAA\n```\n[other]: <data:image/png;base64,BBBB>\n"
        markdown = "Example\n\n~~~markdown\n# Reference example\n#{code}~~~\n\nAfter the code."

        result = CreativeUpdateService.new.call(id: @creative.id, description: markdown)

        assert result[:success], result.inspect
        assert result[:split]
        children = @creative.reload.children.order(:sequence).to_a
        assert_equal 2, children.size
        assert_equal "# Reference example\n#{code}", Nokogiri::HTML.fragment(children.first.description).at_css("pre > code.language-markdown").text
        assert_equal "After the code.", Collavre::HtmlText.plain(children.last.description)
      end

      test "update preserves a quoted code block in an automatically split body" do
        code = "if ready\n  first\n  second\nend\n"
        quote = ("~~~ruby\n" + code + "~~~\n").lines.map { |line| "> #{line}" }.join
        markdown = "Example\n\n#{quote}\nAfter the code."

        result = CreativeUpdateService.new.call(id: @creative.id, description: markdown)

        assert result[:success], result.inspect
        assert result[:split]
        children = @creative.reload.children.order(:sequence).to_a
        assert_equal 2, children.size
        assert_equal code, Nokogiri::HTML.fragment(children.first.description).at_css("blockquote pre > code").text
        assert_equal "After the code.", Collavre::HtmlText.plain(children.last.description)
      end

      test "update preserves a standalone fenced example with shorter inner fences" do
        code = "~~~ruby\nif ready\n  first\nend\n~~~\n"
        markdown = "~~~~markdown\n#{code}~~~~~\n"

        result = CreativeUpdateService.new.call(id: @creative.id, description: markdown)

        assert result[:success], result.inspect
        assert_not result[:split]
        creative = @creative.reload
        assert_equal markdown, creative.data["markdown_source"]
        assert_equal code, Nokogiri::HTML.fragment(creative.description).at_css("pre > code").text
        assert_empty creative.children
      end

      test "update preserves a standalone code fence without a closing fence" do
        code = ("x" * 501) + "\n"
        markdown = "~~~ruby\n#{code}"

        result = CreativeUpdateService.new.call(id: @creative.id, description: markdown)

        assert result[:success], result.inspect
        assert_not result[:split]
        creative = @creative.reload
        assert_equal markdown, creative.data["markdown_source"]
        assert_equal code, Nokogiri::HTML.fragment(creative.description).at_css("pre > code").text
        assert_empty creative.children
      end

      test "update preserves indented code in an automatically split body" do
        code = "if ready\n  first\n\n  second\n  puts '<done>'\nend\n"
        indented = code.lines.map { |line| line == "\n" ? line : "\t#{line}" }.join
        markdown = "Example\n\n#{indented}\nAfter the code."

        result = CreativeUpdateService.new.call(id: @creative.id, description: markdown)

        assert result[:success], result.inspect
        assert result[:split]
        title = @creative.reload
        assert_equal "<p>Example</p>", title.description
        children = title.children.order(:sequence).to_a
        assert_equal 2, children.size
        assert_equal code, Nokogiri::HTML.fragment(children.first.description).at_css("pre > code").text
        assert_equal "After the code.", Collavre::HtmlText.plain(children.last.description)
      end

      test "update preserves a standalone indented code block" do
        code = "if ready\n  first\n\n  second\n  third\n  fourth\nend\n"
        markdown = code.lines.map { |line| line == "\n" ? line : "\t#{line}" }.join

        result = CreativeUpdateService.new.call(id: @creative.id, description: markdown)

        assert result[:success], result.inspect
        assert_not result[:split]
        creative = @creative.reload
        assert_equal markdown, creative.data["markdown_source"]
        assert_equal code, Nokogiri::HTML.fragment(creative.description).at_css("pre > code").text
        assert_empty creative.children
      end

      LONG_BODY = "Health check interval\n\n#{(1..6).map { |i| "Fact #{i}" }.join("\n")}"

      test "a long update keeps the first line as the title and adds the rest after existing children" do
        existing = Creative.create!(description: "<p>Existing</p>", user: @user, parent: @creative, sequence: 4)

        result = CreativeUpdateService.new.call(id: @creative.id, description: LONG_BODY)

        assert result[:success], result.inspect
        assert result[:split]
        assert_equal "<p>Health check interval</p>", @creative.reload.description
        children = @creative.children.order(:sequence).to_a
        assert_equal existing.id, children.first.id
        assert_equal (1..6).map { |i| "Fact #{i}" }, children.drop(1).map { |c| Collavre::HtmlText.plain(c.description) }
        assert_equal children.drop(1).map(&:id), result[:children].map { |c| c[:id] }
      end

      test "a long update of a finished leaf keeps it finished" do
        @creative.update!(progress: 1.0)

        result = CreativeUpdateService.new.call(id: @creative.id, description: LONG_BODY)

        assert result[:success], result.inspect
        assert_equal 1.0, @creative.reload.progress
        assert_equal 6, @creative.children.count
        assert(@creative.children.all? { |c| c.progress == 1.0 })
      end

      test "a long update of a linked creative files the body under its origin" do
        linked = Creative.create!(origin: @creative, user: @user)

        result = CreativeUpdateService.new.call(id: linked.id, description: LONG_BODY)

        assert result[:success], result.inspect
        assert_equal "<p>Health check interval</p>", @creative.reload.description
        assert_equal 6, @creative.children.count
        assert_empty linked.children
      end

      test "a long update whose first line is not a title is refused and changes nothing" do
        result = CreativeUpdateService.new.call(id: @creative.id, description: "- a\n- b\n- c\n- d\n- e\n- f")

        assert_equal I18n.t("collavre.tools.creative_block_split.title_required", max: 100), result[:error]
        assert_equal @creative.id, result[:id]
        assert_equal "<p>Original</p>", @creative.reload.description
        assert_empty @creative.children
      end

      test "a long update that fails rolls back without filing children" do
        result = CreativeUpdateService.new.call(id: @creative.id, description: LONG_BODY, parent_id: 9_999_999)

        assert_equal "New parent Creative not found", result[:error]
        assert_equal "<p>Original</p>", @creative.reload.description
        assert_empty @creative.children
      end

      test "a short update is stored whole" do
        result = CreativeUpdateService.new.call(id: @creative.id, description: "Title\nwith a note")

        assert result[:success], result.inspect
        assert_nil result[:split]
        assert_empty @creative.children
      end

      test "stores a direct agent update as a draft under review policy" do
        task, agent = review_agent_turn(@creative)

        result = Current.set(user: agent, agent_turn: { user: @user, task: task }) do
          CreativeUpdateService.new.call(id: @creative.id, description: "Proposed")
        end

        assert result[:pending_review]
        assert_equal "<p>Original</p>", @creative.reload.description
        assert_equal "draft", CreativeChangeSet.find(result[:change_set_id]).status
      end

      test "stores a move into a review-policy parent as a draft" do
        destination = Creative.create!(description: "Destination", user: @user)
        task, agent = review_agent_turn(destination)
        CreativeShare.create!(creative: @creative, user: agent, shared_by: @user, permission: :write)

        result = Current.set(user: agent, agent_turn: { user: @user, task: task }) do
          CreativeUpdateService.new.call(id: @creative.id, parent_id: destination.id)
        end

        assert result[:pending_review]
        assert_nil @creative.reload.parent_id
        draft = CreativeChangeSet.find(result[:change_set_id])
        assert_equal destination.id, draft.creative_changes.find_by!(creative_id: @creative.id).after["parent_id"]
      end

      test "stores move progress propagation as a draft when a destination ancestor requires review" do
        review_root = Creative.create!(
          description: "Review root", user: @user,
          data: { "ai_write_policy" => "review" }
        )
        destination = Creative.create!(
          description: "Auto destination", user: @user, parent: review_root,
          data: { "ai_write_policy" => "auto" }
        )
        task, agent = review_agent_turn(review_root)
        CreativeShare.create!(creative: @creative, user: agent, shared_by: @user, permission: :write)

        result = Current.set(user: agent, agent_turn: { user: @user, task: task }) do
          CreativeUpdateService.new.call(id: @creative.id, parent_id: destination.id)
        end

        assert result[:pending_review], result.inspect
        assert_nil @creative.reload.parent_id
      end

      test "stores an approved slide's reopening edit as a draft when an ancestor requires review" do
        review_root = Creative.create!(description: "Review root", user: @user)
        task, agent = review_agent_turn(review_root)
        slide = approved_auto_slide(review_root, agent)

        result = Current.set(user: agent, agent_turn: { user: @user, task: task }) do
          CreativeUpdateService.new.call(id: slide.id, description: "Slide, as built")
        end

        assert result[:pending_review], result.inspect
        assert_equal 1.0, slide.reload.progress
        assert_equal 1.0, review_root.reload.progress
      end

      test "reopens an approved auto-policy slide immediately when no ancestor requires review" do
        root = Creative.create!(description: "Auto root", user: @user)
        task, agent = review_agent_turn(root)
        root.update!(data: root.data.merge("ai_write_policy" => "auto"))
        slide = approved_auto_slide(root, agent)

        result = Current.set(user: agent, agent_turn: { user: @user, task: task }) do
          CreativeUpdateService.new.call(id: slide.id, description: "Slide, as built")
        end

        assert result[:success], result.inspect
        assert_equal 0.0, slide.reload.progress
        assert_equal 0.0, root.reload.progress
      end

      test "updates description with plain text" do
        service = CreativeUpdateService.new

        result = service.call(
          id: @creative.id,
          description: "Plain text update"
        )

        assert result[:success]
        @creative.reload
        assert_equal "<p>Plain text update</p>", @creative.description
      end

      test "stores the updated description as Markdown-canonical" do
        service = CreativeUpdateService.new

        result = service.call(
          id: @creative.id,
          description: "# Updated\n\n- a\n- b"
        )

        assert result[:success], "Expected success but got: #{result[:error]}"
        @creative.reload
        assert_equal "markdown", @creative.data["content_type"]
        assert_equal "# Updated\n\n- a\n- b", @creative.data["markdown_source"]
        assert_includes @creative.description, "Updated</h1>"
        assert_includes @creative.description, "<li>a</li>"
      end

      test "tool description update forces the source editor over a prior rich preference" do
        @creative.update!(content_type_input: "markdown", markdown_source: "rich body", markdown_editor: "rich")
        assert_equal "rich", @creative.reload.data["editor"]

        service = CreativeUpdateService.new
        result = service.call(
          id: @creative.id,
          description: "| a | b |\n| - | - |\n| 1 | 2 |"
        )

        assert result[:success], "Expected success but got: #{result[:error]}"
        @creative.reload
        assert_equal "markdown", @creative.data["content_type"]
        assert_equal "source", @creative.data["editor"]
      end

      test "updates progress without a description change keeps Markdown source" do
        @creative.update!(content_type_input: "markdown", markdown_source: "# Keep me")
        assert_equal "markdown", @creative.reload.data["content_type"]

        service = CreativeUpdateService.new
        result = service.call(id: @creative.id, progress: 1.0)

        assert result[:success], "Expected success but got: #{result[:error]}"
        @creative.reload
        assert_in_delta 1.0, @creative.progress, 0.01
        assert_equal "markdown", @creative.data["content_type"]
        assert_equal "# Keep me", @creative.data["markdown_source"]
      end

      test "updates progress to 1.0 on leaf creative" do
        service = CreativeUpdateService.new

        result = service.call(
          id: @creative.id,
          progress: 1.0
        )

        assert result[:success]
        @creative.reload
        assert_in_delta 1.0, @creative.progress, 0.01
      end

      test "rejects partial progress update" do
        service = CreativeUpdateService.new

        result = service.call(
          id: @creative.id,
          progress: 0.75
        )

        assert result[:error].present?
        assert_match(/only progress of 1.0/i, result[:error])
        @creative.reload
        assert_in_delta 0.0, @creative.progress, 0.01
      end

      test "rejects progress update on parent creative" do
        child = Creative.create!(
          description: "<p>Child</p>",
          user: @user,
          parent: @creative
        )

        service = CreativeUpdateService.new

        result = service.call(
          id: @creative.id,
          progress: 1.0
        )

        assert result[:error].present?
        assert_match(/leaf/i, result[:error])
      end

      test "updates parent_id" do
        new_parent = Creative.create!(
          description: "<p>New parent</p>",
          user: @user
        )
        service = CreativeUpdateService.new

        result = service.call(
          id: @creative.id,
          parent_id: new_parent.id
        )

        assert result[:success]
        @creative.reload
        assert_equal new_parent.id, @creative.parent_id
      end

      test "rejects a destination parent without write permission" do
        other_user = User.create!(name: "Other Parent", email: "other_parent@example.com", password: "password123")
        new_parent = Creative.create!(description: "<p>Private parent</p>", user: other_user)

        result = CreativeUpdateService.new.call(id: @creative.id, parent_id: new_parent.id)

        assert_match(/permission/i, result[:error])
        assert_nil @creative.reload.parent_id
      end

      test "returns validation failures from the update" do
        service = CreativeUpdateService.new

        result = Creative.stub(:find_by, @creative) do
          @creative.stub(:save, false) do
            service.call(id: @creative.id, description: "Rejected by model")
          end
        end

        assert_match(/failed to update/i, result[:error])
      end

      test "returns error when creative not found" do
        service = CreativeUpdateService.new

        result = service.call(
          id: 999999,
          description: "Update nonexistent"
        )

        assert result[:error].present?
        assert_match(/not found/i, result[:error])
      end

      test "returns error when no write permission" do
        other_user = User.create!(name: "Other User", email: "other_update@example.com", password: "password123")
        other_creative = Creative.create!(
          description: "<p>Other's creative</p>",
          user: other_user
        )

        service = CreativeUpdateService.new

        result = service.call(
          id: other_creative.id,
          description: "Unauthorized update"
        )

        assert result[:error].present?
        assert_match(/permission/i, result[:error])
      end

      test "prevents circular parent reference" do
        child = Creative.create!(
          description: "<p>Child</p>",
          user: @user,
          parent: @creative
        )

        service = CreativeUpdateService.new

        result = service.call(
          id: @creative.id,
          parent_id: child.id
        )

        assert result[:error].present?
        assert_match(/descendant/i, result[:error])
      end

      test "strips leading and trailing whitespace from plain text description" do
        service = CreativeUpdateService.new

        result = service.call(
          id: @creative.id,
          description: "  Updated with spaces  "
        )

        assert result[:success]
        @creative.reload
        assert_equal "<p>Updated with spaces</p>", @creative.description
      end

      test "strips leading and trailing whitespace from HTML description" do
        service = CreativeUpdateService.new

        result = service.call(
          id: @creative.id,
          description: "  <p>Updated HTML with spaces</p>  "
        )

        assert result[:success]
        @creative.reload
        assert_equal "<p>Updated HTML with spaces</p>", @creative.description
      end

      test "strips newlines from description" do
        service = CreativeUpdateService.new

        result = service.call(
          id: @creative.id,
          description: "\nUpdated with newlines\n"
        )

        assert result[:success]
        @creative.reload
        assert_equal "<p>Updated with newlines</p>", @creative.description
      end

      test "does not change parent_id when parent_id is nil" do
        parent = Creative.create!(description: "<p>Parent</p>", user: @user)
        @creative.update!(parent: parent)

        service = CreativeUpdateService.new
        result = service.call(id: @creative.id, description: "<p>Updated</p>", parent_id: nil)

        assert result[:success]
        @creative.reload
        assert_equal parent.id, @creative.parent_id
      end

      test "does not change parent_id when parent_id is 0" do
        parent = Creative.create!(description: "<p>Parent</p>", user: @user)
        @creative.update!(parent: parent)

        service = CreativeUpdateService.new
        result = service.call(id: @creative.id, description: "<p>Updated</p>", parent_id: 0)

        assert result[:success]
        @creative.reload
        assert_equal parent.id, @creative.parent_id
      end

      test "returns error when parent_id is set to self" do
        service = CreativeUpdateService.new
        result = service.call(id: @creative.id, parent_id: @creative.id)

        assert result[:error].present?
        assert_match(/own parent/i, result[:error])
      end

      test "raises error when no current user" do
        Current.user = nil
        service = CreativeUpdateService.new

        assert_raises(RuntimeError) do
          service.call(id: @creative.id, description: "No user")
        end
      end

      private

      def review_agent_turn(creative)
        creative.update!(data: creative.data.merge("ai_write_policy" => "review"))
        agent = users(:ai_bot)
        CreativeShare.create!(creative: creative, user: agent, shared_by: @user, permission: :write)
        topic = Topic.create!(creative: creative, user: @user, name: "Review update")
        task = Task.create!(agent: agent, creative: creative, topic_id: topic.id, name: "Review", status: "running")
        [ task, agent ]
      end

      def approved_auto_slide(root, agent)
        deck = Creative.create!(
          description: "Deck", user: @user, parent: root,
          data: { "kind" => "deck", "ai_write_policy" => "auto" }
        )
        slide = Creative.create!(description: "Slide", user: @user, parent: deck)
        slide.update!(progress: 1.0)
        CreativeShare.create!(creative: slide, user: agent, shared_by: @user, permission: :write)
        assert slide.slide?
        assert_equal 1.0, root.reload.progress
        slide
      end
    end
  end
end
