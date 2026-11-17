require_relative "test_helper"

class SetupTest < Minitest::Test
  include CronRadarTestSupport

  def setup
    super
    CronRadar::Sidekiq.instance_variable_set(:@setup_done, false)
  end

  def config
    Sidekiq.fake_config
  end

  def test_installs_the_middleware_and_reconciler_in_server_processes
    CronRadar::Sidekiq.setup(api_key: API_KEY)

    assert_equal [CronRadar::Sidekiq::Tagging::ClientMiddleware], config.client_chain.entries.map(&:first)
    server_entry = config.server_chain.entries.first
    assert_equal CronRadar::Sidekiq::ServerMiddleware, server_entry[0]
    assert_instance_of CronRadar::Sidekiq::Client, server_entry[1].first
    assert_equal 1, config.hooks[:startup].length
    assert_equal 1, config.hooks[:shutdown].length
  end

  def test_reads_the_api_key_from_the_environment
    ENV["CRONRADAR_API_KEY"] = API_KEY
    CronRadar::Sidekiq.setup

    assert_equal 1, config.server_chain.entries.length
  ensure
    ENV.delete("CRONRADAR_API_KEY")
  end

  def test_without_an_api_key_nothing_is_installed_and_a_warning_is_written
    output = capture_stderr { CronRadar::Sidekiq.setup }

    assert_empty config.server_chain.entries
    assert_empty config.client_chain.entries
    assert_includes output, "CRONRADAR_API_KEY is not set"
  end

  def test_repeated_setup_installs_once
    CronRadar::Sidekiq.setup(api_key: API_KEY)
    CronRadar::Sidekiq.setup(api_key: API_KEY)

    assert_equal 1, config.server_chain.entries.length
  end

  def test_setup_never_raises
    Sidekiq.stub(:configure_server, ->(*) { raise ArgumentError, "bad config" }) do
      output = capture_stderr { assert_nil CronRadar::Sidekiq.setup(api_key: API_KEY) }
      assert_includes output, "setup failed: ArgumentError"
    end
  end
end
