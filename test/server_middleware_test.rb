require_relative "test_helper"

class ServerMiddlewareTest < Minitest::Test
  include CronRadarTestSupport

  class JobFailed < StandardError; end

  def middleware
    CronRadar::Sidekiq::ServerMiddleware.new(@client)
  end

  def scheduled_job(extra = {})
    { "class" => "ReportWorker", "jid" => "jid1", "retry" => true,
      "cronradar_monitor" => { "key" => "nightly-report", "schedule" => "0 2 * * *", "grace_period" => nil } }.merge(extra)
  end

  def run_failing(job)
    error = JobFailed.new("disk full")
    raised = assert_raises(JobFailed) { middleware.call(ReportWorker.new, job, "default") { raise error } }
    assert_same error, raised
  end

  def test_the_day_matching_rule_travels_with_the_start
    monitor = { "key" => "nightly-report", "schedule" => "0 9 1 * 1", "grace_period" => nil, "day_matching" => "both" }
    middleware.call(ReportWorker.new, scheduled_job("cronradar_monitor" => monitor), "default") { :done }

    assert_equal "both", @transport.queries[0]["dayMatching"]
  end

  def test_jobs_not_enqueued_by_a_scheduler_are_not_reported
    result = middleware.call(ReportWorker.new, { "class" => "ReportWorker", "jid" => "x" }, "default") { :done }

    assert_equal :done, result
    assert_empty @transport.requests
  end

  def test_a_successful_run_reports_start_and_complete_and_returns_the_result
    result = middleware.call(ReportWorker.new, scheduled_job, "default") { :done }

    assert_equal :done, result
    assert_equal %w[start complete], @transport.events
    assert_equal({ "schedule" => "0 2 * * *", "run_id" => "jid1", "attempt" => "0" }, @transport.queries[0])
    assert_equal({ "run_id" => "jid1", "attempt" => "0" }, @transport.queries[1])
  end

  def test_a_failure_with_retries_left_is_re_raised_without_a_fail_report
    run_failing(scheduled_job)

    assert_equal %w[start], @transport.events
  end

  def test_a_retry_reports_its_attempt_number
    middleware.call(ReportWorker.new, scheduled_job("retry_count" => 0), "default") { :done }

    assert_equal "1", @transport.queries[0]["attempt"]
  end

  def test_the_last_retry_reports_the_failure
    run_failing(scheduled_job("retry_count" => 23))
    assert_equal %w[start], @transport.events

    run_failing(scheduled_job("retry_count" => 24))
    assert_equal %w[start start fail], @transport.events
    assert_equal({ "message" => "ServerMiddlewareTest::JobFailed: disk full", "run_id" => "jid1", "attempt" => "25" },
                 @transport.queries.last)
  end

  def test_the_configured_maximum_and_a_per_job_retry_count_are_honored
    Sidekiq.max_retries = 2
    run_failing(scheduled_job("retry_count" => 1))
    assert_equal "fail", @transport.events.last

    run_failing(scheduled_job("retry" => 3, "retry_count" => 1))
    assert_equal "start", @transport.events.last
    run_failing(scheduled_job("retry" => 3, "retry_count" => 2))
    assert_equal "fail", @transport.events.last
  end

  def test_a_job_without_retries_reports_the_first_failure
    run_failing(scheduled_job("retry" => false))
    assert_equal %w[start fail], @transport.events

    run_failing(scheduled_job("retry" => 0))
    assert_equal %w[start fail start fail], @transport.events
  end

  def test_retry_for_reports_once_the_window_has_passed
    run_failing(scheduled_job("retry" => true, "retry_for" => 3600, "retry_count" => 3,
                              "failed_at" => (Time.now.to_f - 60) * 1000))
    assert_equal %w[start], @transport.events

    run_failing(scheduled_job("retry" => true, "retry_for" => 3600, "retry_count" => 4,
                              "failed_at" => Time.now.to_f - 7200))
    assert_equal %w[start start fail], @transport.events
  end

  def test_a_shutdown_is_re_raised_without_a_fail_report
    job = scheduled_job("retry" => false)

    assert_raises(Sidekiq::Shutdown) { middleware.call(ReportWorker.new, job, "default") { raise Sidekiq::Shutdown } }
    assert_equal %w[start], @transport.events
  end

  def test_a_cronradar_outage_never_changes_the_job_result
    @transport.error = SocketError.new("getaddrinfo")

    capture_stderr do
      assert_equal :done, middleware.call(ReportWorker.new, scheduled_job, "default") { :done }
      run_failing(scheduled_job("retry" => false))
    end
  end
end
