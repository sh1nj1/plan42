# frozen_string_literal: true

# The root tree query filters by owner and parent and orders by sequence
# (`WHERE user_id = ? AND parent_id IS NULL ORDER BY sequence`). With only the
# single-column indexes the planner picks one of them: parent_id scans every
# user's roots, user_id scans every creative the user owns and then sorts.
# The composite index answers it with one range seek in sequence order. It
# also covers plain user_id lookups, so the single-column index is dropped.
class AddUserParentSequenceIndexToCreatives < ActiveRecord::Migration[8.1]
  def change
    add_index :creatives, [ :user_id, :parent_id, :sequence ], name: "index_creatives_on_user_parent_sequence"
    remove_index :creatives, :user_id, name: "index_creatives_on_user_id"
  end
end
