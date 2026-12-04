# frozen_string_literal: true

require "time"

module Collavre
  module Quota
    class RetryTime
      MAX_DELAY = 14.days

      def self.parse(value, now: Time.current)
        return if value.nil? || value.to_s.bytesize > 128

        text = value.to_s.strip
        time = if text.match?(/\A\d+\z/)
          now + Integer(text, 10)
        else
          Time.httpdate(text)
        end
        time if time > now && time <= now + MAX_DELAY
      rescue ArgumentError, RangeError
        nil
      end

      CLAUDE_RESET = /
        \A(?:(?<month>[a-z]{3})\s+(?<day>\d{1,2})\s+at\s+)?
        (?<hour>0?[1-9]|1[0-2])(?::(?<minute>[0-5]\d))?\s*(?<period>am|pm)\s+
        \((?<zone>[A-Za-z_]+(?:\/[A-Za-z_+-]+)+)\)(?:\.(?:\s[^\n]*)?)?\z
      /ix

      def self.parse_claude_clock(value, now: Time.current)
        match = CLAUDE_RESET.match(value)
        return unless match && (zone = ActiveSupport::TimeZone[match[:zone]])

        today = now.in_time_zone(zone).to_date
        month = match[:month]
        date = month ? claude_reset_date(today, match) : today
        return unless date

        hour = match[:hour].to_i % 12
        hour += 12 if match[:period].casecmp?("pm")
        minute = match[:minute].to_i
        reset = zone.local(date.year, date.month, date.day, hour, minute)
        if !month && reset < now.beginning_of_minute
          tomorrow = date.tomorrow
          reset = zone.local(tomorrow.year, tomorrow.month, tomorrow.day, hour, minute)
        end
        max_delay = month ? MAX_DELAY : 5.hours
        [ reset, now ].max if reset.between?(now.beginning_of_minute, now + max_delay)
      end

      def self.claude_reset_date(today, match)
        month = Date::ABBR_MONTHNAMES.index { |name| name&.casecmp?(match[:month]) }
        return unless month

        day = match[:day].to_i
        year = today.year
        year += 1 if ([ month, day ] <=> [ today.month, today.day ]).negative?
        Date.new(year, month, day)
      rescue Date::Error
        nil
      end
      private_class_method :claude_reset_date
    end
  end
end
