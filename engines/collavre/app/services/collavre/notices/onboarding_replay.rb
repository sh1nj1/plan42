module Collavre
  module Notices
    # An explicit user-requested restart is the sole exception to terminal
    # completion. Seed every step as pending so Feed does not backfill it from
    # historical activity on the next render. New events may still complete
    # steps that explicitly allow early completion.
    class OnboardingReplay
      def self.call(user, group: :onboarding)
        rows = missions(group).map do |notice|
          { user_id: user.id, notice_key: notice.key.to_s, status: "pending",
            snoozed_until: nil, completed_at: nil }
        end
        UserNotice.upsert_all(rows, unique_by: %i[user_id notice_key]) if rows.any?
      end

      def self.missions(group)
        NoticeRegistry.group(group).select(&:mission?)
      end

      # The registered mission group named by a request parameter, if any.
      def self.group_named(name)
        NoticeRegistry.all.select(&:mission?).map(&:group).find { |group| group.to_s == name.to_s }
      end
    end
  end
end
