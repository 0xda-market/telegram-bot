# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require_relative "../lib/zero_x_da/market/telegram_bot/weekly_digest_delivery"

class WeeklyDigestDeliveryTest < Minitest::Test
  Bot = ZeroXDA::Market::TelegramBot

  def test_sends_once_only_to_active_bound_brokers_and_admins
    market = Struct.new(:active_users).new(
      [profile("broker", 1), profile("admin", 2), profile("user", 3), profile("broker", 4, status: "disabled"),
       profile("admin", 5, chat: -5), profile("broker", 6, chat: 18), profile("broker", 1)]
    )
    telegram = Object.new
    sent = []
    telegram.define_singleton_method(:send_message) do |chat_id:, text:|
      sent << [chat_id, text]
      raise Bot::TelegramAPI::Error if chat_id == "1"
      {"message_id" => 78}
    end
    Dir.mktmpdir do |dir|
      path = File.join(dir, "digest.pstore")
      service = Bot::WeeklyDigestDelivery.new(market_api: market, telegram_api: telegram, receipts_path: path)
      assert_equal({"eligible" => 2}, service.preview(intent))
      assert_empty sent
      assert_equal({"eligible" => 2, "sent" => 1, "already_attempted" => 0, "unconfirmed" => 1, "failed" => 0}, service.deliver(intent))
      assert_equal [["1", "Дайджест"], ["2", "Дайджест"]], sent
      another = Bot::WeeklyDigestDelivery.new(market_api: market, telegram_api: telegram, receipts_path: path)
      assert_equal 2, another.deliver(intent).fetch("already_attempted")
      assert_equal 2, sent.size
    end
  end

  def test_a_refused_send_may_be_tried_again_but_an_unanswered_one_may_not
    market = Struct.new(:active_users).new([profile("broker", 1), profile("admin", 2)])
    telegram = Object.new
    sent = []
    telegram.define_singleton_method(:send_message) do |chat_id:, text:|
      sent << chat_id
      raise Bot::TelegramAPI::Error.new("Too Many Requests: retry after 3", status: 429) if chat_id == "1" && sent.size == 1
      raise Bot::TelegramAPI::Error, "timeout" if chat_id == "2"
      {"message_id" => 90}
    end
    Dir.mktmpdir do |dir|
      path = File.join(dir, "digest.pstore")
      service = Bot::WeeklyDigestDelivery.new(market_api: market, telegram_api: telegram, receipts_path: path)
      assert_equal({"eligible" => 2, "sent" => 0, "already_attempted" => 0, "unconfirmed" => 1, "failed" => 1}, service.deliver(intent))
      assert_equal({"eligible" => 2, "sent" => 1, "already_attempted" => 1, "unconfirmed" => 0, "failed" => 0}, service.deliver(intent))
      assert_equal %w[1 2 1], sent
    end
  end

  def test_a_test_audience_reaches_only_admins
    market = Struct.new(:active_users).new([profile("broker", 1), profile("admin", 2)])
    assert_equal({"eligible" => 1}, Bot::WeeklyDigestDelivery.new(market_api: market, audience: "admins").preview(intent))
    assert_equal({"eligible" => 2}, Bot::WeeklyDigestDelivery.new(market_api: market).preview(intent))
    assert_raises(ArgumentError) { Bot::WeeklyDigestDelivery.new(market_api: market, audience: "everyone") }
  end

  def test_rejects_other_artifacts_routes_and_multimessage_output_before_reading_users
    service = Bot::WeeklyDigestDelivery.new(market_api: Object.new)
    assert_raises(ArgumentError) { service.preview(intent.merge("artifact_kind" => "mail.digest")) }
    assert_raises(ArgumentError) { service.preview(intent.merge("logical_context" => {"workspace" => "personal"})) }
    assert_raises(ArgumentError) { service.preview(intent.merge("chunks" => intent["chunks"] * 2)) }
  end

  private

  def profile(role, user, status: "active", chat: user)
    {"attributes" => {"role" => role, "status" => status, "telegram_user_id" => user, "telegram_chat_id" => chat}}
  end

  def intent
    {"schema_version" => "prism-porter.delivery-intent.v1", "artifact_kind" => "trading.weekly-digest",
     "artifact_id" => "preview-#{'a' * 64}", "logical_context" => {"workspace" => "market", "channel" => "weekly-digest-preview"},
     "presentation" => {"format" => "plain_text"}, "chunks" => [{"position" => 1, "total" => 1, "text" => "Дайджест"}]}
  end
end
