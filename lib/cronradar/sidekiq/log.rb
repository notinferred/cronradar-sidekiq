module CronRadar
  module Sidekiq
    # stderr only: monitoring output never goes to stdout or into the job.
    module Log
      PREFIX = "[CronRadar.Sidekiq]".freeze
      @warned = {}
      @mutex = Mutex.new

      module_function

      def info(message)
        $stderr.puts("#{PREFIX} #{message}")
      end

      def warn(message)
        $stderr.puts("#{PREFIX} Warning: #{message}")
      end

      # Schedule warnings repeat on every reconcile, so each is written once per process.
      def warn_once(message)
        first = @mutex.synchronize { @warned[message] ? false : (@warned[message] = true) }
        warn(message) if first
      end

      def debug(message)
        $stderr.puts("#{PREFIX} #{message}") if ENV["CRONRADAR_DEBUG"].to_s.downcase == "true"
      end
    end
  end
end
