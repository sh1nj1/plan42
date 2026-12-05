module CollavreGithub
  class Account < ApplicationRecord
    self.table_name = "github_accounts"

    # A token lent to local git / gh is usable for LEASE_DURATION after the
    # last grant, but leases of one token value never extend past
    # MAX_LEASE_SPAN after it was first lent. ROTATION_GRACE after the lease
    # ends the token is reset (TokenRotation). A grant that finds the lease
    # exhausted, or the rotation overdue, resets the token itself before
    # lending, so no grant hands out a token older than MAX_LEASE_SPAN.
    LEASE_DURATION = 30.minutes
    ROTATION_GRACE = 10.minutes
    MAX_LEASE_SPAN = 2.hours

    belongs_to :user, class_name: "::User"
    has_many :repository_links, class_name: "CollavreGithub::RepositoryLink",
             foreign_key: :github_account_id, dependent: :destroy

    serialize :retired_tokens, coder: JSON
    encrypts :token, deterministic: false
    encrypts :retired_tokens, deterministic: false

    scope :rotation_due, ->(now = Time.current) { where(token_leased_until: ..(now - ROTATION_GRACE)) }
    scope :retirement_due, ->(now = Time.current) { where(retired_tokens_due_at: ..now) }

    # A token just issued by GitHub (OAuth callback): not lent anywhere yet and
    # not revoked. GitHub may keep the previous token valid alongside the new
    # one, so a previous token that was lent is retired: TokenRotation revokes
    # it once the lease it was lent under (plus grace) has run out.
    # GitHub may also return the token it already issued; that value is still
    # out on its lease, so its lease tracking is kept for TokenRotation.
    def assign_fresh_token(new_token)
      if token == new_token
        assign_attributes(token_revoked_at: nil)
      else
        retire_lent_token
        assign_attributes(token: new_token, token_leased_until: nil, token_lent_at: nil, token_revoked_at: nil)
      end
    end

    # Replaces the retired tokens still waiting for revocation (entries with
    # "token" and "revoke_after").
    def assign_retired_tokens(entries)
      due_at = entries.map { |entry| Time.zone.parse(entry["revoke_after"]) }.min
      assign_attributes(retired_tokens: entries.presence, retired_tokens_due_at: due_at)
    end

    def reconnect_required?
      token_revoked_at.present?
    end

    def rotation_due?(now = Time.current)
      token_leased_until.present? && token_leased_until <= now - ROTATION_GRACE
    end

    # The current token value may not be lent again: its rotation is overdue
    # or it has been lent for MAX_LEASE_SPAN already.
    def lease_exhausted?(now = Time.current)
      return false unless token_lent_at

      rotation_due?(now) || now >= token_lent_at + MAX_LEASE_SPAN
    end

    # Marks the token as lent until now + LEASE_DURATION, never shortening an
    # earlier lease and never past MAX_LEASE_SPAN after the first lend. The
    # caller holds the row lock (CredentialGrant#lend), which serializes this
    # with TokenRotation.
    def extend_lease!(now = Time.current)
      lent_at = token_lent_at || now
      leased_until = [ [ token_leased_until, now + LEASE_DURATION ].compact.max, lent_at + MAX_LEASE_SPAN ].min
      update!(token_lent_at: lent_at, token_leased_until: leased_until)
    end

    private

    def retire_lent_token
      return unless token_lent_at && token.present?

      revoke_after = (token_leased_until || Time.current) + ROTATION_GRACE
      assign_retired_tokens(Array(retired_tokens) + [ { "token" => token, "revoke_after" => revoke_after.iso8601 } ])
    end
  end
end
