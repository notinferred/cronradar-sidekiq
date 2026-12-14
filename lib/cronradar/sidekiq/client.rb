require "erb"
require "json"
require "net/http"
require "timeout"
require "uri"
require_relative "log"
require_relative "version"

module CronRadar
  module Sidekiq
    # The CronRadar ingestion API over stdlib Net::HTTP. Every method returns normally:
    # failures are written to stderr and never raised into Sidekiq or the job.
    class Client
      DEFAULT_BASE_URL = "https://cron.life".freeze
      TIMEOUT_SECONDS = 5
      MAX_MESSAGE_LENGTH = 1000
      SOURCE = "sidekiq".freeze
      USER_AGENT = "cronradar-sidekiq/#{VERSION}".freeze

      # transport: callable(uri, request) returning [status, body]; tests replace it.
      def initialize(api_key:, base_url: nil, transport: nil)
        @api_key = api_key
        @base_url = (base_url || DEFAULT_BASE_URL).sub(%r{/+\z}, "")
        @transport = transport || method(:net_http)
      end

      def start_job(key, schedule: nil, grace_period: nil, day_matching: nil, run_id: nil, attempt: nil)
        ping(key, "start", schedule: schedule, gracePeriod: grace_period, dayMatching: day_matching,
                           run_id: run_id, attempt: attempt)
      end

      def complete_job(key, run_id: nil, attempt: nil)
        ping(key, "complete", run_id: run_id, attempt: attempt)
      end

      def fail_job(key, message: nil, run_id: nil, attempt: nil)
        ping(key, "fail", message: message && message[0, MAX_MESSAGE_LENGTH], run_id: run_id, attempt: attempt)
      end

      # Declares the scheduler's registry. "reconcile" pauses this source's monitors that are no longer listed.
      def sync_monitors(monitors, mode:)
        body = JSON.generate(source: SOURCE, version: VERSION, mode: mode, monitors: monitors)
        request = Net::HTTP::Post.new(uri("/api/v1/sync"))
        request.basic_auth(@api_key, "")
        request["Content-Type"] = "application/json"
        request.body = body
        status, response_body = send_request(request, "sync")
        return nil unless status

        result = JSON.parse(response_body.to_s) rescue nil
        report_sync(status, result, monitors.length, mode)
        result
      rescue StandardError => error
        Log.warn("sync failed: #{error.class}: #{error.message}")
        nil
      end

      private

      def ping(key, event, params)
        query = params.reject { |_, value| value.nil? }
        path = "/api/v1/ping/#{ERB::Util.url_encode(key)}/#{ERB::Util.url_encode(@api_key)}/#{event}"
        status, = send_request(Net::HTTP::Post.new(uri(path, query)), "#{event} #{key}")
        Log.warn("#{event} #{key}: HTTP #{status}") if status && status >= 400
        status
      rescue StandardError => error
        Log.warn("#{event} #{key} failed: #{error.class}: #{error.message}")
        nil
      end

      def uri(path, query = {})
        uri = URI.parse(@base_url + path)
        uri.query = URI.encode_www_form(query) unless query.empty?
        uri
      end

      # Logs name the event and monitor, never the URL, because the URL carries the API key.
      def send_request(request, description)
        request["User-Agent"] = USER_AGENT
        status, body = Timeout.timeout(TIMEOUT_SECONDS) { @transport.call(request.uri, request) }
        Log.debug("#{description}: HTTP #{status}")
        [status.to_i, body]
      rescue StandardError => error
        Log.warn("#{description} failed: #{error.class}")
        nil
      end

      def net_http(uri, request)
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl = uri.scheme == "https"
        http.open_timeout = TIMEOUT_SECONDS
        http.read_timeout = TIMEOUT_SECONDS
        http.write_timeout = TIMEOUT_SECONDS if http.respond_to?(:write_timeout=)
        http.ssl_timeout = TIMEOUT_SECONDS if http.use_ssl?
        response = http.start { |connection| connection.request(request) }
        [response.code.to_i, response.body]
      end

      def report_sync(status, result, count, mode)
        unless (200..299).cover?(status)
          Log.warn("sync of #{count} monitor(s) failed: HTTP #{status}")
          return
        end

        Log.info("synced #{count} monitor(s) (#{mode})")
        Array(result && result["errors"]).each do |error|
          Log.warn("monitor #{error['key']} was not synced: #{error['error']}")
        end
      end
    end
  end
end
