require "test_helper"

module Collavre
  class CommentSnapshotRunOptionsTest < ActiveSupport::TestCase
    test "snapshot round trip preserves human overrides and AI audit options" do
      user = users(:one)
      creative = Creative.create!(user: user, description: "Snapshot options")
      options = { "model" => "paperclip/claude_local/opus", "reasoning_effort" => "max" }
      comments = [ user, users(:ai_bot) ].map do |author|
        creative.comments.create!(user: author, content: "Message", agent_run_options: options, skip_dispatch: true)
      end
      serializer = Object.new.extend(CommentSerializable)
      data = serializer.send(:serialize_comments, comments)
      assert_equal [ options, options ], data.map { |item| item["agent_run_options"] }
      snapshot = CommentSnapshot.create!(creative: creative, user: user, operation: "compress", comments_data: data)
      comments.each(&:destroy!)
      restored = CommentSnapshotRestoreService.new(snapshot: snapshot, user: user).call
      assert_equal [ options, options ], restored.map { |comment| comment.reload.agent_run_options }
      assert_equal [ user.id, users(:ai_bot).id ], restored.map(&:user_id)
    end

    test "snapshot round trip preserves quote anchors" do
      user = users(:one)
      creative = Creative.create!(user: user, description: "Snapshot anchors")
      anchors = [ { "kind" => "creative", "text" => "Snap", "ranges" => [ { "id" => creative.id, "start" => 0, "end" => 4 } ] } ]
      comment = creative.comments.create!(user: user, content: "> Snap", quoted_creative: creative,
                                          quote_anchors: anchors, skip_dispatch: true)
      data = Object.new.extend(CommentSerializable).send(:serialize_comments, [ comment ])
      assert_equal anchors, data.first["quote_anchors"]
      snapshot = CommentSnapshot.create!(creative: creative, user: user, operation: "compress", comments_data: data)
      comment.destroy!
      restored = CommentSnapshotRestoreService.new(snapshot: snapshot, user: user).call
      assert_equal anchors, restored.first.reload.quote_anchors
    end

    test "snapshot remaps all restored comment ranges and keeps external sources" do
      user = users(:one)
      creative = Creative.create!(user: user, description: "Snapshot comment anchors")
      first, second, external = %w[First Second External].map do |text|
        creative.comments.create!(user: user, content: text, skip_dispatch: true)
      end
      ranges = [ first, second, external ].map { |source| { "id" => source.id, "start" => 0, "end" => 3 } }
      anchors = [ { "kind" => "comment", "text" => "Fir Sec Ext", "ranges" => ranges } ]
      quote = creative.comments.create!(user: user, content: "> Fir Sec Ext", quoted_comment: first,
                                       quote_anchors: anchors, skip_dispatch: true)
      data = Object.new.extend(CommentSerializable).send(:serialize_comments, [ quote, first, second ])
      snapshot = CommentSnapshot.create!(creative: creative, user: user, operation: "compress", comments_data: data)
      [ quote, first, second ].each(&:destroy!)

      restored_quote, restored_first, restored_second = CommentSnapshotRestoreService.new(snapshot: snapshot, user: user).call
      expected = [ restored_first.id, restored_second.id, external.id ].zip(ranges).map { |id, range| range.merge("id" => id) }
      assert_equal restored_first.id, restored_quote.reload.quoted_comment_id
      assert_equal [ anchors.first.merge("ranges" => expected) ], restored_quote.quote_anchors
      assert_equal anchors, snapshot.reload.comments_data.first["quote_anchors"]
    end

    test "legacy snapshots without run options still restore" do
      user = users(:one)
      creative = Creative.create!(user: user, description: "Legacy snapshot")
      snapshot = CommentSnapshot.create!(creative: creative, user: user, operation: "merge",
                                        comments_data: [ { "id" => 1, "user_id" => user.id, "content" => "Legacy" } ])
      restored = CommentSnapshotRestoreService.new(snapshot: snapshot, user: user).call
      assert_nil restored.first.reload.agent_run_options
    end
  end
end
