# frozen_string_literal: true

class AddTokenLeaseToGithubAccounts < ActiveRecord::Migration[8.1]
  def change
    change_table :github_accounts, bulk: true do |t|
      # Until when a token lent to local git / gh may still be in use.
      t.datetime :token_leased_until
      t.datetime :token_rotated_at
      # GitHub no longer accepts the token (revoked, or rotation found it gone).
      t.datetime :token_revoked_at
      t.index :token_leased_until
    end
  end
end
