# frozen_string_literal: true

class AddAgentAccessEnabledToGithubAccounts < ActiveRecord::Migration[8.1]
  def change
    add_column :github_accounts, :agent_access_enabled, :boolean, default: false, null: false
  end
end
