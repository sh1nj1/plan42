# frozen_string_literal: true

require "test_helper"

module Collavre
  module Tools
    class CreativeAttachFilesServiceTest < ActiveSupport::TestCase
      setup do
        @user = users(:one)
        Current.user = @user
        @creative = Creative.create!(description: "<p>x</p>", user: @user)
      end

      teardown do
        Current.user = nil
      end

      test "files each attachment in its own child creative and returns authorized URLs" do
        result = CreativeAttachFilesService.new.call(
          creative_id: @creative.id,
          files: [
            { "filename" => "notes.md", "content" => "# Hello", "content_type" => "text/markdown" },
            { "filename" => "data.txt", "content" => "alpha" }
          ]
        )

        assert result[:success], result.inspect
        assert_equal 2, result[:attachments].length
        assert_equal "notes.md", result[:attachments][0][:filename]
        assert_match %r{\A/rails/active_storage/blobs/proxy/[^/]+/notes\.md\z}, result[:attachments][0][:url]

        assert_equal I18n.t("collavre.tools.creative_attachment_child.note"), result[:note]
        @creative.reload
        assert_equal "<p>x</p>", @creative.description
        assert_empty @creative.files
        children = @creative.children.order(:sequence).to_a
        assert_equal children.map(&:id), result[:attachments].map { |a| a[:creative_id] }
        result[:attachments].zip(children).each do |a, child|
          assert_includes child.description, a[:signed_id]
          assert_equal [ a[:signed_id] ], child.files.map { |f| f.blob.signed_id }
        end
      end

      test "an attachment is not work: the task still completes and its file can be removed" do
        result = CreativeAttachFilesService.new.call(
          creative_id: @creative.id, files: [ { "filename" => "report.pdf", "content" => "pdf" } ]
        )
        attachment = result[:attachments].sole
        child = Creative.find(attachment[:creative_id])
        assert_equal "attachment", child.creative_type
        assert_not child.counts_toward_progress?

        done = CreativeUpdateService.new.call(id: @creative.id, progress: 1.0)
        assert done[:success], done.inspect
        assert_equal 1.0, @creative.reload.progress

        removed = CreativeRemoveAttachmentService.new.call(creative_id: child.id, signed_id: attachment[:signed_id])
        assert removed[:success], removed.inspect
        assert_equal "<p>report.pdf</p>", child.reload.description
        assert_empty child.files
        assert_equal 1.0, @creative.reload.progress
      end

      test "an attachment does not hold back a parent whose work children are done" do
        work = Creative.create!(description: "<p>step</p>", user: @user, parent: @creative)
        CreativeAttachFilesService.new.call(
          creative_id: @creative.id, files: [ { "filename" => "shot.svg", "content" => "<svg/>" } ]
        )

        work.update!(progress: 1.0)

        assert_equal 1.0, @creative.reload.progress
      end

      test "stores a direct agent attachment as a draft under review policy" do
        task, agent = review_agent_turn(@creative)

        result = Current.set(user: agent, agent_turn: { user: @user, task: task }) do
          CreativeAttachFilesService.new.call(
            creative_id: @creative.id,
            files: [ { "filename" => "proposal.txt", "content" => "draft" } ]
          )
        end

        assert result[:pending_review]
        assert_equal 0, @creative.reload.files.count
        draft = CreativeChangeSet.find(result[:change_set_id])
        change = draft.creative_changes.sole
        retained_blob = change.history_file_attachments.sole.blob

        applied = Creatives::ChangeSetApplyService.new(source: draft, user: @user, mode: :draft).call

        assert_equal :applied, applied.status
        assert_equal "<p>x</p>", @creative.reload.description
        child = @creative.children.sole
        assert_equal retained_blob.id, child.files.blobs.sole.id
        assert_includes child.description, retained_blob.signed_id
      end

      test "rejects when user lacks write permission" do
        Current.user = users(:two)
        # creative owned by users(:one); users(:two) is non-admin with no share
        creative = Creative.create!(description: "<p>x</p>", user: users(:three))
        Current.user = users(:two)

        result = CreativeAttachFilesService.new.call(
          creative_id: creative.id,
          files: [ { "filename" => "a.txt", "content" => "x" } ]
        )

        assert_nil result[:success]
        assert_match(/permission/i, result[:error])
        assert_equal 0, creative.reload.files.count
      end

      test "returns error when creative not found" do
        result = CreativeAttachFilesService.new.call(
          creative_id: 9_999_999,
          files: [ { "filename" => "a.txt", "content" => "x" } ]
        )
        assert_match(/not found/i, result[:error])
      end

      test "files the child under the effective origin when given a linked creative" do
        # Agents often operate on the visible linked row id. A linked row shows
        # its origin's children, so the child holding the file goes there.
        origin = @creative
        linked = Creative.create!(origin: origin, user: @user)

        result = CreativeAttachFilesService.new.call(
          creative_id: linked.id,
          files: [ { "filename" => "notes.md", "content" => "# Hi", "content_type" => "text/markdown" } ]
        )

        assert result[:success], result.inspect
        sid = result[:attachments][0][:signed_id]
        child = origin.children.sole
        assert_equal child.id, result[:attachments][0][:creative_id]
        assert_equal "<p>x</p>", origin.reload.description
        assert_includes child.description, sid
        assert_includes child.files.map { |f| f.blob.signed_id }, sid
        assert_empty linked.children
      end

      test "returns error when no files provided" do
        result = CreativeAttachFilesService.new.call(creative_id: @creative.id, files: [])
        assert_nil result[:success]
        assert_match(/no files/i, result[:error])
      end

      test "rejects a GitHub-synced creative and creates no orphan blob" do
        # GitHub-synced creatives reject description changes, so embedding would
        # raise and orphan the freshly-created blobs. Reject before creating any.
        creative = Creative.create!(
          description: "<p>synced</p>", user: @user,
          data: { "source" => { "type" => "github_markdown" } }
        )
        assert_no_difference -> { ActiveStorage::Blob.count } do
          result = CreativeAttachFilesService.new.call(
            creative_id: creative.id,
            files: [ { "filename" => "notes.md", "content" => "# Hi" } ]
          )
          assert_nil result[:success]
          assert_match(/github/i, result[:error])
        end
        assert_not_includes creative.reload.description.to_s, "notes.md"
      end

      test "returns error when a file is missing a filename" do
        result = CreativeAttachFilesService.new.call(
          creative_id: @creative.id,
          files: [ { "content" => "x" } ]
        )
        assert_nil result[:success]
        assert_match(/filename/i, result[:error])
      end

      test "creates no orphan blob when a later file is missing a filename" do
        # A valid first entry followed by a blank-filename entry must not leave
        # the first blob orphaned: validate the whole payload before uploading any.
        assert_no_difference -> { ActiveStorage::Blob.count } do
          result = CreativeAttachFilesService.new.call(
            creative_id: @creative.id,
            files: [
              { "filename" => "notes.md", "content" => "# Hi" },
              { "content" => "no name" }
            ]
          )
          assert_nil result[:success]
          assert_match(/filename/i, result[:error])
        end
        assert_not_includes @creative.reload.description.to_s, "notes.md"
      end

      private

      def review_agent_turn(creative)
        creative.update!(data: creative.data.merge("ai_write_policy" => "review"))
        agent = users(:ai_bot)
        share = CreativeShare.find_or_initialize_by(creative: creative, user: agent)
        share.update!(shared_by: @user, permission: :write)
        topic = Topic.create!(creative: creative, user: @user, name: "Review attachment")
        task = Task.create!(agent: agent, creative: creative, topic_id: topic.id, name: "Review", status: "running")
        [ task, agent ]
      end
    end
  end
end
