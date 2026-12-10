module Collavre
  module UsersController::Registration
    extend ActiveSupport::Concern
    include Collavre::LoopbackRequest

    MINIMUM_SIGNUP_FORM_AGE = 1.second

    included do
      allow_unauthenticated_access only: %i[new create]
      before_action -> { enforce_auth_provider!(:email) }, only: [ :new, :create ]
      rate_limit(**Rails.configuration.x.sessions_create_rate_limit,
                 only: :create,
                 with: :redirect_when_signup_limited)
      before_action :no_store, only: %i[new create]
      before_action :verify_signup_form, only: :create
    end

    def new
      @user = Collavre::User.new
      session[:signup_form_nonce] ||= SecureRandom.hex
      @signup_form_token = signup_form_verifier.generate(Time.current.to_f, purpose: session[:signup_form_nonce])
      if params[:invite_token].present?
        @invitation = Collavre::Invitation.find_by_token_for(:invite, params[:invite_token])
        @user.email = @invitation.email if @invitation&.email.present?
      end
    end

    def create
      @user = Collavre::User.new(user_params)
      Collavre::Invitation.transaction do
        if params[:invite_token].present?
          invitation = Collavre::Invitation.find_by_token_for(:invite, params[:invite_token])
          if invitation
            @invitation = invitation
            @user.email = invitation.email if invitation.email.present?
          end
        end
        if @user.save
          if invitation
            invitation.update(accepted_at: Time.current)
            Collavre::CreativeShare.create!(
              creative: invitation.creative,
              user: @user,
              permission: invitation.permission,
              shared_by: invitation.inviter
            )
            Collavre::Contact.ensure(user: invitation.inviter, contact_user: @user)
            invitation.creative.create_linked_creative_for_user(@user)
          end
          # Deployments with no outbound mail (e.g. the local desktop app, which
          # has no SMTP/SES) would otherwise leave the first user unable to verify
          # and permanently locked out of login. Such envs opt into auto-verify.
          # NB: compare to `true` explicitly — an unset config.x.* key reads back
          # as a truthy empty OrderedOptions, so a bare `if` would fire everywhere.
          if Rails.application.config.x.auto_verify_email == true
            @user.update_column(:email_verified_at, Time.current)
          else
            Collavre::EmailVerificationMailer.verify(@user).deliver_later
          end
          # Envs that ship no seeded admin (e.g. desktop) bootstrap one here: the
          # first registered user becomes system_admin. Guarded by "no admin yet"
          # so only the very first signup is elevated, and by a loopback origin so
          # that in documented open mode (LAN/Tailscale binding) a remote client
          # cannot race the local owner for the admin account. `== true` for the
          # same OrderedOptions reason as above.
          if Rails.application.config.x.bootstrap_first_admin == true && request_from_loopback?
            # Promote atomically rather than exists?-then-update: a separate check
            # and write is a TOCTOU race where two concurrent first signups both
            # read "no admin yet" and both elevate. A single UPDATE ... WHERE NOT
            # EXISTS lets the DB evaluate the guard and write under one lock, so
            # exactly one wins. This path only runs on desktop (the only env that
            # sets bootstrap_first_admin), which is always SQLite — and SQLite
            # serializes writers, so the loser's re-evaluated NOT EXISTS sees the
            # admin and updates nothing.
            admin_exists = Collavre::User.where(system_admin: true).arel.exists
            Collavre::User.where(id: @user.id).where(admin_exists.not).update_all(system_admin: true)
          end
          clear_signup_session
          redirect_to new_session_path, notice: I18n.t("collavre.users.new.success_sign_up")
        else
          render :new, status: :unprocessable_entity
        end
      end
    end

    def exists
      user = Collavre::User.find_by(email: params[:email])
      render json: { exists: user.present? }
    end

    private

    def clear_signup_session
      session.delete(:signup_form_nonce)
      session.delete(:return_to_after_authenticating)
    end

    def signup_form_verifier
      Rails.application.message_verifier(:email_signup_form)
    end

    def verify_signup_form
      @signup_form_token = params[:signup_form_token]
      nonce = session[:signup_form_nonce]
      if nonce.present? && @signup_form_token.is_a?(String) && params[:company_website] == ""
        issued_at = signup_form_verifier.verified(@signup_form_token, purpose: nonce)
        return if issued_at && issued_at <= MINIMUM_SIGNUP_FORM_AGE.ago.to_f
      end

      redirect_to new_user_url(invite_token: signup_invite_token),
                  alert: I18n.t("collavre.users.new.retry_sign_up"), status: :see_other
    end

    def redirect_when_signup_limited
      redirect_to new_user_url(invite_token: signup_invite_token), alert: I18n.t("errors.rate_limit_exceeded")
    end

    def signup_invite_token
      params.slice(:invite_token).permit(:invite_token)[:invite_token]
    end

    def user_params
      params.require(:user).permit(:email, :password, :password_confirmation, :name)
    end
  end
end
