require_relative "test_helper"

class ClientTest < Minitest::Test
  include CronRadarTestSupport

  def test_start_posts_to_the_lifecycle_path_with_the_schedule_and_run
    @client.start_job("nightly report", schedule: "0 2 * * *", grace_period: 300, run_id: "jid1", attempt: 0)

    uri, request = @transport.requests.first
    assert_equal "POST", request.method
    assert_equal "https", uri.scheme
    assert_equal "cron.life", uri.host
    assert_equal "/api/v1/ping/nightly%20report/ck_app_test_secret/start", uri.path
    assert_equal({ "schedule" => "0 2 * * *", "gracePeriod" => "300", "run_id" => "jid1", "attempt" => "0" },
                 @transport.queries.first)
    assert_equal "cronradar-sidekiq/#{CronRadar::Sidekiq::VERSION}", request["User-Agent"]
  end

  def test_start_carries_the_day_matching_rule_when_given
    @client.start_job("job", schedule: "0 9 1 * 1", day_matching: "both")
    @client.start_job("other", schedule: "0 9 1 * 1")

    assert_equal "both", @transport.queries[0]["dayMatching"]
    refute @transport.queries[1].key?("dayMatching")
  end

  def test_complete_and_fail_omit_absent_parameters_and_bound_the_message
    @client.complete_job("job", run_id: "jid1", attempt: 1)
    @client.fail_job("job", message: "x" * 1500, run_id: "jid1", attempt: 1)

    assert_equal %w[complete fail], @transport.events
    assert_equal({ "run_id" => "jid1", "attempt" => "1" }, @transport.queries[0])
    assert_equal 1000, @transport.queries[1]["message"].length
  end

  def test_sync_sends_the_registry_with_basic_authentication
    monitors = [{ key: "nightly-report", name: "Nightly Report", schedule: "0 2 * * *" }]
    capture_stderr { @client.sync_monitors(monitors, mode: "reconcile") }

    uri, request = @transport.requests.first
    assert_equal "/api/v1/sync", uri.path
    assert_equal "Basic #{["#{API_KEY}:"].pack('m0')}", request["Authorization"]
    assert_equal "application/json", request["Content-Type"]
    assert_equal({ "source" => "sidekiq", "version" => CronRadar::Sidekiq::VERSION, "mode" => "reconcile",
                   "monitors" => [{ "key" => "nightly-report", "name" => "Nightly Report", "schedule" => "0 2 * * *" }] },
                 JSON.parse(request.body))
  end

  def test_sync_reports_monitor_level_errors_on_stderr
    @transport.body = JSON.generate("errors" => [{ "key" => "bad", "error" => "Invalid schedule" }])

    output = capture_stderr { @client.sync_monitors([], mode: "reconcile") }

    assert_includes output, "monitor bad was not synced: Invalid schedule"
  end

  def test_network_failures_and_error_statuses_never_raise_and_never_log_the_key
    @transport.error = Errno::ECONNREFUSED.new
    output = capture_stderr do
      assert_nil @client.start_job("job")
      assert_nil @client.sync_monitors([], mode: "reconcile")
    end
    @transport.error = nil
    @transport.status = 500
    output += capture_stderr { @client.fail_job("job", message: "boom") }

    assert_includes output, "Errno::ECONNREFUSED"
    assert_includes output, "fail job: HTTP 500"
    refute_includes output, API_KEY
  end

  def test_a_slow_request_is_abandoned_after_the_timeout
    Timeout.stub(:timeout, ->(seconds, &_block) { raise Timeout::Error, "after #{seconds}" }) do
      capture_stderr { assert_nil @client.complete_job("job") }
    end
  end

  def test_net_http_requests_time_out_after_five_seconds
    fake_http = Class.new do
      attr_accessor :use_ssl, :open_timeout, :read_timeout, :write_timeout, :ssl_timeout
      def use_ssl?
        use_ssl
      end

      def start
        yield self
      end

      def request(_request)
        Struct.new(:code, :body).new("200", "{}")
      end
    end.new
    client = CronRadar::Sidekiq::Client.new(api_key: API_KEY)

    Net::HTTP.stub(:new, fake_http) { client.complete_job("job") }

    assert fake_http.use_ssl
    assert_equal [5, 5, 5, 5], [fake_http.open_timeout, fake_http.read_timeout, fake_http.write_timeout, fake_http.ssl_timeout]
  end

  def test_base_url_override
    client = CronRadar::Sidekiq::Client.new(api_key: API_KEY, base_url: "http://localhost:5444/", transport: @transport)
    client.complete_job("job")

    assert_equal "http://localhost:5444/api/v1/ping/job/ck_app_test_secret/complete", @transport.requests.first[0].to_s
  end
end
