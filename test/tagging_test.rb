require_relative "test_helper"

class TaggingTest < Minitest::Test
  include CronRadarTestSupport

  Tagging = CronRadar::Sidekiq::Tagging

  def test_a_sidekiq_cron_enqueue_carries_its_monitor
    cron_job("name" => "Nightly report", "cron" => "0 2 * * *").enqueue!

    assert_equal({ "key" => "nightly-report", "schedule" => "0 2 * * *", "grace_period" => nil },
                 Sidekiq::Cron::Job.pushed.first["cronradar_monitor"])
  end

  def test_a_sidekiq_scheduler_enqueue_carries_its_monitor
    Sidekiq.fake_schedule = { "refresh_cache" => { "class" => "ReportWorker", "every" => "30m" } }
    scheduler = SidekiqScheduler::Scheduler.new

    scheduler.idempotent_job_enqueue("refresh_cache", Time.now, { "class" => "ReportWorker" })

    assert_equal({ "key" => "refresh-cache", "schedule" => "*/30 * * * *", "grace_period" => 1800 },
                 scheduler.pushed.first["cronradar_monitor"])
  end

  def test_opted_out_jobs_are_enqueued_unmarked
    cron_job("name" => "skipped", "cron" => "@daily", "cronradar_skip" => "true").enqueue!
    cron_job("name" => "quiet", "cron" => "@daily", "class" => "QuietWorker").enqueue!

    assert_equal 2, Sidekiq::Cron::Job.pushed.length
    assert(Sidekiq::Cron::Job.pushed.none? { |message| message.key?("cronradar_monitor") })
  end

  def test_ad_hoc_pushes_are_not_marked
    message = { "class" => "ReportWorker" }
    Tagging::ClientMiddleware.new.call("ReportWorker", message, "default") { :pushed }

    refute message.key?("cronradar_monitor")
  end

  def test_the_payload_carries_day_matching_only_when_declared
    both = CronRadar::Sidekiq::Discovery::Monitor.new("k", "K", "0 9 1 * 1", nil, "both")
    plain = CronRadar::Sidekiq::Discovery::Monitor.new("k", "K", "0 9 1 * 1", nil)

    assert_equal "both", Tagging.payload(both)["day_matching"]
    refute Tagging.payload(plain).key?("day_matching")
  end

  def test_the_mark_is_cleared_when_the_enqueue_raises
    monitor = CronRadar::Sidekiq::Discovery::Monitor.new("k", "K", "@daily", nil)

    assert_raises(IOError) { Tagging.enqueuing(monitor) { raise IOError } }
    assert_nil Tagging.current
  end

  def test_a_monitor_lookup_failure_still_enqueues_the_job
    CronRadar::Sidekiq::Discovery.stub(:cron_monitor, ->(_job) { raise NoMethodError, "boom" }) do
      capture_stderr { cron_job("name" => "lookup fails", "cron" => "@daily").enqueue! }
    end

    assert_equal 1, Sidekiq::Cron::Job.pushed.length
    refute Sidekiq::Cron::Job.pushed.first.key?("cronradar_monitor")
  end

  def test_hooks_install_once
    Tagging.install

    assert_equal 1, Sidekiq::Cron::Job.ancestors.count(Tagging::CronJobHook)
    assert_equal 1, SidekiqScheduler::Scheduler.ancestors.count(Tagging::SchedulerHook)
  end
end
