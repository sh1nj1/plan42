module Collavre
  class EmailVerificationMailer < ApplicationMailer
    helper Collavre::Engine.routes.url_helpers

    def verify(user)
      @user = user
      mail to: user.email, subject: I18n.t("collavre.user_mailer.email_verification.subject")
    end
  end
end
