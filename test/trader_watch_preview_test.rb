# © 2026 aiaiaiai · aiaiaiai.org
# frozen_string_literal: true

require_relative "test_helper"
require "minitest/mock"
require "zero_x_da/market/telegram_bot/trader_watch_preview"

class TraderWatchPreviewTest < Minitest::Test
  def test_only_public_fields_reach_the_preview_route
    preview = ZeroXDA::Market::TelegramBot::TraderWatchPreview.new(hub_base_url: "https://hub.example/prism", token: "hub-token")
    id = "trading-lab-lead-opening-1"
    payload = { "schema_version" => "trading-lab.lead-opening.v1", "venue" => "OKX",
      "trader_code" => "ABC", "instrument" => "BTC-USDT", "side" => "long",
      "exchange_opened_at" => "2026-11-29T00:00:00Z", "observed_at" => "2026-11-29T00:00:01Z",
      "detection_lag_seconds" => "1" }
    artifact = { "artifact_id" => id, "artifact_kind" => "trading.lead-opening", "payload" => payload }
    expires = "2026-11-29T00:15:00Z"
    row = { "notification_id" => 1, "owner_ref" => "private", "expires_at" => expires,
      "artifact" => artifact.merge("extra" => "private", "payload" => payload.merge("owner_ref" => "private")) }

    http = Minitest::Mock.new
    receipt = Struct.new(:code, :body).new("200", JSON.generate(status: "rendered", artifact_id: id))
    http.expect(:request, receipt) do |request|
      assert_equal "/prism/api/v1/trader-watch/preview", request.path
      assert_equal "Bearer hub-token", request["authorization"]
      assert_equal({"artifact" => artifact, "expires_at" => expires}, JSON.parse(request.body))
      true
    end
    Net::HTTP.stub(:start, ->(*, **, &block) { block.call(http) }) { preview.render(row) }
    http.verify
  end

  def test_a_v2_opening_is_rebuilt_at_every_level
    quote = { "status" => "fresh", "last" => "101.0", "bid" => "101.0", "ask" => "102.0", "entry_price" => "102.0",
              "entry_slippage_bps" => "200.0", "exchange_updated_at" => "a", "fetched_at" => "b" }
    stake = { "leverage" => "10.0", "margin" => nil, "size" => "2.0", "open_price" => "100.0" }
    record = { "verdict" => "mixed", "trades_measured" => 25, "min_trades" => 20, "hit_rate" => nil, "hit_rate_lower_bound" => nil,
               "average_return" => nil }
    payload = { "schema_version" => "trading-lab.lead-opening.v2", "venue" => "OKX", "trader_code" => "ABC", "instrument" => "BTC-USDT-SWAP",
                "side" => "long", "exchange_opened_at" => "x", "observed_at" => "y", "detection_lag_seconds" => "1",
                "stake" => stake, "quote" => quote, "trader_record" => record }
    row = ->(extra) { { "notification_id" => 3, "expires_at" => "z", "owner_ref" => "private",
                        "artifact" => { "artifact_id" => "trading-lab-lead-opening-3", "artifact_kind" => "trading.lead-opening",
                                        "payload" => payload.merge(extra) } } }
    preview = ZeroXDA::Market::TelegramBot::TraderWatchPreview
    leaky = row.call("owner_ref" => "private", "stake" => stake.merge("note" => "private"), "quote" => quote.merge("note" => "private"))
    assert_equal payload, preview.artifact(leaky).dig("artifact", "payload")
    assert_raises(ArgumentError) { preview.artifact(row.call("stake" => stake.merge("leverage" => 10))) }
    assert_raises(ArgumentError) { preview.artifact(row.call("trader_record" => record.merge("trades_measured" => "25"))) }
    assert_raises(ArgumentError) { preview.artifact(row.call("quote" => nil)) }
    assert_raises(ArgumentError) { preview.artifact(row.call("schema_version" => "trading-lab.lead-opening.v3")) }
  end

  def test_a_v2_close_carries_the_price_at_delivery_or_null_and_falls_back_to_v1
    stake = { "leverage" => "10.0", "margin" => "20.0", "size" => "2.0", "open_price" => "100.0" }
    record = { "verdict" => "mixed", "trades_measured" => 25, "min_trades" => 20, "hit_rate" => nil, "hit_rate_lower_bound" => nil,
               "average_return" => nil }
    v1 = { "schema_version" => "trading-lab.lead-close.v1", "venue" => "OKX", "trader_code" => "ABC", "instrument" => "BTC-USDT-SWAP",
           "side" => "long", "stake" => stake, "close_price" => "112.0", "exchange_opened_at" => "a", "exchange_closed_at" => "b",
           "observed_at" => "c", "held_seconds" => "65", "trader_return" => "0.12", "trader_return_levered" => "1.2",
           "follower_return" => "0.17", "follower_unmeasured_reason" => nil, "trader_record" => record }
    delivery = { "mark_price" => "104.0", "observed_at" => "d" }
    payload = v1.merge("schema_version" => "trading-lab.lead-close.v2", "at_delivery" => delivery)
    row = ->(extra) { { "notification_id" => 4, "expires_at" => "z", "owner_ref" => "private",
                        "artifact" => { "artifact_id" => "trading-lab-lead-close-4", "artifact_kind" => "trading.lead-close",
                                        "payload" => payload.merge(extra) } } }
    preview = ZeroXDA::Market::TelegramBot::TraderWatchPreview
    built = preview.artifact(row.call("at_delivery" => delivery.merge("note" => "private")))
    assert_equal payload, built.dig("artifact", "payload")
    assert_nil preview.artifact(row.call("at_delivery" => nil)).dig("artifact", "payload", "at_delivery")
    assert_raises(ArgumentError) { preview.artifact(row.call("at_delivery" => { "mark_price" => "104.0" })) }
    assert_raises(ArgumentError) { preview.artifact(row.call("at_delivery" => "104.0")) }
    assert_equal v1, preview.older(built).dig("artifact", "payload")
  end

  def test_every_kind_carries_the_trader_entity_and_the_owners_label_and_an_older_lab_may_leave_them_out
    record = { "verdict" => "mixed", "trades_measured" => 25, "min_trades" => 20, "hit_rate" => nil, "hit_rate_lower_bound" => nil,
               "average_return" => nil }
    payload = { "schema_version" => "trading-lab.lead-loss-streak.v1", "venue" => "OKX", "trader_code" => "ABC", "losses" => 3,
                "last_closed_at" => "a", "pnl_ratios" => %w[-0.1], "observed_at" => "b", "trader_record" => record }
    trader = { "id" => "7", "name" => "Sky", "avatar" => "https://static.okx.com/a.png", "identities" => [{ "venue" => "okx", "code" => "ABC" }] }
    row = ->(extra) { { "notification_id" => 5, "expires_at" => "z", "artifact" => { "artifact_id" => "trading-lab-lead-loss-streak-5",
                                                                                      "artifact_kind" => "trading.lead-loss-streak", "payload" => payload.merge(extra) } } }
    preview = ZeroXDA::Market::TelegramBot::TraderWatchPreview
    built = preview.artifact(row.call("trader" => trader.merge("note" => "private"), "owner_label" => "Мій", "trader_name" => "loose"))
    assert_equal payload.merge("trader" => trader, "owner_label" => "Мій"), built.dig("artifact", "payload")
    assert_equal payload, preview.artifact(row.call({})).dig("artifact", "payload"), "an older lab sends neither"
    assert_nil preview.artifact(row.call("trader" => nil, "owner_label" => nil)).dig("artifact", "payload", "trader")
    [trader.merge("identities" => []), trader.merge("id" => 7), trader.except("avatar"), "Sky",
     trader.merge("identities" => [{ "venue" => "okx" }])].each do |bad|
      assert_raises(ArgumentError) { preview.artifact(row.call("trader" => bad)) }
    end
    assert_raises(ArgumentError) { preview.artifact(row.call("owner_label" => 7)) }
  end

  def test_the_original_opening_reader_is_still_available
    row = { "notification_id" => 1, "expires_at" => "2026-11-29T00:15:00Z",
            "artifact" => { "artifact_id" => "trading-lab-lead-opening-1", "artifact_kind" => "trading.lead-opening",
                            "payload" => { "schema_version" => "trading-lab.lead-opening.v1", "venue" => "OKX", "trader_code" => "ABC",
                                           "instrument" => "BTC-USDT-SWAP", "side" => "long", "exchange_opened_at" => "x",
                                           "observed_at" => "y", "detection_lag_seconds" => "1" } } }
    preview = ZeroXDA::Market::TelegramBot::TraderWatchPreview
    assert_equal preview.artifact(row), preview.opening(row)
  end
end
