# frozen_string_literal: true

# Repeat-loop state (`/keep`, the keep MCP tool, Drop Trigger and, later,
# rule `run.until_done`) moves out of `creatives.data["trigger"]["loop"]` into
# one row per run, keyed by topic, so several topics of one creative can loop
# independently. `config` holds the loop's full config Hash (the LoopState
# contract); the typed columns mirror it for queries and display.
class CreateCollavreLoopRuns < ActiveRecord::Migration[8.1]
  def change
    create_table :collavre_loop_runs do |t|
      t.references :topic, null: false, foreign_key: { on_delete: :cascade }
      t.references :creative, null: false, foreign_key: { on_delete: :cascade }
      t.string :source, null: false
      # Mirrors of config ids, not foreign keys: the config may keep naming a
      # rule or agent that was deleted later (readers re-check it).
      t.bigint :rule_id, index: true
      t.bigint :agent_id, index: true
      t.string :state, null: false
      t.integer :iteration, null: false, default: 0
      t.integer :max, null: false, default: 10
      t.integer :cooldown, null: false, default: 10
      t.integer :generation
      t.bigint :current_comment_id
      t.text :goal
      t.json :config, null: false, default: {}
      t.json :queued_dispatches
      t.json :recovery
      # Set when the run is cleared or superseded. Archived rows keep the
      # topic's keep generations monotonic.
      t.datetime :archived_at
      t.timestamps
    end

    # At most one live (non-archived) run per topic.
    add_index :collavre_loop_runs, :topic_id, unique: true, where: "archived_at IS NULL",
              name: "index_collavre_loop_runs_one_live_per_topic"
    add_index :collavre_loop_runs, [ :source, :state ], where: "archived_at IS NULL",
              name: "index_collavre_loop_runs_live_on_source_and_state"
  end
end
