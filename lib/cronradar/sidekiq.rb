require_relative "sidekiq/version"
require_relative "sidekiq/log"
require_relative "sidekiq/monitor_key"
require_relative "sidekiq/schedule"
require_relative "sidekiq/client"
require_relative "sidekiq/discovery"
require_relative "sidekiq/tagging"
require_relative "sidekiq/server_middleware"
require_relative "sidekiq/reconciler"

module CronRadar
  # Monitors every sidekiq-cron and sidekiq-scheduler job with CronRadar. Rails apps are set up by the
  # Railtie; plain Ruby calls CronRadar::Sidekiq.setup where Sidekiq is configured.
  module Sidekiq
    @setup_done = false

    module_function

    # Installs the middleware and the schedule reconciler in Sidekiq server processes; other
    # processes are left unchanged. Repeated calls do nothing. Never raises.
    def setup(api_key: nil)
      return nil if @setup_done

      @setup_done = true
      require "sidekiq" unless defined?(::Sidekiq.configure_server)
      ::Sidekiq.configure_server { |config| configure_server(config, api_key || ENV["CRONRADAR_API_KEY"]) }
      nil
    rescue StandardError, LoadError => error
      Log.warn("setup failed: #{error.class}: #{error.message}")
      nil
    end

    def configure_server(config, api_key)
      if api_key.to_s.strip.empty?
        Log.warn("CRONRADAR_API_KEY is not set; Sidekiq scheduled jobs are not monitored.")
        return
      end

      client = Client.new(api_key: api_key, base_url: ENV["CRONRADAR_BASE_URL"])
      reconciler = Reconciler.new(client, api_key: api_key)
      Tagging.install
      config.client_middleware { |chain| chain.add(Tagging::ClientMiddleware) }
      config.server_middleware { |chain| chain.add(ServerMiddleware, client) }
      config.on(:startup) do
        Tagging.install
        reconciler.start
      end
      config.on(:shutdown) { reconciler.stop }
    rescue StandardError => error
      Log.warn("setup failed: #{error.class}: #{error.message}")
    end
  end
end

require_relative "sidekiq/railtie" if defined?(::Rails::Railtie)
