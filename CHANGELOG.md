# Changelog

All notable changes to this gem are recorded here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added

- A cron expression with fugit's day-AND marker (`0 9 1& * 1`) is declared with `dayMatching: "both"` in sync and in start reports, and the `&` is removed from the schedule sent to CronRadar, whose parser does not accept it. Expressions without the marker send no `dayMatching`.

## [0.1.0] - not yet published

### Added

- Discovery of every sidekiq-cron job and every recurring sidekiq-scheduler entry, declared to CronRadar through `POST /api/v1/sync` shortly after Sidekiq starts and every 15 minutes, from one Sidekiq process at a time. Jobs removed from the schedule are paused.
- Start, complete and fail reporting for scheduled runs through Sidekiq server middleware, with the job ID as the run ID and Sidekiq's retry count as the attempt. A failure is reported once Sidekiq stops retrying the job.
- Schedule translation to five-field cron: seconds fields, time zone suffixes, `@` shortcuts, natural language through Fugit, and sidekiq-scheduler intervals.
- Opt-out with `cronradar_skip: true` in a schedule entry or `sidekiq_options cronradar: false` on the worker, and a per-job `cronradar_grace_period`.
- Automatic setup in Rails through a Railtie, and `CronRadar::Sidekiq.setup` for plain Ruby.
