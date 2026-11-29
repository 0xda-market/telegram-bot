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
end
