module CollavreGithub
  class Account < ApplicationRecord
    self.table_name = "github_accounts"

    # A token lent to local git / gh is usable for LEASE_DURATION after the
    # last grant. ROTATION_GRACE later the token is reset (TokenRotation), so a
    # lent token outlives its last grant by at most LEASE_DURATION + ROTATION_GRACE
    # (+ the rotation job interval).
    LEASE_DURATION = 30.minutes
    ROTATION_GRACE = 10.minutes

    belongs_to :user, class_name: "::User"
    has_many :repository_links, class_name: "CollavreGithub::RepositoryLink",
             foreign_key: :github_account_id, dependent: :destroy

    encrypts :token, deterministic: false

    scope :rotation_due, ->(now = Time.current) { where(token_leased_until: ..(now - ROTATION_GRACE)) }

    # A token just issued by GitHub (OAuth callback): not lent anywhere yet and
    # not revoked.
    def assign_fresh_token(new_token)
      assign_attributes(token: new_token, token_leased_until: nil, token_revoked_at: nil)
    end

    def reconnect_required?
      token_revoked_at.present?
    end

    def rotation_due?(now = Time.current)
      token_leased_until.present? && token_leased_until <= now - ROTATION_GRACE
    end

    # Marks the token as lent until now + LEASE_DURATION (never shortening an
    # earlier lease). The row lock serializes this with TokenRotation, so the
    # token read here is the one that stays valid for the whole lease.
    def lease_token!(now = Time.current)
      with_lock do
        update!(token_leased_until: [ token_leased_until, now + LEASE_DURATION ].compact.max)
      end
      token_leased_until
    end
  end
end
