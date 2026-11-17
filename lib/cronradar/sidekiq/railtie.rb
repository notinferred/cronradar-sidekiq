module CronRadar
  module Sidekiq
    # Sets up monitoring after the app's initializers, so an explicit CronRadar::Sidekiq.setup there wins.
    class Railtie < ::Rails::Railtie
      config.after_initialize { CronRadar::Sidekiq.setup }
    end
  end
end
