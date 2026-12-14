require "json"
require_relative "log"
require_relative "monitor_key"
require_relative "schedule"

module CronRadar
  module Sidekiq
    # Reads the sidekiq-cron and sidekiq-scheduler registries and turns each entry into a monitor.
    module Discovery
      Monitor = Struct.new(:key, :name, :schedule, :grace_period, :day_matching) do
        def to_sync
          { key: key, name: name, schedule: schedule, gracePeriod: grace_period, dayMatching: day_matching }
            .reject { |_, value| value.nil? }
        end
      end

      # complete: false when a registry could not be read in full, so nothing may be paused.
      Result = Struct.new(:monitors, :complete)

      MIN_GRACE_PERIOD = 60

      module_function

      # nil when neither scheduler is loaded in this process, so there is no registry to declare.
      def discover
        return nil unless cron_available? || scheduler_available?

        monitors = []
        complete = true
        sources = []
        sources << -> { cron_jobs.map { |job| cron_monitor(job) } } if cron_available?
        sources << -> { scheduler_entries.map { |name, config| scheduler_monitor(name, config) } } if scheduler_available?
        sources.each do |source|
          begin
            monitors.concat(source.call.compact)
          rescue StandardError => error
            complete = false
            Log.warn("could not read a schedule registry: #{error.class}: #{error.message}")
          end
        end
        Result.new(unique_by_key(monitors), complete)
      end

      def cron_available?
        defined?(::Sidekiq::Cron::Job) ? true : false
      end

      def scheduler_available?
        defined?(::SidekiqScheduler) && ::Sidekiq.respond_to?(:get_schedule) ? true : false
      end

      def cron_jobs
        defined?(::Sidekiq::Cron::Namespace) ? ::Sidekiq::Cron::Job.all("*") : ::Sidekiq::Cron::Job.all
      end

      def scheduler_entries
        ::Sidekiq.get_schedule || {}
      end

      # The monitor for a sidekiq-cron job, or nil when it is disabled, opted out or untranslatable.
      def cron_monitor(job)
        return nil if job.respond_to?(:enabled?) && !job.enabled?

        namespace = job.respond_to?(:namespace) ? job.namespace : nil
        options = CronOptions.for(job.name, namespace)
        return nil if options[:skip] || worker_opted_out?(job.klass)

        key_source = namespace.nil? || namespace == CronOptions.default_namespace ? job.name : "#{namespace}-#{job.name}"
        build(key_source, job.name, Schedule.cron(job.cron), options[:grace_period], "sidekiq-cron")
      end

      # The monitor for a sidekiq-scheduler entry, or nil when it is one-off, disabled, opted out or untranslatable.
      def scheduler_monitor(name, config = nil)
        config ||= (::Sidekiq.respond_to?(:schedule) && ::Sidekiq.schedule || {})[name] || ::Sidekiq.get_schedule(name)
        return nil unless config.is_a?(Hash)

        config = config.each_with_object({}) { |(key, value), copy| copy[key.to_s] = value }
        return nil if truthy?(config["cronradar_skip"]) || !scheduler_enabled?(name, config)
        return nil unless rails_env_matches?(config["rails_env"])
        return nil if worker_opted_out?(config["class"] || name)

        translation =
          if config["cron"]
            Schedule.cron(Array(config["cron"]).first)
          elsif config["every"] || config["interval"]
            Schedule.interval(config["every"] || config["interval"])
          end
        # "at" and "in" entries run once, so there is no schedule to watch.
        return nil unless translation

        build(name, name, translation, config["cronradar_grace_period"], "sidekiq-scheduler")
      end

      def build(key_source, name, translation, grace_override, scheduler)
        unless translation.cron
          Log.warn_once("#{scheduler} job #{name.inspect} is not monitored: #{translation.skipped}.")
          return nil
        end
        if translation.time_zone
          Log.warn_once("#{scheduler} job #{name.inspect} is scheduled in #{translation.time_zone}. CronRadar evaluates " \
                        "schedules in the application's time zone; set it to #{translation.time_zone} in the application's settings.")
        end
        grace = grace_period(grace_override, name) || translation.grace_period
        Monitor.new(MonitorKey.from_name(key_source), MonitorKey.display_name(name), translation.cron, grace,
                    translation.day_matching)
      end

      def grace_period(value, name)
        return nil if value.nil?

        seconds = Integer(value)
        return seconds if seconds >= MIN_GRACE_PERIOD

        Log.warn_once("cronradar_grace_period for #{name.inspect} is below #{MIN_GRACE_PERIOD} seconds and is ignored.")
        nil
      rescue ArgumentError, TypeError
        Log.warn_once("cronradar_grace_period for #{name.inspect} is not a whole number of seconds and is ignored.")
        nil
      end

      # `sidekiq_options cronradar: false` on the worker class opts every schedule of that worker out.
      def worker_opted_out?(class_name)
        klass = class_name.is_a?(Module) ? class_name : Object.const_get(class_name.to_s)
        klass.respond_to?(:get_sidekiq_options) && klass.get_sidekiq_options["cronradar"] == false
      rescue StandardError
        false
      end

      def scheduler_enabled?(name, config)
        state = defined?(::SidekiqScheduler::RedisManager) ? ::SidekiqScheduler::RedisManager.get_job_state(name) : nil
        state = state ? JSON.parse(state) : {}
        state.fetch("enabled", config.fetch("enabled", true)) ? true : false
      end

      def rails_env_matches?(rails_env)
        return true if rails_env.nil?

        rails_env.to_s.gsub(/\s/, "").split(",").include?(ENV["RAILS_ENV"].to_s)
      end

      def truthy?(value)
        [true, "true", "1", "yes", 1].include?(value)
      end

      def unique_by_key(monitors)
        monitors.each_with_object({}) do |monitor, by_key|
          if by_key.key?(monitor.key)
            Log.warn_once("two schedule entries share the monitor key #{monitor.key}; the last one is monitored.")
          end
          by_key[monitor.key] = monitor
        end.values
      end
    end

    # sidekiq-cron keeps only its own fields in Redis, so the opt-out and grace options written in a
    # schedule file or Sidekiq::Cron::Job.create are remembered when the job is defined in this process.
    module CronOptions
      @options = {}
      @mutex = Mutex.new

      module_function

      def remember(input)
        hash = input.to_h.each_with_object({}) { |(key, value), copy| copy[key.to_s] = value }
        return unless hash.key?("cronradar_skip") || hash.key?("cronradar_grace_period")

        options = { skip: Discovery.truthy?(hash["cronradar_skip"]), grace_period: hash["cronradar_grace_period"] }
        @mutex.synchronize { @options[[hash["namespace"] || default_namespace, hash["name"]]] = options }
      end

      def for(name, namespace)
        @mutex.synchronize { @options.fetch([namespace || default_namespace, name], {}) }
      end

      def default_namespace
        config = defined?(::Sidekiq::Cron) && ::Sidekiq::Cron.respond_to?(:configuration) ? ::Sidekiq::Cron.configuration : nil
        config.respond_to?(:default_namespace) ? config.default_namespace : "default"
      end

      def clear
        @mutex.synchronize { @options.clear }
      end
    end
  end
end
