# frozen_string_literal: true

# The "workflow" creative type is gone: rules now apply from any document
# connected as chat context. Former workflow creatives become plain documents,
# and their obsolete routing-mode settings are dropped. Rules keep their
# positions and every context connection is left untouched.
class RemoveWorkflowCreativeKind < ActiveRecord::Migration[8.1]
  def up
    Collavre::Creative.where("data->>'kind' = ?", "workflow").find_each do |creative|
      # Columns only: no callbacks, broadcasts or history for a data cleanup.
      creative.update_columns(data: creative.data.except("kind", "workflow"))
    end
  end

  def down
    # Plain documents are indistinguishable from former workflows; nothing to restore.
  end
end
