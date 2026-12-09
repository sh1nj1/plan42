# frozen_string_literal: true

class AddRuntimeToLlmUsages < ActiveRecord::Migration[8.1]
  def change
    # Which gateway and engine actually ran each call. No foreign key, like the
    # table's other references: usage history must outlive a deleted gateway.
    add_column :llm_usages, :agent_gateway_id, :bigint
    add_column :llm_usages, :runtime_engine, :string
    add_column :llm_usages, :runtime_engine_version, :string
    add_index :llm_usages, :agent_gateway_id
  end
end
