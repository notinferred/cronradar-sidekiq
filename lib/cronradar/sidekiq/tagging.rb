require_relative "discovery"
require_relative "log"

module CronRadar
  module Sidekiq
    # Marks the jobs a scheduler enqueues with their monitor, so the server middleware reports
    # scheduled runs and leaves the same worker's ad hoc perform_async calls alone.
    module Tagging
      PAYLOAD_KEY = "cronradar_monitor".freeze
      THREAD_KEY = :cronradar_sidekiq_monitor

      module_function

      # Runs the scheduler's enqueue with the monitor visible to the client middleware on this thread.
      def enqueuing(monitor)
        previous = Thread.current[THREAD_KEY]
        Thread.current[THREAD_KEY] = monitor
        yield
      ensure
        Thread.current[THREAD_KEY] = previous
      end

      def current
        Thread.current[THREAD_KEY]
      end

      def payload(monitor)
        tag = { "key" => monitor.key, "schedule" => monitor.schedule, "grace_period" => monitor.grace_period }
        tag["day_matching"] = monitor.day_matching if monitor.day_matching
        tag
      end

      # Each scheduler's monitor lookup is guarded: a failure means the run goes unreported, never unenqueued.
      def monitor_for
        yield
      rescue StandardError => error
        Log.warn("could not identify a scheduled job's monitor: #{error.class}: #{error.message}")
        nil
      end

      def install
        if defined?(::Sidekiq::Cron::Job) && !(::Sidekiq::Cron::Job < CronJobHook)
          ::Sidekiq::Cron::Job.prepend(CronJobHook)
        end
        if defined?(::SidekiqScheduler::Scheduler) && !(::SidekiqScheduler::Scheduler < SchedulerHook)
          ::SidekiqScheduler::Scheduler.prepend(SchedulerHook)
        end
      end

      module CronJobHook
        def initialize(input_args = {})
          Tagging.monitor_for { CronOptions.remember(input_args) }
          super
        end

        def enqueue!(*args)
          Tagging.enqueuing(Tagging.monitor_for { Discovery.cron_monitor(self) }) { super }
        end
      end

      module SchedulerHook
        def idempotent_job_enqueue(job_name, *args)
          Tagging.enqueuing(Tagging.monitor_for { Discovery.scheduler_monitor(job_name) }) { super }
        end
      end

      # Sidekiq client middleware: copies the monitor of the enqueuing scheduler into the job payload.
      class ClientMiddleware
        def call(_worker_class, job, _queue, _redis_pool = nil)
          begin
            monitor = Tagging.current
            job[PAYLOAD_KEY] = Tagging.payload(monitor) if monitor && !job.key?(PAYLOAD_KEY)
          rescue StandardError => error
            Log.warn("could not mark a scheduled job: #{error.class}: #{error.message}")
          end
          yield
        end
      end
    end
  end
end
