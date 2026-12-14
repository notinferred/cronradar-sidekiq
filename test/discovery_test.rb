require_relative "test_helper"

class DiscoveryTest < Minitest::Test
  include CronRadarTestSupport

  Discovery = CronRadar::Sidekiq::Discovery

  def discovered
    result = Discovery.discover
    [result.monitors.map(&:to_sync), result.complete]
  end

  def test_discovers_sidekiq_cron_jobs
    Sidekiq::Cron::Job.registry = [cron_job("name" => "Nightly report", "cron" => "0 2 * * *")]

    monitors, complete = discovered

    assert complete
    assert_equal [{ key: "nightly-report", name: "Nightly report", schedule: "0 2 * * *" }], monitors
  end

  def test_sidekiq_cron_namespaces_other_than_the_default_prefix_the_key
    Sidekiq::Cron::Job.registry = [cron_job("name" => "digest", "cron" => "@daily", "namespace" => "billing")]

    assert_equal "billing-digest", discovered[0].first[:key]
  end

  def test_skips_disabled_opted_out_and_untranslatable_cron_jobs
    cron_job("name" => "skipped", "cron" => "@daily", "cronradar_skip" => true)
    Sidekiq::Cron::Job.registry = [
      cron_job("name" => "disabled", "cron" => "@daily", "status" => "disabled"),
      cron_job("name" => "skipped", "cron" => "@daily"),
      cron_job("name" => "quiet", "cron" => "@daily", "class" => "QuietWorker"),
      cron_job("name" => "every ten seconds", "cron" => "*/10 * * * * *"),
      cron_job("name" => "kept", "cron" => "@hourly")
    ]

    output = capture_stderr { assert_equal ["kept"], discovered[0].map { |monitor| monitor[:key] } }

    assert_includes output, 'sidekiq-cron job "every ten seconds" is not monitored'
  end

  def test_a_day_and_marker_is_declared_as_both_without_the_marker_in_the_schedule
    Sidekiq::Cron::Job.registry = [cron_job("name" => "month start", "cron" => "0 9 1& * 1"),
                                   cron_job("name" => "plain", "cron" => "0 9 1 * 1")]

    monitors, = discovered

    assert_equal [{ key: "month-start", name: "month start", schedule: "0 9 1 * 1", dayMatching: "both" },
                  { key: "plain", name: "Plain", schedule: "0 9 1 * 1" }], monitors
  end

  def test_cron_grace_period_option_is_declared
    cron_job("name" => "slow import", "cron" => "@daily", "cronradar_grace_period" => 900)
    Sidekiq::Cron::Job.registry = [cron_job("name" => "slow import", "cron" => "@daily")]

    assert_equal 900, discovered[0].first[:gracePeriod]
  end

  def test_a_grace_period_below_the_minimum_is_ignored_with_a_warning
    cron_job("name" => "short grace", "cron" => "@daily", "cronradar_grace_period" => 10)
    Sidekiq::Cron::Job.registry = [cron_job("name" => "short grace", "cron" => "@daily")]

    output = capture_stderr { assert_nil discovered[0].first[:gracePeriod] }

    assert_includes output, "below 60 seconds"
  end

  def test_a_written_time_zone_is_warned_about_once
    Sidekiq::Cron::Job.registry = [cron_job("name" => "berlin report", "cron" => "0 6 * * * Europe/Berlin")]

    output = capture_stderr do
      assert_equal "0 6 * * *", discovered[0].first[:schedule]
      discovered
    end

    assert_equal 1, output.scan("scheduled in Europe/Berlin").length
    assert_includes output, "application's time zone"
  end

  def test_discovers_sidekiq_scheduler_entries
    Sidekiq.fake_schedule = {
      "hourly_cleanup" => { "class" => "ReportWorker", "cron" => ["0 * * * *", { "first_in" => "1m" }] },
      "refresh_cache" => { "class" => "ReportWorker", "every" => "30m", "cronradar_grace_period" => 120 },
      "one_off" => { "class" => "ReportWorker", "at" => "3001/01/01" }
    }

    monitors, = discovered

    assert_equal [{ key: "hourly-cleanup", name: "Hourly Cleanup", schedule: "0 * * * *" },
                  { key: "refresh-cache", name: "Refresh Cache", schedule: "*/30 * * * *", gracePeriod: 120 }], monitors
  end

  def test_an_interval_without_a_grace_option_declares_the_interval_as_grace
    Sidekiq.fake_schedule = { "sync_feeds" => { "class" => "ReportWorker", "every" => "15m" } }

    assert_equal 900, discovered[0].first[:gracePeriod]
  end

  def test_skips_disabled_opted_out_and_other_environment_scheduler_entries
    SidekiqScheduler::RedisManager.states = { "paused_in_ui" => JSON.generate("enabled" => false) }
    Sidekiq.fake_schedule = {
      "disabled" => { "class" => "ReportWorker", "cron" => "@daily", "enabled" => false },
      "paused_in_ui" => { "class" => "ReportWorker", "cron" => "@daily" },
      "skipped" => { "class" => "ReportWorker", "cron" => "@daily", "cronradar_skip" => true },
      "quiet" => { "class" => "QuietWorker", "cron" => "@daily" },
      "staging_only" => { "class" => "ReportWorker", "cron" => "@daily", "rails_env" => "staging" },
      "kept" => { "class" => "ReportWorker", "cron" => "@daily" }
    }

    ENV["RAILS_ENV"] = "production"
    assert_equal ["kept"], discovered[0].map { |monitor| monitor[:key] }
  ensure
    ENV.delete("RAILS_ENV")
  end

  def test_both_schedulers_are_declared_together_and_duplicate_keys_warn
    Sidekiq::Cron::Job.registry = [cron_job("name" => "digest", "cron" => "@daily")]
    Sidekiq.fake_schedule = { "digest" => { "class" => "ReportWorker", "cron" => "@weekly" },
                              "other" => { "class" => "ReportWorker", "cron" => "@hourly" } }

    output = capture_stderr do
      assert_equal [["digest", "@weekly"], ["other", "@hourly"]], discovered[0].map { |m| [m[:key], m[:schedule]] }
    end

    assert_includes output, "share the monitor key digest"
  end

  def test_an_unreadable_registry_marks_the_result_incomplete
    Sidekiq.fake_schedule = { "kept" => { "class" => "ReportWorker", "cron" => "@daily" } }

    Sidekiq::Cron::Job.stub(:all, ->(*) { raise IOError, "redis down" }) do
      output = capture_stderr do
        monitors, complete = discovered
        refute complete
        assert_equal ["kept"], monitors.map { |monitor| monitor[:key] }
      end
      assert_includes output, "redis down"
    end
  end
end
