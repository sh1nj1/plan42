class AddOwnerDelegationToGithubRepositoryLinks < ActiveRecord::Migration[8.1]
  def change
    add_column :github_repository_links, :owner_delegation_enabled, :boolean, default: false, null: false
  end
end
