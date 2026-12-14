require_relative "log"
require_relative "tagging"

module CronRadar
  module Sidekiq
    # Sidekiq server middleware: reports start, complete and fail for scheduled runs. A failure is
    # reported only when Sidekiq will not retry the job again; the job's exception is always re-raised.
    class ServerMiddleware
      DEFAULT_MAX_RETRIES = 25

      def initialize(client)
        @client = client
      end

      def call(worker, job, _queue)
        monitor = job[Tagging::PAYLOAD_KEY]
        return yield unless monitor.is_a?(Hash) && monitor["key"]

        run = { run_id: job["jid"], attempt: attempt(job) }
        @client.start_job(monitor["key"], schedule: monitor["schedule"], grace_period: monitor["grace_period"],
                                          day_matching: monitor["day_matching"], **run)
        # Exception, not StandardError: every failure is observed, then re-raised unchanged.
        begin
          result = yield
        rescue Exception => error
          report_failure(monitor["key"], worker, job, error, run)
          raise
        end
        @client.complete_job(monitor["key"], **run)
        result
      end

      private

      # Zero-based: Sidekiq sets retry_count to 0 after the first failure, so the first retry is attempt 1.
      def attempt(job)
        job["retry_count"].nil? ? 0 : job["retry_count"].to_i + 1
      end

      def report_failure(key, worker, job, error, run)
        return if shutdown?(error) || retried?(worker, job)

        @client.fail_job(key, message: "#{error.class}: #{error.message}", **run)
      rescue StandardError => report_error
        Log.warn("could not report the failure of #{key}: #{report_error.class}")
      end

      # Mirrors Sidekiq::JobRetry: a job with retries left goes back to the retry set.
      def retried?(worker, job)
        retry_option = job["retry"]
        if retry_option.nil? && worker.class.respond_to?(:get_sidekiq_options)
          retry_option = worker.class.get_sidekiq_options["retry"]
        end
        return false unless retry_option

        return Time.now <= failed_at(job) + job["retry_for"].to_f if job["retry_for"]

        next_retry_count = job["retry_count"].nil? ? 0 : job["retry_count"].to_i + 1
        next_retry_count < (retry_option.is_a?(Integer) ? retry_option : max_retries)
      end

      # Sidekiq 8 stores milliseconds, earlier versions seconds; absent before the first failure.
      def failed_at(job)
        value = job["failed_at"]
        return Time.now if value.nil?

        value = value.to_f
        Time.at(value > 100_000_000_000 ? value / 1000.0 : value)
      end

      def max_retries
        configured =
          if ::Sidekiq.respond_to?(:default_configuration)
            ::Sidekiq.default_configuration[:max_retries]
          elsif ::Sidekiq.respond_to?(:options)
            ::Sidekiq.options[:max_retries]
          end
        configured || DEFAULT_MAX_RETRIES
      end

      # A job interrupted by shutdown is pushed back to its queue and runs again.
      def shutdown?(error)
        return false unless defined?(::Sidekiq::Shutdown)

        while error
          return true if error.is_a?(::Sidekiq::Shutdown)

          error = error.cause
        end
        false
      end
    end
  end
end
