# © 2026 aiaiaiai · aiaiaiai.org
# SPDX-License-Identifier: MIT
# frozen_string_literal: true

require_relative "test_helper"
require "minitest/mock"
require "zero_x_da/market/telegram_bot/trading_lab_api"
require "socket"
require "stringio"
require "openssl"

class TradingLabAPITest < Minitest::Test
  def build(origin, token = "fake-replay-token", logger: nil)
    ZeroXDA::Market::TelegramBot::TradingLabAPI.new(origin: origin, token: token, logger: logger)
  end

  def test_explicit_infra_private_host_and_port_are_allowed
    assert_instance_of ZeroXDA::Market::TelegramBot::TradingLabAPI,
                       build("http://market-trading-lab:1927")
    assert_instance_of ZeroXDA::Market::TelegramBot::TradingLabAPI,
                       build("http://market-trading-lab-development:1703")
    assert_instance_of ZeroXDA::Market::TelegramBot::TradingLabAPI,
                       build("http://localhost:9293")
    assert_instance_of ZeroXDA::Market::TelegramBot::TradingLabAPI,
                       build("https://trading-lab.example.test")
  end

  def test_arbitrary_cleartext_origins_are_refused
    %w[http://market-trading-lab:1928 http://market-trading-lab:1927/other
       http://market-trading-lab:1703 http://market-trading-lab-development:1927
       http://market-trading-lab-development:1703/other
       http://evil-market-trading-lab:1927 http://127.0.0.2:1927
       http://api.example.test:1927].each do |origin|
      assert_raises(ArgumentError, origin) { build(origin) }
    end
  end

  def test_origin_may_not_contain_userinfo_query_or_fragment
    %w[https://user@trading.example.test https://trading.example.test/?x=1
       https://trading.example.test/#fragment].each do |origin|
      assert_raises(ArgumentError, origin) { build(origin) }
    end
    assert_raises(ArgumentError) { build("http://market-trading-lab:1927", "") }
  end

  def test_payload_validation_before_transport
    client = build("http://market-trading-lab:1927")
    assert_raises(ArgumentError) { client.replay(events: "not an array") }
    assert_raises(ArgumentError) { client.replay(events: [{}] * 501) }
    assert_raises(ArgumentError) { client.replay(events: [], options: "not an object") }
  end

  # Serves one HTTP response on 127.0.0.1 and records the raw request head.
  def with_lab(status, body, logger: nil)
    server = TCPServer.new("127.0.0.1", 0)
    seen = []
    thread = Thread.new do
      client = server.accept
      while (line = client.gets) && line != "\r\n"
        seen << line.chomp
      end
      client.write "HTTP/1.1 #{status} X\r\nContent-Type: application/json\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}"
      client.close
    end
    yield build("http://127.0.0.1:#{server.addr[1]}", logger: logger), seen
  ensure
    thread&.join(2)
    server&.close
  end

  def test_leaders_forwards_sorted_filters_with_service_token
    body = JSON.generate(status: "ok", data: { "traders" => [], "data_version" => "20261105150001" })
    with_lab(200, body) do |client, seen|
      data = client.leaders(options: { "sort" => "pnl_ratio", "limit" => "20", min_lead_days: "90" })
      assert_equal "20261105150001", data["data_version"]
      assert_equal "GET /v1/leaders/okx?limit=20&min_lead_days=90&sort=pnl_ratio HTTP/1.1", seen.first
      assert(seen.any? { |line| line.casecmp?("authorization: Bearer fake-replay-token") })
    end
  end

  def test_leaders_maps_lab_errors
    with_lab(422, JSON.generate(status: "error", error: "invalid_request", message: "limit must be between 1 and 20")) do |client, _|
      error = assert_raises(ArgumentError) { client.leaders(options: { "limit" => "50" }) }
      assert_equal "limit must be between 1 and 20", error.message
    end
    with_lab(422, JSON.generate(status: "error", message: "<script>\n#{'x' * 200}")) do |client, _|
      error = assert_raises(ArgumentError) { client.leaders(options: { "sort" => "luck" }) }
      assert_equal "invalid leaderboard request", error.message
    end
    with_lab(503, JSON.generate(status: "error", error: "upstream_rate_limited")) do |client, _|
      assert_raises(ZeroXDA::Market::TelegramBot::TradingLabAPI::Error) { client.leaders }
    end
  end

  def test_copy_replay_exposes_safe_quote_budget_error_instead_of_generic_validation
    with_lab(422, JSON.generate(status: "error", error: "invalid_request",
                                message: "too many positions to quote in one replay; lower max_positions")) do |client, _|
      error = assert_raises(ArgumentError) { client.copy_replay(unique_code: "9A8534AB09862774") }
      assert_equal "too many positions to quote in one replay; lower max_positions", error.message
    end
  end

  def test_copy_replay_reports_502_with_correlated_safe_metadata
    logger = StringIO.new
    with_lab(502, JSON.generate(status: "error", error: "upstream_unavailable"), logger: logger) do |client, seen|
      assert_raises(ZeroXDA::Market::TelegramBot::TradingLabAPI::Error) do
        client.copy_replay(unique_code: "9A8534AB09862774")
      end
      event = JSON.parse(logger.string, symbolize_names: true)
      assert_equal "market.trading.upstream.unavailable", event[:error_id]
      assert_equal 502, event.dig(:context, :upstream_status)
      assert_equal "copy_replay", event.dig(:context, :operation)
      assert_match(/\A[0-9a-f-]{36}\z/, event[:correlation_id])
      assert(seen.any? { |line| line.casecmp?("x-correlation-id: #{event.fetch(:correlation_id)}") })
      refute_includes JSON.generate(event), "9A8534AB09862774"
      refute_includes JSON.generate(event), "fake-replay-token"
    end
  end

  def test_unavailable_errors_carry_a_stable_code_and_no_internal_details
    error_class = ZeroXDA::Market::TelegramBot::TradingLabAPI::Error
    with_lab(502, JSON.generate(status: "error", error: "upstream_unavailable")) do |client, _|
      error = assert_raises(error_class) { client.copy_replay(unique_code: "9A8534AB09862774") }
      assert_equal "trading_lab_unavailable", error.code
      assert_equal "Trading Lab copy replay is unavailable", error.message
    end
    with_lab(200, "not json") do |client, _|
      error = assert_raises(error_class) { client.leaders }
      assert_equal "trading_lab_unavailable", error.code
      refute_match(/JSON|HTTP|Net::/, error.message)
    end
  end

  def test_job_endpoints_report_outages_and_timeouts_with_codes_and_no_internals
    error_class = ZeroXDA::Market::TelegramBot::TradingLabAPI::Error
    id = "a" * 32
    with_lab(502, JSON.generate(status: "error", error: "upstream_unavailable")) do |client, _|
      error = assert_raises(error_class) { client.start_copy_replay(unique_code: "9A8534AB09862774", owner: "internal-owner") }
      assert_equal ["trading_lab_unavailable", "Trading Lab copy job submit is unavailable"], [error.code, error.message]
    end
    client = build("http://127.0.0.1:9")
    Net::HTTP.stub(:start, ->(*, **, &_block) { raise Net::ReadTimeout }) do
      error = assert_raises(error_class) { client.copy_replay_job(job_id: id, owner: "internal-owner") }
      assert_equal ["trading_lab_timeout", "Trading Lab copy job status did not respond in time"], [error.code, error.message]
    end
    with_lab(503, JSON.generate(status: "error", error: "copy_jobs_busy")) do |busy, _|
      error = assert_raises(ZeroXDA::Market::TelegramBot::TradingLabAPI::JobError) do
        busy.start_copy_replay(unique_code: "9A8534AB09862774", owner: "internal-owner")
      end
      assert_equal [503, "copy_jobs_busy", "copy_jobs_busy"], [error.status, error.code, error.message]
    end
  end

  def test_a_read_timeout_is_reported_as_a_timeout_not_as_an_outage
    error_class = ZeroXDA::Market::TelegramBot::TradingLabAPI::Error
    logger = StringIO.new
    client = build("http://127.0.0.1:9", logger: logger)
    [Net::ReadTimeout, Net::OpenTimeout].each do |timeout|
      Net::HTTP.stub(:start, ->(*, **, &_block) { raise timeout }) do
        error = assert_raises(error_class) { client.copy_replay(unique_code: "9A8534AB09862774") }
        assert_equal "trading_lab_timeout", error.code
        assert_equal "Trading Lab copy replay did not respond in time", error.message
      end
    end
    assert_equal "ReadTimeout", JSON.parse(logger.string.lines.first, symbolize_names: true).dig(:context, :exception_type)
  end

  def test_copy_replay_posts_code_and_options_with_service_token
    body = JSON.generate(status: "ok", data: { "unique_code" => "9A8534AB09862774", "copied" => 3 })
    with_lab(200, body) do |client, seen|
      data = client.copy_replay(unique_code: "9A8534AB09862774", options: { "trade_notional" => "50" })
      assert_equal 3, data["copied"]
      assert_equal "POST /v1/paper/copy-replays HTTP/1.1", seen.first
      assert(seen.any? { |line| line.casecmp?("authorization: Bearer fake-replay-token") })
    end
    client = build("http://market-trading-lab:1927")
    assert_raises(ArgumentError) { client.copy_replay(unique_code: "../x") }
    assert_raises(ArgumentError) { client.copy_replay(unique_code: "9A8534AB09862774", options: "x") }
    assert_raises(ArgumentError) { client.copy_replay(unique_code: "9A8534AB09862774", options: { "x" => "y" * 5000 }) }
  end

  def test_async_copy_replay_uses_opaque_owner_and_accepts_202
    id = "a" * 32
    owner = OpenSSL::HMAC.hexdigest("SHA256", "fake-replay-token", "copy-replay-owner:v1:internal-owner")
    with_lab(202, JSON.generate(status: "ok", data: { job_id: id, state: "queued" })) do |client, seen|
      assert_equal id, client.start_copy_replay(unique_code: "9A8534AB09862774", owner: "internal-owner").fetch("job_id")
      assert_equal "POST /v1/paper/copy-replay-jobs HTTP/1.1", seen.first
      assert(seen.any? { |line| line.casecmp?("x-trading-replay-owner: #{owner}") })
      refute_includes seen.join, "internal-owner"
    end
    with_lab(200, JSON.generate(status: "ok", data: { job_id: id, state: "running" })) do |client, seen|
      assert_equal "running", client.copy_replay_job(job_id: id, owner: "internal-owner").fetch("state")
      assert_equal "GET /v1/paper/copy-replay-jobs/#{id} HTTP/1.1", seen.first
      assert(seen.any? { |line| line.casecmp?("x-trading-replay-owner: #{owner}") })
    end
    with_lab(404, JSON.generate(status: "error", error: "copy_job_not_found")) do |client, _|
      error = assert_raises(ZeroXDA::Market::TelegramBot::TradingLabAPI::JobError) { client.copy_replay_job(job_id: id, owner: "internal-owner") }
      assert_equal [404, "copy_job_not_found"], [error.status, error.code]
    end
  end

  def test_paper_activity_uses_a_private_owner_header
    owner = "b" * 64
    with_lab(200, JSON.generate(status: "ok", data: { items: [] })) do |client, seen|
      assert_equal [], client.paper_activity(owner: owner).fetch("items")
      assert_equal "GET /v1/watch/paper-activity HTTP/1.1", seen.first
      assert(seen.any? { |line| line.casecmp?("x-trading-watch-owner: #{owner}") })
    end
  end

  def test_watched_positions_use_the_same_private_owner
    owner = "a" * 64
    with_lab(200, JSON.generate(status: "ok", data: { subscriptions: [] })) do |client, seen|
      assert_equal [], client.watched_positions(owner: owner).fetch("subscriptions")
      assert_equal "GET /v1/watch/position-subscriptions HTTP/1.1", seen.first
      assert(seen.any? { |line| line.casecmp?("x-trading-watch-owner: #{owner}") })
    end
  end

  def test_watch_owner_is_an_hmac_in_its_own_domain
    client = build("http://market-trading-lab:1927")
    owner = client.watch_owner_reference("user-1")
    assert_equal OpenSSL::HMAC.hexdigest("SHA256", "fake-replay-token", "lead-watch-owner:v1:user-1"), owner
    refute_equal OpenSSL::HMAC.hexdigest("SHA256", "fake-replay-token", "copy-replay-owner:v1:user-1"), owner
    assert_raises(ArgumentError) { client.watch_owner_reference("") }
  end

  def test_the_opening_acknowledgement_posts_the_outcomes_to_the_prism_feed
    with_lab(200, JSON.generate(status: "ok", data: { recorded: 2 })) do |client, seen|
      assert_equal 2, client.prism_watch_acknowledge([{ "id" => 1, "outcome" => "sent" }, { "id" => 2, "outcome" => "undeliverable" }])
      assert_equal "POST /v1/watch/prism-notifications/acks HTTP/1.1", seen.first
    end
    client = build("http://market-trading-lab:1927")
    assert_raises(ArgumentError) { client.prism_watch_acknowledge([]) }
    assert_raises(ArgumentError) { client.prism_watch_acknowledge((1..101).map { |id| { "id" => id, "outcome" => "sent" } }) }
  end

  def test_recommendation_hides_use_the_same_account_owner_on_get_and_put
    owner = "a" * 64
    code = "FE701D3CB0AC0E8F"
    with_lab(200, JSON.generate(status: "ok", data: { hidden_traders: [{ unique_code: code }] })) do |client, seen|
      assert_equal [code], client.recommendation_hides(owner: owner).map { |row| row.fetch("unique_code") }
      assert_equal "GET /v1/watch/recommendation-hides HTTP/1.1", seen.first
      assert(seen.any? { |line| line.casecmp?("x-trading-watch-owner: #{owner}") })
    end
    with_lab(200, JSON.generate(status: "ok", data: { hidden: true })) do |client, seen|
      assert client.hide_recommendation(owner: owner, unique_code: code, label: "Candidate").fetch("hidden")
      assert_equal "PUT /v1/watch/recommendation-hides/#{code} HTTP/1.1", seen.first
      assert(seen.any? { |line| line.casecmp?("x-trading-watch-owner: #{owner}") })
    end
    with_lab(409, JSON.generate(status: "error", error: "recommendation_hide_limit")) do |client, _|
      error = assert_raises(ZeroXDA::Market::TelegramBot::TradingLabAPI::JobError) do
        client.hide_recommendation(owner: owner, unique_code: code, label: "Candidate")
      end
      assert_equal [409, "recommendation_hide_limit"], [error.status, error.code]
    end
  end

  def test_restoring_a_recommendation_deletes_the_owner_hide
    owner = "a" * 64
    code = "FE701D3CB0AC0E8F"
    with_lab(200, JSON.generate(status: "ok", data: { hidden: false })) do |client, seen|
      refute client.restore_recommendation(owner: owner, unique_code: code).fetch("hidden")
      assert_equal "DELETE /v1/watch/recommendation-hides/#{code} HTTP/1.1", seen.first
      assert(seen.any? { |line| line.casecmp?("x-trading-watch-owner: #{owner}") })
    end
  end

  def test_watch_subscribe_sends_owner_code_and_label_and_keeps_named_errors
    owner = "a" * 64
    with_lab(200, JSON.generate(status: "ok", data: { unique_code: "FE701D3CB0AC0E8F", hidden_positions: 0 })) do |client, seen|
      assert_equal 0, client.watch_subscribe(owner: owner, unique_code: "FE701D3CB0AC0E8F", label: "  Kelcrypto  ")["hidden_positions"]
      assert_equal "PUT /v1/watch/subscriptions/FE701D3CB0AC0E8F HTTP/1.1", seen.first
      assert(seen.any? { |line| line.casecmp?("x-trading-watch-owner: #{owner}") })
    end
    with_lab(422, JSON.generate(status: "error", error: "trader_unobservable")) do |client, _|
      error = assert_raises(ZeroXDA::Market::TelegramBot::TradingLabAPI::JobError) do
        client.watch_subscribe(owner: owner, unique_code: "FE701D3CB0AC0E8F", label: "x")
      end
      assert_equal [422, "trader_unobservable"], [error.status, error.code]
    end
    with_lab(409, JSON.generate(status: "error", error: "watch_capacity")) do |client, _|
      error = assert_raises(ZeroXDA::Market::TelegramBot::TradingLabAPI::JobError) do
        client.watch_subscribe(owner: owner, unique_code: "FE701D3CB0AC0E8F", label: "x")
      end
      assert_equal "watch_capacity", error.code
    end
    client = build("http://market-trading-lab:1927")
    assert_raises(ArgumentError) { client.watch_subscribe(owner: owner, unique_code: "../x", label: "x") }
    assert_raises(ArgumentError) { client.watch_subscribe(owner: "nope", unique_code: "FE701D3CB0AC0E8F", label: "x") }
    assert_raises(ArgumentError) { client.watch_subscribe(owner: owner, unique_code: "FE701D3CB0AC0E8F", label: "  ") }
  end

  def test_the_status_of_an_opening_is_read_for_its_owner_and_another_owners_is_nil
    owner = "a" * 64
    with_lab(200, JSON.generate(status: "ok", data: { status: "open", mark_price: "102" })) do |client, seen|
      assert_equal "open", client.opening_status(owner: owner, id: "42")["status"]
      assert_equal "GET /v1/watch/openings/42 HTTP/1.1", seen.first
    end
    with_lab(404, JSON.generate(status: "error", error: "opening_not_found")) do |client, _|
      assert_nil client.opening_status(owner: owner, id: "42")
    end
    assert_raises(ArgumentError) { build("http://market-trading-lab:1927").opening_status(owner: owner, id: "../x") }
  end

  def test_the_budget_is_read_and_set_for_the_owner_and_an_unset_budget_is_nil
    owner = "a" * 64
    with_lab(200, JSON.generate(status: "ok", data: { budget: nil })) do |client, seen|
      assert_nil client.watch_budget(owner: owner)
      assert_equal "GET /v1/watch/budget HTTP/1.1", seen.first
      assert(seen.any? { |line| line.casecmp?("x-trading-watch-owner: #{owner}") })
    end
    with_lab(200, JSON.generate(status: "ok", data: { budget: "300.00" })) do |client, seen|
      assert_equal "300.00", client.set_watch_budget(owner: owner, amount: "300")
      assert_equal "PUT /v1/watch/budget HTTP/1.1", seen.first
      assert(seen.any? { |line| line.casecmp?("content-length: 16") }, "the body is {\"budget\":\"300\"}")
    end
    with_lab(422, JSON.generate(status: "error", error: "invalid_request", message: "budget must be a number of USDT from 10 to 1000000")) do |client, _|
      assert_raises(ArgumentError) { client.set_watch_budget(owner: owner, amount: "5") }
    end
    assert_raises(ArgumentError) { build("http://market-trading-lab:1927").watch_budget(owner: "nope") }
  end

  def test_trader_summary
    with_lab(200, JSON.generate(status: "ok", data: { pnl_ratio_90d: "5.6511" })) do |client, seen|
      assert_equal "5.6511", client.trader_summary("FE701D3CB0AC0E8F")["pnl_ratio_90d"]
      assert_equal "GET /v1/watch/traders/FE701D3CB0AC0E8F/summary HTTP/1.1", seen.first
    end
    client = build("http://market-trading-lab:1927")
    assert_raises(ArgumentError) { client.trader_summary("../x") }
  end

  def test_trader_trades_pass_only_the_filters_given
    with_lab(200, JSON.generate(status: "ok", data: { "trades" => [] })) do |client, seen|
      assert_equal [], client.trader_trades("FE701D3CB0AC0E8F", instrument: "MU", since: "30d", before: "1797600000000000-2")["trades"]
      assert_equal "GET /v1/watch/traders/FE701D3CB0AC0E8F/trades?instrument=MU&since=30d&before=1797600000000000-2 HTTP/1.1", seen.first
    end
    client = build("http://market-trading-lab:1927")
    [{ instrument: "mu" }, { side: "up" }, { since: "1y" }, { before: "soon" }].each do |bad|
      assert_raises(ArgumentError) { client.trader_trades("FE701D3CB0AC0E8F", **bad) }
    end
  end

  def test_trader_scorecard
    card = { verdict: "mixed", trades_measured: 25, follower: { hit_rate_lower_bound: "0.4" } }
    with_lab(200, JSON.generate(status: "ok", data: card)) do |client, seen|
      assert_equal ["mixed", 25], client.trader_scorecard("FE701D3CB0AC0E8F").values_at("verdict", "trades_measured")
      assert_equal "GET /v1/watch/traders/FE701D3CB0AC0E8F/scorecard HTTP/1.1", seen.first
    end
    client = build("http://market-trading-lab:1927")
    assert_raises(ArgumentError) { client.trader_scorecard("../x") }
  end

  def test_trader_activity_asks_for_windows_by_default_and_for_the_latest_bet_only_with_windows_off
    data = { unique_code: "FE701D3CB0AC0E8F", last_position: nil, windows: nil, unavailable: {} }
    with_lab(200, JSON.generate(status: "ok", data: data)) do |client, seen|
      client.trader_activity("FE701D3CB0AC0E8F")
      assert_equal "GET /v1/watch/traders/FE701D3CB0AC0E8F/activity HTTP/1.1", seen.first
    end
    with_lab(200, JSON.generate(status: "ok", data: data)) do |client, seen|
      client.trader_activity("FE701D3CB0AC0E8F", windows: false)
      assert_equal "GET /v1/watch/traders/FE701D3CB0AC0E8F/activity?windows=0 HTTP/1.1", seen.first
    end
    assert_raises(ArgumentError) { build("http://market-trading-lab:1927").trader_activity("../x") }
  end

  def test_paper_bank_and_screening
    with_lab(200, JSON.generate(status: "ok", data: { name: "screened", equity: "1012.4" })) do |client, seen|
      assert_equal "1012.4", client.paper_bank["equity"]
      assert_equal "GET /v1/paper/bank HTTP/1.1", seen.first
    end
    with_lab(200, JSON.generate(status: "ok", data: { screening: nil })) do |client, seen|
      assert_nil client.screening(limit: 3)
      assert_equal "GET /v1/screen/leaders?limit=3 HTTP/1.1", seen.first
    end
    assert_raises(ArgumentError) { build("http://market-trading-lab:1927").screening(limit: 0) }
  end

  def test_a_persons_game_is_read_started_and_ended_for_the_owner
    owner = "a" * 64
    data = { game: nil, choices: { leverage: [1, 2, 3] } }
    with_lab(200, JSON.generate(status: "ok", data: data)) do |client, seen|
      assert_equal [1, 2, 3], client.game(owner: owner).dig("choices", "leverage")
      assert_equal "GET /v1/game HTTP/1.1", seen.first
      assert_includes seen.map(&:downcase), "x-trading-watch-owner: #{owner}"
    end
    with_lab(409, JSON.generate(status: "error", error: "game_running", message: "a game is running")) do |client, seen|
      error = assert_raises(ZeroXDA::Market::TelegramBot::TradingLabAPI::JobError) { client.start_game(owner: owner, cash: 1000, leverage: 3, stake: "0.02") }
      assert_equal ["game_running", "POST /v1/game HTTP/1.1"], [error.code, seen.first]
    end
    with_lab(404, JSON.generate(status: "error", error: "game_not_found", message: "no game is running")) do |client, seen|
      error = assert_raises(ZeroXDA::Market::TelegramBot::TradingLabAPI::JobError) { client.stop_game(owner: owner) }
      assert_equal ["game_not_found", "DELETE /v1/game HTTP/1.1"], [error.code, seen.first]
    end
    with_lab(422, JSON.generate(status: "error", error: "invalid_request", message: "cash must be between 267 and 1000000")) do |client, _seen|
      error = assert_raises(ArgumentError) { client.start_game(owner: owner, cash: 5, leverage: 3, stake: "0.02") }
      assert_equal "cash must be between 267 and 1000000", error.message
    end
  end

  def test_game_news_is_asked_for_and_confirmed_in_the_limits_of_the_lab
    owner = "a" * 64
    with_lab(200, JSON.generate(status: "ok", data: { news: [{ id: "1" }] })) do |client, seen|
      assert_equal [{ "id" => "1" }], client.game_news(owners: [owner])
      assert_equal "POST /v1/game/news HTTP/1.1", seen.first
    end
    with_lab(200, JSON.generate(status: "ok", data: { told: 1 })) do |client, seen|
      assert_equal 1, client.game_news_told(ids: ["1"])
      assert_equal "POST /v1/game/news/acks HTTP/1.1", seen.first
    end
    client = build("http://market-trading-lab:1927")
    [[], [owner] * 501, ["someone"]].each { |owners| assert_raises(ArgumentError) { client.game_news(owners: owners) } }
    [[], ["1"] * 101].each { |ids| assert_raises(ArgumentError) { client.game_news_told(ids: ids) } }
  end

  def test_quant_board
    with_lab(200, JSON.generate(status: "ok", data: { complete: true })) do |client, seen|
      assert_equal true, client.quant_board["complete"]
      assert_equal "GET /v1/paper/quant HTTP/1.1", seen.first
    end
  end

  def test_the_prism_feed_asks_for_schema_2_only_when_told_to
    feed = JSON.generate(status: "ok", data: { notifications: [] })
    with_lab(200, feed) do |client, seen|
      assert_equal [], client.prism_watch_openings(limit: 5)
      assert_equal "GET /v1/watch/prism-notifications?limit=5 HTTP/1.1", seen.first
    end
    with_lab(200, feed) do |client, seen|
      assert_equal [], client.prism_watch_openings(limit: 5, schema: 2)
      assert_equal "GET /v1/watch/prism-notifications?limit=5&schema=2 HTTP/1.1", seen.first
      assert(seen.any? { |line| line.casecmp?("x-trading-watch-close-version: 2") })
    end
    client = build("http://market-trading-lab:1927")
    assert_raises(ArgumentError) { client.prism_watch_openings(schema: 3) }
    assert_raises(ArgumentError) { client.prism_watch_openings(limit: 0, schema: 2) }
  end

  def test_leaders_options_are_checked_before_transport
    client = build("http://market-trading-lab:1927")
    assert_raises(ArgumentError) { client.leaders(options: "sort=pnl") }
    assert_raises(ArgumentError) { client.leaders(options: { "api_key" => "x" }) }
    assert_raises(ArgumentError) { client.leaders(options: { "sort" => "pnl&limit=1" }) }
    assert_raises(ArgumentError) { client.leaders(options: { "sort" => "a" * 33 }) }
  end
end
