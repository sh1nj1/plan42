# frozen_string_literal: true

class AddRetiredTokensToGithubAccounts < ActiveRecord::Migration[8.1]
  def change
    change_table :github_accounts, bulk: true do |t|
      # Lent tokens replaced by a new OAuth login, kept (encrypted) until
      # TokenRotation revokes them at GitHub once their lease has run out.
      t.text :retired_tokens
      # Earliest moment one of the retired tokens is due for revocation.
      t.datetime :retired_tokens_due_at
      t.index :retired_tokens_due_at
    end
  end
end
