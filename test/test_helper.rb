$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "minitest/autorun"
require "minitest/mock"
require "json"
require "stringio"

# Stand-ins for the parts of Sidekiq, sidekiq-cron and sidekiq-scheduler the gem touches, modeled on
# Sidekiq 8.1, sidekiq-cron 2.4 and sidekiq-scheduler 6.0. Tests never load the real gems or open sockets.
module Sidekiq
  class Shutdown < Interrupt; end

  class FakeChain
    attr_reader :entries

    def initialize
      @entries = []
    end

    def add(klass, *args)
      @entries << [klass, args]
    end
  end

  class FakeConfig
    attr_reader :client_chain, :server_chain, :hooks

    def initialize
      @client_chain = FakeChain.new
      @server_chain = FakeChain.new
      @hooks = Hash.new { |hash, key| hash[key] = [] }
    end

    def client_middleware
      yield @client_chain
    end

    def server_middleware
      yield @server_chain
    end

    def on(event, &block)
      @hooks[event] << block
    end
  end

  class FakeRedis
    attr_accessor :set_result, :error
    attr_reader :sets

    def initialize
      @set_result = "OK"
      @sets = []
    end

    def set(*args)
      raise error if error

      @sets << args
      set_result
    end
  end

  class << self
    attr_accessor :fake_config, :fake_redis, :fake_schedule, :max_retries

    def configure_server
      yield fake_config
    end

    def redis
      yield fake_redis
    end

    def default_configuration
      { max_retries: max_retries }
    end

    def schedule
      fake_schedule
    end

    def get_schedule(name = nil)
      name ? fake_schedule[name] : fake_schedule
    end
  end

  module Cron
    class Namespace; end

    class Job
      class << self
        attr_accessor :registry, :pushed
      end
      self.registry = []
      self.pushed = []

      attr_reader :name, :cron, :klass, :namespace

      def initialize(input_args = {})
        args = input_args.each_with_object({}) { |(key, value), copy| copy[key.to_s] = value }
        @name = args["name"]
        @cron = args["cron"]
        @klass = args["class"]
        @namespace = args["namespace"] || "default"
        @status = args["status"] || "enabled"
      end

      def enabled?
        @status == "enabled"
      end

      def self.all(_namespace = "default")
        registry
      end

      def enqueue!(_time = Time.now)
        message = { "class" => klass.to_s, "args" => [] }
        CronRadar::Sidekiq::Tagging::ClientMiddleware.new.call(klass, message, "default") { Job.pushed << message }
      end
    end
  end
end

module SidekiqScheduler
  module RedisManager
    class << self
      attr_accessor :states
    end
    self.states = {}

    def self.get_job_state(name)
      states[name]
    end
  end

  class Scheduler
    attr_reader :pushed

    def initialize
      @pushed = []
    end

    def idempotent_job_enqueue(job_name, _time, config)
      message = { "class" => config["class"] || job_name, "args" => [] }
      CronRadar::Sidekiq::Tagging::ClientMiddleware.new.call(message["class"], message, "default") { @pushed << message }
    end
  end
end

require "cronradar/sidekiq"

class ReportWorker
  def self.get_sidekiq_options
    { "retry" => true }
  end
end

class QuietWorker
  def self.get_sidekiq_options
    { "retry" => true, "cronradar" => false }
  end
end

# Records every request instead of sending it, and answers with a fixed status and body.
class RecordingTransport
  attr_reader :requests
  attr_accessor :status, :body, :error

  def initialize(status: 200, body: "{}")
    @requests = []
    @status = status
    @body = body
  end

  def call(uri, request)
    raise error if error

    @requests << [uri, request]
    [status, body]
  end

  def events
    requests.map { |uri, _| uri.path.split("/").last }
  end

  def queries
    requests.map { |uri, _| URI.decode_www_form(uri.query.to_s).to_h }
  end
end

module CronRadarTestSupport
  API_KEY = "ck_app_test_secret".freeze

  def setup
    Sidekiq.fake_config = Sidekiq::FakeConfig.new
    Sidekiq.fake_redis = Sidekiq::FakeRedis.new
    Sidekiq.fake_schedule = {}
    Sidekiq.max_retries = nil
    Sidekiq::Cron::Job.registry = []
    Sidekiq::Cron::Job.pushed = []
    SidekiqScheduler::RedisManager.states = {}
    CronRadar::Sidekiq::CronOptions.clear
    CronRadar::Sidekiq::Tagging.install
    @transport = RecordingTransport.new
    @client = CronRadar::Sidekiq::Client.new(api_key: API_KEY, transport: @transport)
  end

  def capture_stderr
    original = $stderr
    $stderr = StringIO.new
    yield
    $stderr.string
  ensure
    $stderr = original
  end

  def cron_job(attributes)
    Sidekiq::Cron::Job.new({ "class" => "ReportWorker" }.merge(attributes))
  end
end
