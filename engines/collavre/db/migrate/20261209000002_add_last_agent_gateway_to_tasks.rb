# frozen_string_literal: true

class AddLastAgentGatewayToTasks < ActiveRecord::Migration[8.1]
  def change
    # Display only: the gateway the task's most recent call ran on.
    add_column :tasks, :last_agent_gateway_id, :bigint
    add_index :tasks, :last_agent_gateway_id
  end
end
