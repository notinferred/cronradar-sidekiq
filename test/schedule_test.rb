require_relative "test_helper"

class ScheduleTest < Minitest::Test
  Schedule = CronRadar::Sidekiq::Schedule

  def test_five_field_cron_passes_through
    assert_equal "*/5 * * * *", Schedule.cron("*/5 * * * *").cron
    assert_equal "0 9 * * mon-fri", Schedule.cron("0 9 * * mon-fri").cron
  end

  def test_accepted_shortcuts_pass_through_and_reboot_is_skipped
    assert_equal "@daily", Schedule.cron("@daily").cron
    assert_equal "@hourly", Schedule.cron("@HOURLY").cron

    reboot = Schedule.cron("@reboot")
    assert_nil reboot.cron
    assert_match(/not a recurring schedule/, reboot.skipped)
  end

  def test_the_day_and_marker_is_stripped_and_declared_as_both
    translation = Schedule.cron("0 9 1& * 1")

    assert_equal "0 9 1 * 1", translation.cron
    assert_equal "both", translation.day_matching
    assert_equal "0 9 1-7 * 1", Schedule.cron("0 9 1-7 * 1&").cron
    assert_equal "both", Schedule.cron("0 9 1-7 * 1&").day_matching
    assert_equal "0 9 1 * 1", Schedule.cron("0 0 9 1& * 1 UTC").cron
    assert_equal "both", Schedule.cron("0 0 9 1& * 1 UTC").day_matching
  end

  def test_expressions_without_the_marker_declare_no_day_matching
    assert_nil Schedule.cron("0 9 1 * 1").day_matching
    assert_nil Schedule.cron("@daily").day_matching
    assert_nil Schedule.interval("30m").day_matching
  end

  def test_a_fixed_seconds_field_is_dropped
    assert_equal "0 2 * * *", Schedule.cron("30 0 2 * * *").cron
  end

  def test_sub_minute_seconds_are_skipped
    translation = Schedule.cron("*/10 * * * * *")

    assert_nil translation.cron
    assert_match(/more often than once a minute/, translation.skipped)
  end

  def test_a_time_zone_suffix_is_kept_apart_from_the_fields
    translation = Schedule.cron("0 2 * * * America/New_York")
    assert_equal "0 2 * * *", translation.cron
    assert_equal "America/New_York", translation.time_zone

    with_seconds = Schedule.cron("0 0 2 * * * Europe/Berlin")
    assert_equal "0 2 * * *", with_seconds.cron
    assert_equal "Europe/Berlin", with_seconds.time_zone

    assert_equal "UTC", Schedule.cron("0 2 * * * UTC").time_zone
    assert_nil Schedule.cron("0 2 * * *").time_zone
  end

  def test_natural_language_without_fugit_is_skipped
    translation = Schedule.cron("every day at 5 pm")

    assert_nil translation.cron
    assert_match(/no five-field cron form/, translation.skipped)
  end

  def test_natural_language_is_translated_through_fugit_when_it_is_loaded
    parsed = Struct.new(:to_cron_s).new("0 17 * * * America/Chicago")
    fugit = Module.new
    fugit.define_singleton_method(:parse_nat) { |_text, **_options| parsed }
    Object.const_set(:Fugit, fugit)

    translation = Schedule.cron("every day at 5pm America/Chicago")
    assert_equal "0 17 * * *", translation.cron
    assert_equal "America/Chicago", translation.time_zone
  ensure
    Object.send(:remove_const, :Fugit) if defined?(::Fugit)
  end

  def test_intervals_that_divide_the_clock_become_cron_with_a_whole_interval_of_grace
    assert_equal ["*/30 * * * *", 1800], Schedule.interval("30m").to_a.first(2)
    assert_equal ["* * * * *", 60], Schedule.interval("1m").to_a.first(2)
    assert_equal ["0 * * * *", 3600], Schedule.interval("1h").to_a.first(2)
    assert_equal ["0 */6 * * *", 21_600], Schedule.interval("6h").to_a.first(2)
    assert_equal ["0 0 * * *", 86_400], Schedule.interval("1d").to_a.first(2)
    assert_equal ["0 0 * * 0", 604_800], Schedule.interval("1w").to_a.first(2)
    assert_equal ["*/15 * * * *", 900], Schedule.interval(["15m", { "first_in" => "1m" }]).to_a.first(2)
    assert_equal ["0 */2 * * *", 7200], Schedule.interval("1h60m").to_a.first(2)
  end

  def test_intervals_without_a_cron_form_are_skipped
    assert_match(/more often than once a minute/, Schedule.interval("45s").skipped)
    assert_match(/no five-field cron form/, Schedule.interval("7m").skipped)
    assert_match(/no five-field cron form/, Schedule.interval("90m").skipped)
    assert_match(/not a duration/, Schedule.interval("soon").skipped)
  end
end
