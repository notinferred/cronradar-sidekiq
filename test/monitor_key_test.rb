require_relative "test_helper"

class MonitorKeyTest < Minitest::Test
  MonitorKey = CronRadar::Sidekiq::MonitorKey

  def test_derives_a_lowercase_hyphenated_key_from_the_job_name
    assert_equal "nightly-report", MonitorKey.from_name("Nightly report")
    assert_equal "billing-sync-invoices", MonitorKey.from_name("billing::sync_invoices")
    assert_equal "hard-worker-every-5min", MonitorKey.from_name("Hard worker - every 5min")
  end

  def test_the_same_name_always_gives_the_same_key
    assert_equal MonitorKey.from_name("weekly digest"), MonitorKey.from_name("weekly digest")
  end

  def test_a_name_without_ascii_letters_gets_a_stable_hashed_key
    key = MonitorKey.from_name("日次レポート")

    assert_match(/\Asidekiq-[0-9a-f]{8}\z/, key)
    assert_equal key, MonitorKey.from_name("日次レポート")
  end

  def test_keys_over_100_characters_keep_91_characters_and_an_8_character_hash
    name = "a" * 60 + "-" + "b" * 60
    key = MonitorKey.from_name(name)

    assert_equal 100, key.length
    assert_equal name[0, 91] + "-" + Digest::SHA256.hexdigest(name)[0, 8], key
    refute_equal key, MonitorKey.from_name(name + "c")
  end

  def test_shortening_drops_hyphens_before_the_hash
    key = MonitorKey.shorten("a" * 90 + "-" + "b" * 20)

    assert_equal "a" * 90 + "-" + Digest::SHA256.hexdigest("a" * 90 + "-" + "b" * 20)[0, 8], key
  end

  def test_keys_within_the_limit_are_unchanged
    assert_equal "x" * 100, MonitorKey.shorten("x" * 100)
  end

  def test_display_names
    assert_equal "Nightly Report", MonitorKey.display_name("nightly_report")
    assert_equal "Send Digest", MonitorKey.display_name("send-digest")
    assert_equal "Hard worker - every 5min", MonitorKey.display_name("Hard worker - every 5min")
  end
end
