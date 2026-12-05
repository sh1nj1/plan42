# frozen_string_literal: true

module CollavreGithub
  # Wraps an Octokit client built from an account's token. When GitHub answers
  # 401 because TokenRotation replaced the token after the client was built, the
  # call is retried once with the token now stored on the account.
  class TokenRefreshingClient < SimpleDelegator
    def initialize(octokit, account)
      super(octokit)
      @account = account
    end

    def method_missing(name, *args, **kwargs, &block)
      super
    rescue Octokit::Unauthorized => e
      # Delegator forwards Kernel#raise to the wrapped object, so name Kernel.
      ::Kernel.raise e unless refresh_token!

      super
    end

    def respond_to_missing?(name, include_private = false)
      super
    end

    private

    def refresh_token!
      return false unless @account&.persisted?

      fresh = locked_stored_token
      return false if fresh.blank? || fresh == __getobj__.access_token

      __getobj__.access_token = fresh
      true
    end

    # TokenRotation resets the token at GitHub (which invalidates it at once)
    # and saves the replacement while holding the account's row lock. Reading
    # under the same lock waits for that commit instead of returning the old
    # token mid-rotation.
    def locked_stored_token
      @account.class.transaction { @account.class.lock.find_by(id: @account.id)&.token }
    end
  end
end
