require "digest"

module CronRadar
  module Sidekiq
    # Stable monitor keys and display names derived from a schedule entry's name.
    module MonitorKey
      MAX_LENGTH = 100
      HASH_LENGTH = 8

      module_function

      # "Nightly report" -> "nightly-report"; the same name always gives the same key.
      def from_name(name)
        key = name.to_s.downcase.gsub(/[^a-z0-9]+/, "-").gsub(/\A-+|-+\z/, "")
        key = "sidekiq-#{hash_of(name.to_s)}" if key.empty?
        shorten(key)
      end

      # Every CronRadar SDK shortens a derived key the same way: the first 91 characters
      # without trailing hyphens, a hyphen, and 8 hex characters of the full key's SHA-256.
      def shorten(key)
        return key if key.length <= MAX_LENGTH

        key[0, MAX_LENGTH - HASH_LENGTH - 1].sub(/-+\z/, "") + "-" + hash_of(key)
      end

      # "nightly_report" -> "Nightly Report"; names that already contain spaces are kept.
      def display_name(name)
        text = name.to_s.strip
        return text if text.include?(" ")

        text.split(/[-_.:]+/).reject(&:empty?).map { |word| word[0].upcase + word[1..-1] }.join(" ")
      end

      def hash_of(value)
        Digest::SHA256.hexdigest(value)[0, HASH_LENGTH]
      end
    end
  end
end
