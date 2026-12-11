require "test_helper"

module Collavre
  module Tools
    class CreativeCreateServiceTest < ActiveSupport::TestCase
      include ActiveJob::TestHelper

      setup do
        @user = User.create!(name: "Test User", email: "test_create@example.com", password: "password123")
        Current.user = @user
        @original_adapter = ActiveJob::Base.queue_adapter
        ActiveJob::Base.queue_adapter = :test
        @parent_creative = Creative.create!(
          description: "<p>Parent Creative</p>",
          user: @user
        )
      end

      teardown do
        Current.user = nil
        ActiveJob::Base.queue_adapter = @original_adapter
      end

      test "create rolls back when a split child fails validation" do
        markdown = "Title\nFirst child\n## \nAlpha\nBeta\nGamma\nDelta"

        result = nil
        assert_no_difference("Creative.count") do
          result = CreativeCreateService.new.call(parent_id: @parent_creative.id, description: markdown)
        end

        assert_equal I18n.t("collavre.tools.creative_block_split.child_save_failed"), result[:error]
        assert_not_empty result[:details]
      end

      test "create refuses a split across a multiline link in the title" do
        markdown = "See [the guide](\nhttps://example.com/guide\n)\nMore details\nAnother line\nLast line"

        result = nil
        assert_no_difference("Creative.count") do
          result = CreativeCreateService.new.call(parent_id: @parent_creative.id, description: markdown)
        end

        assert_equal I18n.t("collavre.tools.creative_block_split.title_required", max: 100), result[:error]
        assert_equal @parent_creative.id, result[:id]
      end

      test "creates a creative with plain text description" do
        service = CreativeCreateService.new

        result = service.call(
          parent_id: @parent_creative.id,
          description: "New task item"
        )

        assert result[:success], "Expected success but got: #{result[:error]}"
        assert result[:id].present?

        creative = Creative.find(result[:id])
        assert_equal "<p>New task item</p>", creative.description
        assert_equal @parent_creative.id, creative.parent_id
        assert_equal 0, creative.progress
      end

      test "create preserves multiline inline Markdown in an automatically split body" do
        markdown = <<~MD
          Example
          See [the guide](
          https://example.com/guide
          )
          A *multiline
          emphasis*.
        MD

        result = CreativeCreateService.new.call(parent_id: @parent_creative.id, description: markdown)

        assert result[:success], result.inspect
        assert result[:split]
        child = Creative.find(result[:id]).children.sole
        fragment = Nokogiri::HTML.fragment(child.description)
        assert_equal "https://example.com/guide", fragment.at_css("a")["href"]
        assert_equal "the guide", fragment.at_css("a").text
        assert_equal "multiline emphasis", fragment.at_css("em").inner_html.gsub(/<br>\s*/, " ")
      end

      test "create preserves an HTML table in an automatically split body" do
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

        result = CreativeCreateService.new.call(parent_id: @parent_creative.id, description: markdown)

        assert result[:success], result.inspect
        assert result[:split]
        title = Creative.find(result[:id])
        assert_equal "<p>Example</p>", title.description
        children = title.children.order(:sequence).to_a
        assert_equal 2, children.size
        table = Nokogiri::HTML.fragment(children.first.description)
        assert_equal [ "First", "Second" ], table.css("table tr td").map(&:text)
        assert_equal "First", table.at_css("td strong").text
        assert_equal "After the table.", Collavre::HtmlText.plain(children.last.description)
      end

      test "create preserves image definitions inside fenced code in an automatically split body" do
        code = "[example]: data:image/png;base64,AAAA\n```\n[other]: <data:image/png;base64,BBBB>\n"
        markdown = "Example\n\n````markdown\n# Reference example\n#{code}````\n\nAfter the code."

        result = CreativeCreateService.new.call(parent_id: @parent_creative.id, description: markdown)

        assert result[:success], result.inspect
        assert result[:split]
        children = Creative.find(result[:id]).children.order(:sequence).to_a
        assert_equal 2, children.size
        assert_equal "# Reference example\n#{code}", Nokogiri::HTML.fragment(children.first.description).at_css("pre > code.language-markdown").text
        assert_equal "After the code.", Collavre::HtmlText.plain(children.last.description)
      end

      test "create preserves a quoted code block in an automatically split body" do
        code = "if ready\n  first\n  second\nend\n"
        quote = ("```ruby\n" + code + "```\n").lines.map { |line| "> #{line}" }.join
        markdown = "Example\n\n#{quote}\nAfter the code."

        result = CreativeCreateService.new.call(parent_id: @parent_creative.id, description: markdown)

        assert result[:success], result.inspect
        assert result[:split]
        children = Creative.find(result[:id]).children.order(:sequence).to_a
        assert_equal 2, children.size
        assert_equal code, Nokogiri::HTML.fragment(children.first.description).at_css("blockquote pre > code").text
        assert_equal "After the code.", Collavre::HtmlText.plain(children.last.description)
      end

      test "create preserves a standalone fenced example with shorter inner fences" do
        code = "```ruby\nif ready\n  first\nend\n```\n"
        markdown = "````markdown\n#{code}`````\n"

        result = CreativeCreateService.new.call(parent_id: @parent_creative.id, description: markdown)

        assert result[:success], result.inspect
        assert_not result[:split]
        creative = Creative.find(result[:id])
        assert_equal markdown, creative.data["markdown_source"]
        assert_equal code, Nokogiri::HTML.fragment(creative.description).at_css("pre > code").text
        assert_empty creative.children
      end

      test "create preserves a standalone code fence without a closing fence" do
        code = ("  puts '<done>'\n" * 5) + "end\n"
        markdown = "```ruby\n#{code}"

        result = CreativeCreateService.new.call(parent_id: @parent_creative.id, description: markdown)

        assert result[:success], result.inspect
        assert_not result[:split]
        creative = Creative.find(result[:id])
        assert_equal markdown, creative.data["markdown_source"]
        assert_equal code, Nokogiri::HTML.fragment(creative.description).at_css("pre > code").text
        assert_empty creative.children
      end

      test "create preserves indented code in an automatically split body" do
        code = "if ready\n  first\n\n  second\n  puts '<done>'\n[example]: data:image/png;base64,example\nend\n"
        indented = code.lines.map { |line| line == "\n" ? line : "    #{line}" }.join
        markdown = "Example\n\n#{indented}\nAfter the code."

        result = CreativeCreateService.new.call(parent_id: @parent_creative.id, description: markdown)

        assert result[:success], result.inspect
        assert result[:split]
        title = Creative.find(result[:id])
        assert_equal "<p>Example</p>", title.description
        children = title.children.order(:sequence).to_a
        assert_equal 2, children.size
        assert_equal code, Nokogiri::HTML.fragment(children.first.description).at_css("pre > code").text
        assert_equal "After the code.", Collavre::HtmlText.plain(children.last.description)
      end

      test "create preserves a standalone indented code block" do
        code = "if ready\n  first\n  second\n  third\n  fourth\nend\n"
        markdown = code.lines.map { |line| "    #{line}" }.join

        result = CreativeCreateService.new.call(parent_id: @parent_creative.id, description: markdown)

        assert result[:success], result.inspect
        assert_not result[:split]
        creative = Creative.find(result[:id])
        assert_equal markdown, creative.data["markdown_source"]
        assert_equal code, Nokogiri::HTML.fragment(creative.description).at_css("pre > code").text
        assert_empty creative.children
      end

      LONG_DOC = <<~MD
        # Gateway beacon design

        Shows whether the gateway is connected.

        ## States
        - connected
        - reconnecting

        ## Colors
        | state | color |
        | --- | --- |
        | connected | green |

        ```js
        beacon.set("green")
        ```
      MD

      test "content longer than one block keeps its first line as the title and files the rest as children" do
        sibling = Creative.create!(description: "<p>Sibling</p>", user: @user, parent: @parent_creative)

        result = CreativeCreateService.new.call(parent_id: @parent_creative.id, description: LONG_DOC, after_id: sibling.id)

        assert result[:success], result.inspect
        assert result[:split]
        assert_equal I18n.t("collavre.tools.creative_block_split.note"), result[:note]
        title = Creative.find(result[:id])
        assert_equal "<p>Gateway beacon design</p>", title.description
        assert_equal @parent_creative.id, title.parent_id
        assert_equal [ sibling.id, title.id ], @parent_creative.children.order(:sequence).pluck(:id)
        top = title.children.order(:sequence).to_a
        assert_equal [ "Shows whether the gateway is connected.", "States", "Colors" ],
                     top.map { |c| Collavre::HtmlText.plain(c.description) }
        assert_equal 2, top[1].children.count
        assert_equal 2, top[2].children.count
        assert_includes top[2].children.order(:sequence).first.description, "<table>"
        assert_includes top[2].children.order(:sequence).last.description, "<pre>"
        assert_equal title.self_and_descendants.count - 1, result[:children].size
        assert_equal top.first.id, result[:children].first[:id]
        assert_equal title.id, result[:children].first[:parent_id]
        assert(title.descendants.all? { |c| c.user_id == @user.id })
      end

      test "split preserves document-wide references in the title, body and table" do
        markdown = <<~MD
          # [Guide][docs]

          See [docs].
          ![Diagram][image]

          | Link |
          | --- |
          | [docs][] |

          ```markdown
          [docs]: https://example.com/code
          ```

          [docs]: https://example.com/guide
            "Reference title"
          [image]:
            <https://example.com/diagram.png>
        MD
        result = CreativeCreateService.new.call(parent_id: @parent_creative.id, description: markdown)

        assert result[:split], result.inspect
        title = Creative.find(result[:id])
        assert_includes title.description, 'href="https://example.com/guide"'
        assert_includes title.description, 'title="Reference title"'
        children = title.children.order(:sequence).pluck(:description)
        assert_equal 4, children.size, children.inspect
        assert_includes children[0], 'href="https://example.com/guide"'
        assert_includes children[1], 'src="https://example.com/diagram.png"'
        assert_includes children[2], 'href="https://example.com/guide"'
        assert_includes children[3], '[docs]: https://example.com/code'
        assert_equal 4, result[:children].size
      end

      test "split children take the new block's progress" do
        result = CreativeCreateService.new.call(parent_id: @parent_creative.id, description: LONG_DOC, progress: 1.0)

        title = Creative.find(result[:id])
        assert_equal 1.0, title.progress
        assert(title.descendants.all? { |c| c.progress == 1.0 })
      end

      test "a short block is stored whole" do
        result = CreativeCreateService.new.call(parent_id: @parent_creative.id, description: "Title\n\n- a\n- b")

        assert result[:success], result.inspect
        assert_nil result[:split]
        assert_empty Creative.find(result[:id]).children
      end

      test "a single long code block is stored whole" do
        code = "```ruby\n#{(1..12).map { |i| "puts #{i}" }.join("\n")}\n```"

        result = CreativeCreateService.new.call(parent_id: @parent_creative.id, description: code)

        assert result[:success], result.inspect
        assert_nil result[:split]
        assert_empty Creative.find(result[:id]).children
      end

      test "long content whose first line is not a title is refused and creates nothing" do
        long_first = "#{"word " * 30}\n#{(1..6).map { |i| "line #{i}" }.join("\n")}"

        assert_no_difference -> { Creative.count } do
          result = CreativeCreateService.new.call(parent_id: @parent_creative.id, description: long_first)

          assert_nil result[:success]
          assert_equal I18n.t("collavre.tools.creative_block_split.title_required", max: 100), result[:error]
          assert_equal @parent_creative.id, result[:id]
        end
      end

      test "a split create that fails to save rolls back" do
        assert_no_difference -> { Creative.count } do
          result = CreativeCreateService.new.call(parent_id: @parent_creative.id, description: LONG_DOC, progress: 5)

          assert_equal "Failed to create Creative", result[:error]
        end
      end

      test "a long create under review policy is drafted as a whole tree" do
        task, agent = review_agent_turn(@parent_creative)

        result = Current.set(user: agent, agent_turn: { user: @user, task: task }) do
          CreativeCreateService.new.call(parent_id: @parent_creative.id, description: LONG_DOC)
        end

        assert result[:pending_review], result.inspect
        assert_empty @parent_creative.children
        assert_operator CreativeChangeSet.find(result[:change_set_id]).creative_changes.where("creative_id < 0").count, :>, 5
      end

      test "stores a direct agent create as a draft under review policy" do
        task, agent = review_agent_turn(@parent_creative)

        result = Current.set(user: agent, agent_turn: { user: @user, task: task }) do
          CreativeCreateService.new.call(parent_id: @parent_creative.id, description: "Proposed")
        end

        assert result[:pending_review], result.inspect
        assert_not @parent_creative.children.where("description LIKE ?", "%Proposed%").exists?
        assert CreativeChangeSet.find(result[:change_set_id]).creative_changes.where("creative_id < 0").exists?
      end

      test "stores sibling resequencing as a draft when the sibling requires review" do
        sibling = Creative.create!(
          description: "Protected sibling", user: @user, parent: @parent_creative,
          data: { "ai_write_policy" => "review" }
        )
        task, agent = agent_turn(@parent_creative)

        result = Current.set(user: agent, agent_turn: { user: @user, task: task }) do
          CreativeCreateService.new.call(
            parent_id: @parent_creative.id, description: "Before sibling", before_id: sibling.id
          )
        end

        assert result[:pending_review], result.inspect
        assert_not @parent_creative.children.where("description LIKE ?", "%Before sibling%").exists?
        assert_equal 0, sibling.reload.sequence
      end

      test "stores parent progress propagation as a draft when an ancestor requires review" do
        review_root = Creative.create!(
          description: "Review root", user: @user,
          data: { "ai_write_policy" => "review" }
        )
        @parent_creative.update!(
          parent: review_root,
          data: @parent_creative.data.merge("ai_write_policy" => "auto")
        )
        task, agent = agent_turn(review_root)

        result = Current.set(user: agent, agent_turn: { user: @user, task: task }) do
          CreativeCreateService.new.call(parent_id: @parent_creative.id, description: "Proposed child")
        end

        assert result[:pending_review], result.inspect
        assert_not @parent_creative.children.where("description LIKE ?", "%Proposed child%").exists?
      end

      test "stores the description as Markdown-canonical" do
        service = CreativeCreateService.new

        result = service.call(
          parent_id: @parent_creative.id,
          description: "New task item"
        )

        assert result[:success]
        creative = Creative.find(result[:id])
        assert_equal "markdown", creative.data["content_type"]
        assert_equal "New task item", creative.data["markdown_source"]
        # Tool/MCP writes default to the advanced (source) editing surface.
        assert_equal "source", creative.data["editor"]
      end

      test "renders Markdown formatting in the description" do
        service = CreativeCreateService.new

        result = service.call(
          parent_id: @parent_creative.id,
          description: "# Heading\n\n- one\n- two\n\n**bold** text"
        )

        assert result[:success], "Expected success but got: #{result[:error]}"
        creative = Creative.find(result[:id])
        assert_includes creative.description, "Heading</h1>"
        assert_includes creative.description, "<li>one</li>"
        assert_includes creative.description, "<li>two</li>"
        assert_includes creative.description, "<strong>bold</strong>"
        assert_equal "# Heading\n\n- one\n- two\n\n**bold** text", creative.data["markdown_source"]
      end

      test "passes raw HTML through (backward compatible)" do
        service = CreativeCreateService.new

        result = service.call(
          parent_id: @parent_creative.id,
          description: "<p>HTML <strong>formatted</strong> content</p>"
        )

        assert result[:success]
        creative = Creative.find(result[:id])
        assert_equal "<p>HTML <strong>formatted</strong> content</p>", creative.description
      end

      test "creates a creative with progress" do
        service = CreativeCreateService.new

        result = service.call(
          parent_id: @parent_creative.id,
          description: "Task at 50%",
          progress: 0.5
        )

        assert result[:success]
        creative = Creative.find(result[:id])
        assert_in_delta 0.5, creative.progress, 0.01
      end

      test "creates a root creative when no parent_id" do
        service = CreativeCreateService.new

        result = service.call(description: "Root level task")

        assert result[:success]
        creative = Creative.find(result[:id])
        assert_nil creative.parent_id
        assert_equal @user, creative.user
      end

      test "records sibling resequencing when inserting before a sibling" do
        Collavre::CreativeChangeSet.destroy_all
        Current.reset
        first = Creative.create!(description: "First", user: @user, parent: @parent_creative, sequence: 0)
        second = Creative.create!(description: "Second", user: @user, parent: @parent_creative, sequence: 1)
        Current.user = @user

        result = CreativeCreateService.new.call(
          parent_id: @parent_creative.id,
          description: "Inserted",
          before_id: second.id
        )

        assert result[:success]
        created = Creative.find(result.fetch(:id))
        changes = CreativeChangeSet.sole.creative_changes.index_by(&:creative_id)
        assert_equal [ created.id, second.id ].sort, changes.keys.sort
        assert_equal "create", changes.fetch(created.id).operation
        assert_equal 1, changes.fetch(created.id).after.fetch("sequence")
        assert_equal [ 2, 1 ], [ created, second ].map { |creative| creative.reload.revision }
        assert_equal 0, first.reload.revision
      end

      test "returns error when parent not found" do
        service = CreativeCreateService.new

        result = service.call(
          parent_id: 999999,
          description: "Orphan task"
        )

        assert result[:error].present?
        assert_match(/not found/i, result[:error])
      end

      test "returns error when no write permission on parent" do
        other_user = User.create!(name: "Other User", email: "other_create@example.com", password: "password123")
        other_creative = Creative.create!(
          description: "<p>Other user's creative</p>",
          user: other_user
        )

        service = CreativeCreateService.new

        result = service.call(
          parent_id: other_creative.id,
          description: "Unauthorized task"
        )

        assert result[:error].present?
        assert_match(/permission/i, result[:error])
      end

      test "strips leading and trailing whitespace from plain text description" do
        service = CreativeCreateService.new

        result = service.call(
          parent_id: @parent_creative.id,
          description: "  New task with spaces  "
        )

        assert result[:success]
        creative = Creative.find(result[:id])
        assert_equal "<p>New task with spaces</p>", creative.description
      end

      test "strips leading and trailing whitespace from HTML description" do
        service = CreativeCreateService.new

        result = service.call(
          parent_id: @parent_creative.id,
          description: "  <p>HTML with spaces</p>  "
        )

        assert result[:success]
        creative = Creative.find(result[:id])
        assert_equal "<p>HTML with spaces</p>", creative.description
      end

      test "strips newlines from description" do
        service = CreativeCreateService.new

        result = service.call(
          parent_id: @parent_creative.id,
          description: "\nNew task with newlines\n"
        )

        assert result[:success]
        creative = Creative.find(result[:id])
        assert_equal "<p>New task with newlines</p>", creative.description
      end

      test "enqueues broadcast job after create" do
        service = CreativeCreateService.new

        assert_enqueued_with(job: CreativeBroadcastJob) do
          result = service.call(
            parent_id: @parent_creative.id,
            description: "Broadcast test"
          )
          assert result[:success]
        end
      end

      test "raises error when no current user" do
        Current.user = nil
        service = CreativeCreateService.new

        assert_raises(RuntimeError) do
          service.call(description: "No user task")
        end
      end

      private

      def review_agent_turn(creative)
        creative.update!(data: creative.data.merge("ai_write_policy" => "review"))
        agent_turn(creative)
      end

      def agent_turn(creative)
        agent = users(:ai_bot)
        perform_enqueued_jobs(only: PermissionCacheJob) do
          CreativeShare.create!(creative: creative, user: agent, shared_by: @user, permission: :write)
        end
        topic = Topic.create!(creative: creative, user: @user, name: "Review create")
        task = Task.create!(agent: agent, creative: creative, topic_id: topic.id, name: "Review", status: "running")
        [ task, agent ]
      end
    end
  end
end
