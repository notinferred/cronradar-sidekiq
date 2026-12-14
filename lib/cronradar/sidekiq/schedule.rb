module CronRadar
  module Sidekiq
    # Translates sidekiq-cron and sidekiq-scheduler schedules to the five-field cron
    # (or @ shortcut) that CronRadar evaluates in the application's time zone.
    module Schedule
      # cron: five-field schedule or shortcut. grace_period: seconds, set for intervals.
      # time_zone: the zone written in the schedule. skipped: why it has no translation.
      # day_matching: "both" when Fugit's day-AND marker (&) makes day-of-month and day-of-week
      # both have to match, nil otherwise so CronRadar applies its default either-field rule.
      Translation = Struct.new(:cron, :grace_period, :time_zone, :skipped, :day_matching)

      SHORTCUTS = %w[@yearly @annually @monthly @weekly @daily @midnight @hourly].freeze
      CRON_FIELD = /\A(?:[\d*?#,\/\-LW]|jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec|sun|mon|tue|wed|thu|fri|sat)+\z/i.freeze
      DURATION_UNITS = { "s" => 1, "m" => 60, "h" => 3600, "d" => 86_400, "w" => 604_800 }.freeze

      module_function

      def cron(expression)
        tokens = expression.to_s.strip.split(/\s+/)
        time_zone = tokens.pop if [2, 6, 7].include?(tokens.length) && time_zone_token?(tokens.last)
        day_and = strip_day_and(tokens)

        translation =
          if tokens.length == 1 && tokens.first.start_with?("@")
            shortcut(tokens.first)
          elsif tokens.length == 5 && tokens.all? { |token| token.match?(CRON_FIELD) }
            Translation.new(tokens.join(" "))
          elsif tokens.length == 6 && tokens.all? { |token| token.match?(CRON_FIELD) }
            with_seconds(tokens)
          else
            natural_language(expression)
          end
        translation.time_zone ||= time_zone
        translation.day_matching = "both" if day_and && translation.cron
        translation
      end

      # Fugit writes its day-AND marker on a day field (`0 9 1& * 1`), which the server's parser does not
      # accept. Removes it from the day-of-month and day-of-week fields and reports whether it was there.
      def strip_day_and(tokens)
        day_fields = case tokens.length
                     when 5 then [2, 4]
                     when 6 then [3, 5]
                     else []
                     end
        day_fields.count { |index| tokens[index].include?("&") && tokens[index] = tokens[index].delete("&") }.positive?
      end

      # sidekiq-scheduler "every" and "interval" values such as "30m", "1h30m" or ["1h", { first_in: "5m" }].
      def interval(value)
        value = value.first if value.is_a?(Array)
        seconds = duration_seconds(value)
        return Translation.new(nil, nil, nil, "interval #{value.inspect} is not a duration") unless seconds
        if seconds < 60
          return Translation.new(nil, nil, nil, "runs more often than once a minute, which CronRadar does not track")
        end

        cron = interval_cron(seconds)
        return Translation.new(nil, nil, nil, "interval #{value.inspect} has no five-field cron form") unless cron

        # An interval starts when the scheduler does, not on the hour, so allow a whole interval of lateness.
        Translation.new(cron, seconds)
      end

      def shortcut(token)
        return Translation.new(token.downcase) if SHORTCUTS.include?(token.downcase)

        Translation.new(nil, nil, nil, "#{token} is not a recurring schedule CronRadar accepts")
      end

      def with_seconds(tokens)
        unless tokens.first.match?(/\A\d+\z/)
          return Translation.new(nil, nil, nil,
                                 "runs more often than once a minute (seconds field #{tokens.first.inspect}), which CronRadar does not track")
        end

        # Running at one fixed second of each matching minute is the same five-field schedule.
        Translation.new(tokens.drop(1).join(" "))
      end

      # sidekiq-cron also accepts natural language such as "every day at 5pm" through Fugit.
      def natural_language(expression)
        parsed = defined?(::Fugit) ? ::Fugit.parse_nat(expression.to_s, multi: :fail) : nil
        return cron(parsed.to_cron_s) if parsed.respond_to?(:to_cron_s)

        Translation.new(nil, nil, nil, "#{expression.to_s.inspect} has no five-field cron form")
      rescue StandardError
        Translation.new(nil, nil, nil, "#{expression.to_s.inspect} has no five-field cron form")
      end

      # Fugit's zone suffix: an IANA name such as America/New_York, or UTC.
      def time_zone_token?(token)
        token.match?(%r{\A[A-Za-z_]+(/[A-Za-z0-9_+\-]+)+\z}) || token.match?(/\A(UTC|GMT|Z)\z/i)
      end

      def duration_seconds(value)
        return value.to_i if value.is_a?(Numeric) && value.to_i == value

        text = value.to_s.strip.downcase
        return text.to_i if text.match?(/\A\d+\z/)

        parts = text.scan(/(\d+)\s*([smhdw])/)
        return nil if parts.empty? || parts.map(&:join).join != text.delete(" ")

        parts.sum { |amount, unit| amount.to_i * DURATION_UNITS.fetch(unit) }
      end

      def interval_cron(seconds)
        return nil unless (seconds % 60).zero?

        minutes = seconds / 60
        return "* * * * *" if minutes == 1
        return "*/#{minutes} * * * *" if minutes < 60 && (60 % minutes).zero?
        return nil unless (minutes % 60).zero?

        hours = minutes / 60
        return "0 * * * *" if hours == 1
        return "0 */#{hours} * * *" if hours < 24 && (24 % hours).zero?
        return "0 0 * * *" if hours == 24
        return "0 0 * * 0" if hours == 168

        nil
      end
    end
  end
end
