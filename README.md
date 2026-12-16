# CronRadar for Sidekiq

Monitoring for every scheduled Sidekiq job: install the gem, and each sidekiq-cron job and sidekiq-scheduler entry is registered with CronRadar, watched for missed runs, and reported when it fails, with no per-job setup.

Install the tested source revision with Bundler and Git. Version 0.1.0 is not on RubyGems yet. You can also use [HTTP check-ins](https://docs.cronradar.com/api-reference) if your build only accepts registry packages.

## Install

```bash
bundle add cronradar-sidekiq --git=https://github.com/notinferred/cronradar-sidekiq.git --ref=03c305b359c74ba72d97e65beef31e730f54dbcf
```

Requires Ruby 2.7 or later, Sidekiq 7 or 8, and either [sidekiq-cron](https://github.com/sidekiq-cron/sidekiq-cron) or [sidekiq-scheduler](https://github.com/sidekiq-scheduler/sidekiq-scheduler) (or both). The gem has no other runtime dependency; it talks to CronRadar with Ruby's standard `net/http`.

## Setup

The only required configuration is the API key, read from `CRONRADAR_API_KEY` in the Sidekiq process:

```bash
export CRONRADAR_API_KEY="$(cat /run/secrets/cronradar-api-key)"
```

Get the key from the CronRadar dashboard at [app.cronradar.com](https://app.cronradar.com), in your application's settings. Keys have the form `ck_app_<application>_<secret>`.

Create a separate CronRadar application and API key for production, staging, and development. Store the key in your deployment platform's secret manager; never commit it, print it, or reuse a production key outside production.

**Time zones.** CronRadar evaluates every schedule in the application's time zone, set in the application's settings in CronRadar (UTC when unset). sidekiq-cron and sidekiq-scheduler run a schedule without a zone in the Sidekiq server's local time zone. Set the CronRadar application's time zone to the zone your schedules run in, or a job that runs at 02:00 in New York is expected at 02:00 UTC.

## Quickstart

**Rails.** Adding the gem is the whole setup. A Railtie installs monitoring in every Sidekiq server process after your initializers run; web processes are left unchanged. Restart Sidekiq after `bundle add`.

**Plain Ruby.** Call `CronRadar::Sidekiq.setup` in the server configuration after requiring your scheduler. This example uses sidekiq-cron. If you use sidekiq-scheduler, change the second line to `require "sidekiq-scheduler"`.

```ruby
require "sidekiq"
require "sidekiq-cron"
require "cronradar/sidekiq"

CronRadar::Sidekiq.setup
```

Then start Sidekiq as usual (`bundle exec sidekiq -r ./config/sidekiq.rb`). About ten seconds after startup, every scheduled job appears in your CronRadar application, and each run reports its start, completion or failure.

## Discovery and opt-out

Every job in the schedule is monitored by default. Both schedulers are read from Redis, so jobs loaded from a schedule file, added at runtime, or created from another process are all found.

### sidekiq-cron

```yaml
# config/schedule.yml
nightly_report:
  cron: "0 2 * * *"
  class: "NightlyReportJob"

import_feeds:
  cron: "*/15 * * * *"
  class: "ImportFeedsJob"
  cronradar_grace_period: 600

internal_cleanup:
  cron: "@hourly"
  class: "CleanupJob"
  cronradar_skip: true
```

The same options work in code, in the Sidekiq server process:

```ruby
Sidekiq::Cron::Job.create(name: "weekly_digest", cron: "0 9 * * mon", class: "WeeklyDigestJob", cronradar_grace_period: 900)
```

sidekiq-cron stores only its own fields in Redis, so the gem remembers `cronradar_skip` and `cronradar_grace_period` when the job is defined in a Sidekiq server process (the schedule file is loaded in each one). For a job created from a web process or console, opt out on the worker instead.

### sidekiq-scheduler

```yaml
# config/sidekiq.yml
:scheduler:
  :schedule:
    nightly_report:
      cron: "0 2 * * *"
      class: NightlyReportJob
    refresh_cache:
      every: "30m"
      class: RefreshCacheJob
    internal_cleanup:
      cron: "0 * * * *"
      class: CleanupJob
      cronradar_skip: true
```

Entries with `cron`, `every` or `interval` are monitored. `at` and `in` entries run once and are not. Entries that are disabled (`enabled: false` or switched off in the Sidekiq web UI) or limited to another `rails_env` are left out, so CronRadar pauses them.

### Opt out on the worker

`sidekiq_options cronradar: false` opts out every schedule entry that runs the worker:

```ruby
class CleanupJob
  include Sidekiq::Job
  sidekiq_options cronradar: false

  def perform
    Rails.cache.cleanup
  end
end
```

### Monitor keys and names

The monitor key comes from the schedule entry's name: lowercase, with every run of other characters replaced by a hyphen. `nightly_report` becomes `nightly-report`, and a sidekiq-cron job in a namespace other than `default` is prefixed with the namespace (`billing-nightly-report`). A key longer than 100 characters keeps its first 91 characters and ends with a hyphen and 8 hex characters of its SHA-256, so it stays stable and distinct. Renaming an entry creates a new monitor and pauses the old one.

### Schedule translation

| Schedule as written | Sent to CronRadar |
| --- | --- |
| `0 2 * * *` | `0 2 * * *` |
| `@daily`, `@hourly`, `@weekly`, `@monthly`, `@yearly` | unchanged |
| `30 0 2 * * *` (sidekiq-cron seconds field) | `0 2 * * *` |
| `0 2 * * * America/New_York` | `0 2 * * *`, with a warning to set the application's time zone |
| `every day at 5pm` (sidekiq-cron natural language) | `0 17 * * *` |
| `0 9 1& * 1` (fugit day-AND marker `&`) | `0 9 1 * 1`, with `dayMatching: "both"`; without the marker nothing is sent and CronRadar matches either day field |
| `every: "30m"` (sidekiq-scheduler) | `*/30 * * * *`, with a 1,800-second grace period |
| `every: "6h"` | `0 */6 * * *`, with a 21,600-second grace period |

An interval starts when the scheduler starts, not on the hour, so it is declared with a grace period of one whole interval unless `cronradar_grace_period` sets another. Intervals that do not divide an hour or a day evenly (`7m`, `90m`), schedules that run more often than once a minute (`*/10 * * * * *`, `every: "30s"`) and `@reboot` have no five-field form: the job keeps running, and a warning on stderr names it as not monitored. CronRadar tracks runs to the minute, and a job that runs every few seconds would quickly use up the per-key limit of 60 reports a minute.

## Lifecycle

The gem adds Sidekiq server middleware that reports each scheduled run:

- **start** when the job begins, with its schedule so a deleted monitor registers again
- **complete** when `perform` returns
- **fail** with the exception's class and message (at most 1,000 characters) when Sidekiq will not retry the job again

Each report carries the job ID as `run_id` and Sidekiq's retry number as `attempt`, so CronRadar pairs a retry with its run.

**Retries.** A failure is reported only after Sidekiq's retries are exhausted, matching CronRadar's Hangfire integration. Sidekiq's default is 25 retries over about 21 days, so set a small retry count on scheduled workers if you want to hear about a failure soon:

```ruby
class NightlyReportJob
  include Sidekiq::Job
  sidekiq_options retry: 3

  def perform
    NightlyReport.generate
  end
end
```

`retry: false` or `retry: 0` reports the first failure. `retry_for` is honored. A `sidekiq_retries_exhausted` hook and `sidekiq_retry_in` returning `:kill` or `:discard` are not visible to the middleware, so such a job's failure may go unreported. A job interrupted by a Sidekiq shutdown is not reported as failed, because Sidekiq runs it again.

Only runs the scheduler enqueues in a Sidekiq server process are reported. Calling `NightlyReportJob.perform_async` yourself, or **Enqueue now** in the Sidekiq web UI, runs the job without a report, so a manual run never counts as a scheduled one. ActiveJob classes are reported the same way; a job that ActiveJob's own `retry_on` re-enqueues is reported complete for that attempt.

Manual lifecycle calls are not needed: see [Discovery and opt-out](#discovery-and-opt-out).

## Reference

### `CronRadar::Sidekiq.setup(api_key: nil) -> nil`

Installs monitoring in Sidekiq server processes. Rails apps get this call from the Railtie; call it yourself in plain Ruby, or in a Rails initializer to pass the key in code.

| Parameter | Type | Default | Notes |
| --- | --- | --- | --- |
| `api_key` | `String` or `nil` | `ENV["CRONRADAR_API_KEY"]` | Read when the server process configures Sidekiq. |

It adds the client middleware that marks scheduler-enqueued jobs, the server middleware that reports their runs, and a background thread that declares the schedule about ten seconds after startup and every 15 minutes after. Repeated calls do nothing. It never raises: a problem is written to stderr and Sidekiq starts unmonitored.

```ruby
# config/initializers/cronradar.rb
CronRadar::Sidekiq.setup(api_key: Rails.application.credentials.cronradar_api_key)
```

### Schedule options

| Option | Where | Effect |
| --- | --- | --- |
| `cronradar_skip: true` | sidekiq-cron job or sidekiq-scheduler entry | The entry is not monitored. |
| `cronradar_grace_period: 600` | sidekiq-cron job or sidekiq-scheduler entry | Grace in whole seconds, at least 60. Smaller or non-numeric values are ignored with a warning. |
| `sidekiq_options cronradar: false` | worker class | Every entry that runs the worker is not monitored. |

A grace period or schedule edited in the CronRadar dashboard stays until the schedule declares a different value.

### Sync

Discovered jobs are declared with `POST /api/v1/sync` as source `sidekiq` in `reconcile` mode, from one Sidekiq process at a time (a Redis key, `cronradar:sidekiq:reconcile:<hash>`, expires before the next run). A job no longer in the schedule is paused, never deleted, and resumes if it returns. If a scheduler's registry cannot be read, that declaration is sent as `upsert` instead, so nothing is paused.

## Configuration

| Environment variable | Required | Default | Purpose |
| --- | --- | --- | --- |
| `CRONRADAR_API_KEY` | yes | none | The CronRadar application's API key. |
| `CRONRADAR_BASE_URL` | no | `https://cron.life` | Ingestion endpoint; change it only for a local CronRadar. |
| `CRONRADAR_DEBUG` | no | `false` | `true` writes every request's event, monitor and HTTP status to stderr. |

Every request times out after 5 seconds. All output goes to stderr with the prefix `[CronRadar.Sidekiq]`; the API key is never written.

## Error handling

Monitoring never changes what your jobs do:

| Situation | Gem behavior | Sidekiq behavior |
| --- | --- | --- |
| CronRadar unreachable or slow | Gives up after 5 seconds, writes a warning | Job runs and finishes normally |
| HTTP 4xx or 5xx | Writes the status as a warning | Unchanged |
| Your job raises | Reports a final failure, then re-raises the same exception | Normal retry and dead-set handling |
| Sync rejects one job (invalid schedule, plan limit) | Writes `monitor <key> was not synced: <reason>` | Unchanged |
| Schedule has no five-field form | Writes `... is not monitored: <reason>` once | Job still runs on its schedule |
| `CRONRADAR_API_KEY` missing | Writes one warning, installs nothing | Unchanged |

## Troubleshooting

**No jobs appear in CronRadar.** Check the Sidekiq server's stderr for `[CronRadar.Sidekiq]` lines. `CRONRADAR_API_KEY is not set` means the server process does not see the key; set it where Sidekiq runs, not only in the web process. `neither sidekiq-cron nor sidekiq-scheduler is loaded` means the scheduler gem is not required in that process. In plain Ruby, call `setup` after requiring the scheduler. Then confirm the key reaches CronRadar without printing it:

```bash
printf 'user = "%s:"\n' "$CRONRADAR_API_KEY" | curl --fail-with-body --silent --show-error --max-time 5 -K - "https://cron.life/api/v1/sync/status"
```

**A job is listed but never reports a run.** The run must be enqueued by the scheduler; `perform_async` and web UI **Enqueue now** runs are not reported. Check that the job is enabled in the scheduler and that Sidekiq processes its queue.

**Jobs are reported late by a few hours.** The CronRadar application's time zone differs from the zone your schedules run in. Set it in the application's settings.

**A job is missing and stderr says it is not monitored.** Its schedule runs more often than once a minute, uses an interval that does not divide an hour or a day, or is `@reboot`. Rewrite it as a five-field cron expression.

**A failure was reported days after the run.** Sidekiq was still retrying. Lower `retry` on the worker.

**`HTTP 401`** means the key is wrong or revoked; **`HTTP 429`** means more than 60 reports a minute for one key.

## Verification

1. Restart Sidekiq with `CRONRADAR_API_KEY` set, and wait ten seconds.
2. Confirm each scheduled job appears in the intended CronRadar application with its schedule, using `GET /api/v1/sync/status` as shown in Troubleshooting or the dashboard.
3. Wait for one job's next scheduled run and confirm a terminal `success` result in CronRadar; discovery alone does not prove a run is reported. To check sooner, add a harmless entry that runs every minute (`cron: "* * * * *"`), confirm its run, then remove it; the next declaration pauses its monitor.
4. Send a test alert from the application's Alerts tab and confirm it arrives at your destination.

## Migration

From manual pings or another monitor: keep the old reports until the gem's monitors show a successful run, then remove them. To keep a monitor's history, name the schedule entry so its derived key matches the old monitor key (`nightly_report` for `nightly-report`). Removing the gem stops reports and declarations; existing monitors then alert as missed until you pause or delete them, so pause them first if you remove it on purpose.

## Links

- Documentation: [docs.cronradar.com/integrations/sidekiq](https://docs.cronradar.com/integrations/sidekiq)
- HTTP API: [docs.cronradar.com/api-reference](https://docs.cronradar.com/api-reference)
- OpenAPI contract: [docs.cronradar.com/openapi.json](https://docs.cronradar.com/openapi.json)
- [Tested source on GitHub](https://github.com/notinferred/cronradar-sidekiq/tree/03c305b359c74ba72d97e65beef31e730f54dbcf)
- Source: [github.com/notinferred/cronradar-sidekiq](https://github.com/notinferred/cronradar-sidekiq)
- Support: support@cronradar.com

## License

MIT. See [LICENSE](LICENSE).
