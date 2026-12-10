class AddInlineThreadsToComments < ActiveRecord::Migration[8.0]
  def change
    # An inline thread hangs off one block of a chat message: quoted_comment_id
    # names the message and inline_anchor the block ("ul1/li2:1a2b3c4d" — the
    # block's path in the rendered markdown plus a hash of its text).
    add_column :comments, :inline_anchor, :string
    # The anchor follows the block as the message is edited, so it cannot name
    # the thread: inline_root_id (the id of the thread's first comment) does.
    add_column :comments, :inline_root_id, :integer
    # On a review request: the version of the message it was asked about.
    add_column :comments, :inline_base_version_id, :integer
    add_index :comments, [ :quoted_comment_id, :inline_anchor ], name: "index_comments_on_inline_thread"

    # A revision proposed in an inline thread stays an unselected version until
    # the user applies it. base_version_id is the version it was written
    # against, proposal_comment_id the thread reply that shows its diff.
    # applied_at / rejected_at record the decision, so a proposal that was
    # applied keeps saying so after the message moves on to a later version.
    add_column :comment_versions, :base_version_id, :integer
    add_column :comment_versions, :proposal_comment_id, :integer
    add_column :comment_versions, :applied_at, :datetime
    add_column :comment_versions, :rejected_at, :datetime
    add_index :comment_versions, :proposal_comment_id
  end
end
