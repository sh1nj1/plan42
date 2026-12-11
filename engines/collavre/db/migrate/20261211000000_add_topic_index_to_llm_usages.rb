# frozen_string_literal: true

class AddTopicIndexToLlmUsages < ActiveRecord::Migration[8.1]
  def change
    add_index :llm_usages, [ :topic_id, :occurred_at ]
  end
end
