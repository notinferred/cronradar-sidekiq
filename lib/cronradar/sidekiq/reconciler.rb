require "digest"
require_relative "discovery"
require_relative "log"

module CronRadar
  module Sidekiq
    # Declares the discovered schedule to CronRadar shortly after Sidekiq starts and every 15 minutes,
    # from one Sidekiq process at a time, so added jobs appear and removed jobs are paused.
    class Reconciler
      INTERVAL_SECONDS = 900
      # The schedulers load their schedules in Sidekiq's startup hooks; this waits for them to finish.
      STARTUP_DELAY_SECONDS = 10

      def initialize(client, api_key:, interval: INTERVAL_SECONDS, startup_delay: STARTUP_DELAY_SECONDS)
        @client = client
        @interval = interval
        @startup_delay = startup_delay
        @lock_key = "cronradar:sidekiq:reconcile:#{Digest::SHA256.hexdigest(api_key)[0, 12]}"
        @mutex = Mutex.new
        @wake = ConditionVariable.new
        @stopped = false
        @thread = nil
      end

      def start
        @mutex.synchronize do
          return if @thread

          @stopped = false
          @thread = Thread.new { run }
          @thread.name = "cronradar-reconcile" if @thread.respond_to?(:name=)
        end
      end

      def stop
        thread = @mutex.synchronize do
          @stopped = true
          @wake.broadcast
          @thread.tap { @thread = nil }
        end
        thread&.join(1)
      end

      # One declaration: reconcile when every registry was read, upsert when one could not be,
      # and nothing when no scheduler is loaded or another process declared within the interval.
      def reconcile_once
        unless Discovery.cron_available? || Discovery.scheduler_available?
          Log.warn_once("neither sidekiq-cron nor sidekiq-scheduler is loaded; no scheduled jobs to declare.")
          return nil
        end
        return nil unless acquire_lock

        result = Discovery.discover
        @client.sync_monitors(result.monitors.map(&:to_sync), mode: result.complete ? "reconcile" : "upsert")
      rescue StandardError => error
        Log.warn("reconcile failed: #{error.class}: #{error.message}")
        nil
      end

      private

      def run
        wait(@startup_delay)
        until stopped?
          reconcile_once
          wait(@interval)
        end
      end

      def wait(seconds)
        @mutex.synchronize { @wake.wait(@mutex, seconds) unless @stopped }
      end

      def stopped?
        @mutex.synchronize { @stopped }
      end

      # Taken without waiting and expiring before the next run; if Redis cannot answer, declare anyway,
      # because a repeated declaration is harmless and a missing one leaves the dashboard stale.
      def acquire_lock
        acquired = ::Sidekiq.redis { |redis| redis.set(@lock_key, Process.pid.to_s, nx: true, ex: [@interval - 30, 60].max) }
        acquired ? true : false
      rescue StandardError => error
        Log.debug("reconcile lock unavailable: #{error.class}")
        true
      end
    end
  end
end
