# frozen_string_literal: true

module Collavre
  module Creatives
    # Files an agent-attached blob in its own new child Creative, so the target
    # stays the one-line block it was instead of growing by a screenshot.
    # Used by the agent write paths (creative_attach_files_service and the
    # bearer upload endpoint); people dropping files in the editor still embed
    # into the Creative they are editing.
    class AttachmentChild
      def self.create!(parent:, blob:)
        new(parent, blob).create!
      end

      def initialize(parent, blob)
        # A linked Creative shows its origin's children.
        @parent = parent.effective_origin
        @blob = blob
      end

      def create!
        child = @parent.with_lock do
          Creative.create!(
            user: @parent.user, parent: @parent, description: description,
            sequence: next_sequence,
            # Keep the parent's rolled-up progress where it was: attaching a
            # file must not reopen a finished task.
            progress: @parent.progress,
            # Not a unit of work, so it does not fire child_added rules.
            bulk_imported: true
          )
        end
        Creative::RealtimeBroadcastable.broadcast_batch_created([ child ])
        child
      end

      private

      def next_sequence
        (@parent.children.maximum(:sequence) || -1) + 1
      end

      # Images and videos carry no visible name of their own, so the filename
      # is the block's title; a download link already shows it.
      def description
        node = @parent.attachment_node_html(@blob)
        return node unless @blob.content_type.to_s.start_with?("image/", "video/")

        "<p>#{ERB::Util.html_escape(@blob.filename.to_s)}</p>#{node}"
      end
    end
  end
end
