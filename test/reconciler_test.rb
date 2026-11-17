require_relative "test_helper"

class ReconcilerTest < Minitest::Test
  include CronRadarTestSupport

  def reconciler(**options)
    CronRadar::Sidekiq::Reconciler.new(@client, api_key: API_KEY, **options)
  end

  def synced
    @transport.requests.map { |_, request| JSON.parse(request.body) }
  end

  def test_reconciles_the_complete_registry
    Sidekiq.fake_schedule = { "kept" => { "class" => "ReportWorker", "cron" => "@daily" } }

    capture_stderr { reconciler.reconcile_once }

    assert_equal "reconcile", synced.first["mode"]
    assert_equal ["kept"], synced.first["monitors"].map { |monitor| monitor["key"] }
  end

  def test_an_empty_registry_is_reconciled_so_removed_jobs_are_paused
    capture_stderr { reconciler.reconcile_once }

    assert_equal [{ "mode" => "reconcile", "monitors" => [] }],
                 synced.map { |body| body.select { |key, _| %w[mode monitors].include?(key) } }
  end

  def test_upserts_when_a_registry_could_not_be_read
    Sidekiq::Cron::Job.stub(:all, ->(*) { raise IOError }) do
      capture_stderr { reconciler.reconcile_once }
    end

    assert_equal "upsert", synced.first["mode"]
  end

  def test_one_process_declares_per_interval
    Sidekiq.fake_redis.set_result = nil

    reconciler.reconcile_once

    assert_empty @transport.requests
    key, _value, options = Sidekiq.fake_redis.sets.first
    assert_match(/\Acronradar:sidekiq:reconcile:[0-9a-f]{12}\z/, key)
    refute_includes key, API_KEY
    assert_equal({ nx: true, ex: 870 }, options)
  end

  def test_declares_anyway_when_the_lock_cannot_be_taken
    Sidekiq.fake_redis.error = IOError.new("redis down")

    capture_stderr { reconciler.reconcile_once }

    assert_equal 1, synced.length
  end

  def test_nothing_is_declared_when_no_scheduler_is_loaded
    discovery = CronRadar::Sidekiq::Discovery
    discovery.stub(:cron_available?, false) do
      discovery.stub(:scheduler_available?, false) do
        capture_stderr { reconciler.reconcile_once }
      end
    end

    assert_empty @transport.requests
  end

  def test_the_thread_declares_after_the_startup_delay_and_stops_promptly
    runner = reconciler(startup_delay: 0, interval: 3600)

    capture_stderr do
      runner.start
      deadline = Time.now + 2
      sleep 0.01 until @transport.requests.any? || Time.now > deadline
      started = Time.now
      runner.stop
      assert_operator Time.now - started, :<, 1
    end

    assert_equal 1, synced.length
  end
end
