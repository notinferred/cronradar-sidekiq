require_relative "lib/cronradar/sidekiq/version"

Gem::Specification.new do |spec|
  spec.name = "cronradar-sidekiq"
  spec.version = CronRadar::Sidekiq::VERSION
  spec.authors = ["CronRadar"]
  spec.email = ["support@cronradar.com"]
  spec.summary = "CronRadar monitoring for every sidekiq-cron and sidekiq-scheduler job."
  spec.description = "Discovers the scheduled jobs in sidekiq-cron and sidekiq-scheduler, keeps them in sync " \
                     "with CronRadar, and reports each run's start, completion and final failure, with no per-job setup."
  spec.homepage = "https://cronradar.com"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 2.7"

  spec.metadata = {
    "homepage_uri" => "https://cronradar.com",
    "source_code_uri" => "https://github.com/notinferred/cronradar-sidekiq",
    "changelog_uri" => "https://github.com/notinferred/cronradar-sidekiq/blob/main/CHANGELOG.md",
    "bug_tracker_uri" => "https://github.com/notinferred/cronradar-sidekiq/issues",
    "documentation_uri" => "https://docs.cronradar.com/integrations/sidekiq",
    "rubygems_mfa_required" => "true"
  }

  spec.files = Dir["lib/**/*.rb"] + %w[README.md LICENSE CHANGELOG.md]
  spec.require_paths = ["lib"]

  spec.add_dependency "sidekiq", ">= 7.0", "< 9"
end
