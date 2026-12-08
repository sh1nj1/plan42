# frozen_string_literal: true

module Collavre
  class CommentSnapshotRestoreService
    class RestoreError < StandardError; end

    def initialize(snapshot:, user:)
      @snapshot = snapshot
      @user = user
    end

    def call
      ActiveRecord::Base.transaction do
        locked_snapshot = lock_snapshot

        if locked_snapshot.restored_at.present?
          raise RestoreError, I18n.t("collavre.comment_snapshots.already_restored")
        end

        validate_permission!(locked_snapshot)

        # Map original comments to their restored records for quote references.
        old_id_to_new = {}

        # First pass: recreate all comments without quoted_comment_id
        recreated = locked_snapshot.comments_data.map do |data|
          comment = recreate_comment(locked_snapshot, data)
          # Re-attach images if blob IDs were preserved in the snapshot
          if data["image_blob_ids"].present?
            blobs = ActiveStorage::Blob.where(id: data["image_blob_ids"])
            blobs.each { |blob| comment.images.attach(blob) }
          end
          old_id_to_new[data["id"]] = comment
          comment
        end

        locked_snapshot.comments_data.each { |data| restore_quote_references(data, old_id_to_new) }

        # Delete the result comment (the AI summary/merged comment)
        # Use nullify + delete to avoid cascading destruction of quoting_comments (P1 fix)
        if locked_snapshot.result_comment
          result = locked_snapshot.result_comment
          # Detach any comments that quote this result so they aren't cascade-deleted
          result.quoting_comments.update_all(quoted_comment_id: nil) # rubocop:disable Rails/SkipsModelValidations
          result.destroy
        end

        # Mark snapshot as restored
        locked_snapshot.update!(restored_at: Time.current)

        recreated
      end
    end

    private

    def restore_quote_references(data, old_id_to_new)
      comment = old_id_to_new.fetch(data["id"])
      quoted_comment = old_id_to_new[data["quoted_comment_id"]]
      comment.quoted_comment_id = quoted_comment.id if quoted_comment
      comment.quote_anchors = remap_quote_anchors(comment.quote_anchors, old_id_to_new)
      comment.update_columns(comment.changes.transform_values(&:last)) if comment.changed?
    end

    def remap_quote_anchors(anchors, old_id_to_new)
      anchors&.map do |anchor|
        next anchor unless anchor["kind"] == "comment"

        ranges = anchor["ranges"].map do |range|
          restored = old_id_to_new[range["id"]]
          restored ? range.merge("id" => restored.id) : range
        end
        anchor.merge("ranges" => ranges)
      end
    end

    def recreate_comment(snapshot, data)
      Comment.create!(
        creative_id: snapshot.creative_id,
        user_id: data["user_id"],
        topic_id: data["topic_id"],
        content: data["content"],
        private: data["private"] || false,
        quoted_text: data["quoted_text"],
        quoted_creative_id: Creative.exists?(id: data["quoted_creative_id"]) ? data["quoted_creative_id"] : nil,
        quote_anchors: data["quote_anchors"],
        review_type: data["review_type"],
        agent_run_options: data["agent_run_options"],
        skip_default_user: true
      )
    end

    # TopicMove locks topic -> snapshots. Match that order so restoration
    # cannot deadlock relocation while recreating comments.
    def lock_snapshot
      Topic.lock.find(@snapshot.topic_id) if @snapshot.topic_id
      CommentSnapshot.lock.find(@snapshot.id)
    end

    def validate_permission!(snapshot)
      creative = snapshot.creative
      unless creative.has_permission?(@user, :write)
        raise RestoreError, I18n.t("collavre.comment_snapshots.not_authorized")
      end
    end
  end
end
