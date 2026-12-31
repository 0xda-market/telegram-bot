# frozen_string_literal: true

require_relative "test_helper"
require "fileutils"
require "json"
require "rack/mock"
require "tmpdir"
require "zero_x_da/market/telegram_bot/telegram_mini_app"

class TelegramMiniAppTest < Minitest::Test
  class Service
    attr_reader :requests
    attr_accessor :failure

    def initialize
      @requests = []
    end

    def live_spot(init_data:, body:)
      @requests << [:live, init_data, body]
      { "data" => { "btc" => "0" } }
    end

    def bootstrap(init_data:, locale:)
      raise failure if failure

      @requests << [:bootstrap, init_data, locale]
      {
        "data" => [],
        "meta" => {
          "schema_version" => 1,
          "snapshot_id" => "snapshot-1",
          "generated_at" => "2026-07-31T17:00:00Z",
          "count" => 0,
          "complete" => true,
          "pagination" => "client",
          "currency" => "USDT",
          "locale" => locale
        }
      }
    end

    def set_trader_watch(init_data:, code:, following:)
      @requests << [init_data, code, following]
      { "data" => { "following" => following } }
    end

    def trader_history(init_data:, code:, before:)
      @requests << [init_data, code, before]
      { "data" => {} }
    end

    def paper_activity(init_data:)
      @requests << [:activity, init_data]
      { "data" => [] }
    end

    def paper_signal(init_data:, id:)
      @requests << [:signal, init_data, id]
      { "data" => {} }
    end

    def change_paper_signal(init_data:, id:, action:)
      @requests << [action, init_data, id]
      { "data" => {} }
    end

    def trading_watch(init_data:, kind:)
      @requests << [kind, init_data]
      { "data" => [] }
    end

    def paper_bank(init_data:)
      @requests << [:bank, init_data]
      { "data" => { "equity" => "105" } }
    end

    def quant_board(init_data:)
      @requests << [:quant, init_data]
      { "data" => { "complete" => true } }
    end

    def set_quant_alerts(init_data:, enabled:)
      raise ArgumentError unless [true, false].include?(enabled)

      @requests << [:set_alerts, init_data, enabled]
      { "data" => { "enabled" => enabled } }
    end

    def paper_budget(init_data:)
      @requests << [:budget, init_data]
      { "data" => { "budget" => nil } }
    end

    def set_paper_budget(init_data:, amount:)
      @requests << [:set_budget, init_data, amount]
      { "data" => { "budget" => amount } }
    end

    def paper_replay(init_data:, events:, options: {})
      @requests << [:paper_replay, init_data, events, options]
      { "data" => { "equity" => "1000.0", "net_pnl" => "0.0" } }
    end

    def trading_copy_replay(init_data:, unique_code:, options: {})
      @requests << [:trading_copy_replay, init_data, unique_code, options]
      { "data" => { "unique_code" => unique_code, "copied" => 2 } }
    end

    def start_trading_copy_job(init_data:, unique_code:, options: {})
      @requests << [:start_trading_copy_job, init_data, unique_code, options]
      { "data" => { "job_id" => "a" * 32, "state" => "queued" } }
    end

    def trading_copy_job(init_data:, job_id:)
      @requests << [:trading_copy_job, init_data, job_id]
      { "data" => { "job_id" => job_id, "state" => "running" } }
    end

    def trading_leaders(init_data:, options: {})
      @requests << [:trading_leaders, init_data, options]
      { "data" => { "data_version" => "20261105150001", "traders" => [] } }
    end

    def quote(init_data:, sku:, quantity:, locale:, recipient: nil)
      @requests << [:quote, init_data, sku, quantity, recipient, locale]
      {
        "data" => {
          "type" => "quote",
          "id" => "quote-1",
          "attributes" => { "quantity" => quantity }
        }
      }
    end

    def accept(init_data:, quote_id:)
      @requests << [:accept, init_data, quote_id]
      { "data" => { "type" => "order", "id" => "order-1", "attributes" => { "status" => "pending" } } }
    end

    def refresh(init_data:, order_id:)
      @requests << [:refresh, init_data, order_id]
      { "data" => { "type" => "order", "id" => order_id, "attributes" => { "status" => "succeeded" } } }
    end

    def broker_listings(init_data:)
      @requests << [:broker_listings, init_data]
      { "data" => [] }
    end

    def create_broker_listing(init_data:, sku:, quantity:, price_amount:, currency:)
      @requests << [:create_broker_listing, init_data, sku, quantity, price_amount, currency]
      listing
    end

    def update_broker_listing(init_data:, listing_id:, quantity:, price_amount:, currency:, version:)
      @requests << [:update_broker_listing, init_data, listing_id, quantity, price_amount, currency, version]
      listing
    end

    def withdraw_broker_listing(init_data:, listing_id:, version:)
      @requests << [:withdraw_broker_listing, init_data, listing_id, version]
      listing
    end

    def create_admin_product(init_data:, sku:, attributes:, localization:)
      @requests << [:create_admin_product, init_data, sku, attributes, localization]
      {
        "data" => {
          "type" => "product",
          "id" => sku,
          "attributes" => attributes.merge("version" => 0)
        }
      }
    end

    def listing
      { "data" => { "type" => "broker_listing", "id" => "listing-1", "attributes" => { "status" => "active" } } }
    end
  end

  def setup
    @directory = Dir.mktmpdir
    File.write(File.join(@directory, "index.html"), "<h1>Mini App</h1>")
    File.write(File.join(@directory, "app.js"), "export const ready = true;\n")
    @service = Service.new
    @client = Rack::MockRequest.new(
      ZeroXDA::Market::TelegramBot::TelegramMiniApp.new(service: @service, root: @directory)
    )
  end

  def teardown
    FileUtils.remove_entry(@directory)
  end

  def test_redirects_to_the_trailing_slash_and_serves_static_assets
    redirect = @client.get("/webapp")
    index = @client.get("/webapp/")
    asset = @client.get("/webapp/app.js")

    assert_equal 302, redirect.status
    assert_equal "/webapp/", redirect["location"]
    assert_equal 200, index.status
    assert_equal "<h1>Mini App</h1>", index.body
    assert_equal "no-store", index["cache-control"]
    assert_equal 200, asset.status
    assert_includes asset["cache-control"], "max-age=300"
    assert_includes asset["content-security-policy"], "script-src 'self' https://telegram.org"
    assert_includes asset["content-security-policy"], "style-src 'self'"
    refute_includes asset["content-security-policy"], "unsafe-inline"
  end

  def test_serves_the_complete_catalog_bootstrap
    response = @client.get(
      "/webapp/bootstrap?locale=uk_UA",
      "HTTP_X_TELEGRAM_INIT_DATA" => "signed-init-data"
    )

    assert_equal 200, response.status
    document = JSON.parse(response.body)
    assert_equal true, document.dig("meta", "complete")
    assert_equal "client", document.dig("meta", "pagination")
    assert_equal [[:bootstrap, "signed-init-data", "uk_UA"]], @service.requests
  end

  def test_routes_single_unit_recipient_quote_acceptance_and_order_refresh
    recipient = { mode: "username", username: "recipient" }
    quote = @client.post(
      "/webapp/quotes",
      "HTTP_X_TELEGRAM_INIT_DATA" => "signed-init-data",
      "CONTENT_TYPE" => "application/json",
      input: JSON.generate(sku: "premium_3m", quantity: "1", recipient: recipient, locale: "uk_UA")
    )
    accepted = @client.post(
      "/webapp/quotes/quote-1/accept",
      "HTTP_X_TELEGRAM_INIT_DATA" => "signed-init-data",
      "CONTENT_TYPE" => "application/json",
      input: "{}"
    )
    refreshed = @client.get(
      "/webapp/orders/order-1",
      "HTTP_X_TELEGRAM_INIT_DATA" => "signed-init-data"
    )

    assert_equal 201, quote.status
    assert_equal "ok", JSON.parse(quote.body).fetch("status")
    assert_equal "1", JSON.parse(quote.body).dig("data", "attributes", "quantity")
    assert_equal 201, accepted.status
    assert_equal "ok", JSON.parse(accepted.body).fetch("status")
    assert_equal 200, refreshed.status
    assert_equal(
      [
        [:quote, "signed-init-data", "premium_3m", "1", { "mode" => "username", "username" => "recipient" }, "uk_UA"],
        [:accept, "signed-init-data", "quote-1"],
        [:refresh, "signed-init-data", "order-1"]
      ],
      @service.requests
    )
  end

  def test_routes_administrator_product_creation
    response = @client.post(
      "/webapp/admin/products",
      "HTTP_X_TELEGRAM_INIT_DATA" => "signed-init-data",
      "CONTENT_TYPE" => "application/json",
      input: JSON.generate(
        sku: "premium_12m",
        attributes: {
          short_name: "Premium · 12m",
          status: "inactive",
          position: 3,
          marketable: true,
          metadata: { family: "telegram_premium", duration_months: 12 }
        },
        localization: {
          locale: "uk_UA",
          full_name: "Telegram Premium на 12 місяців",
          button_label: "Premium · 12 міс."
        }
      )
    )

    assert_equal 201, response.status, response.body
    assert_equal "ok", JSON.parse(response.body).fetch("status")
    request = @service.requests.fetch(0)
    assert_equal :create_admin_product, request.fetch(0)
    assert_equal "signed-init-data", request.fetch(1)
    assert_equal "premium_12m", request.fetch(2)
    assert_equal "inactive", request.fetch(3).fetch("status")
    assert_equal "uk_UA", request.fetch(4).fetch("locale")
  end

  def test_maps_invalid_telegram_sessions_to_unauthorized
    @service.failure = ZeroXDA::Market::TelegramBot::TelegramWebAppAuth::Invalid.new("expired")

    response = @client.get(
      "/webapp/bootstrap?locale=uk_UA",
      "HTTP_X_TELEGRAM_INIT_DATA" => "expired"
    )

    assert_equal 401, response.status
    assert_equal "invalid_telegram_session", JSON.parse(response.body).fetch("error")
  end

  def test_routes_broker_listing_lifecycle
    listed = @client.get(
      "/webapp/broker/listings",
      "HTTP_X_TELEGRAM_INIT_DATA" => "signed-init-data"
    )
    created = @client.post(
      "/webapp/broker/listings",
      "HTTP_X_TELEGRAM_INIT_DATA" => "signed-init-data",
      "CONTENT_TYPE" => "application/json",
      input: JSON.generate(sku: "btc", quantity: "0.25", price_amount: "65000", currency: "USDT")
    )
    updated = @client.patch(
      "/webapp/broker/listings/listing-1",
      "HTTP_X_TELEGRAM_INIT_DATA" => "signed-init-data",
      "CONTENT_TYPE" => "application/json",
      input: JSON.generate(quantity: "0.5", price_amount: "64000", currency: "USDT", version: 0)
    )
    withdrawn = @client.delete(
      "/webapp/broker/listings/listing-1",
      "HTTP_X_TELEGRAM_INIT_DATA" => "signed-init-data",
      "CONTENT_TYPE" => "application/json",
      input: JSON.generate(version: 1)
    )

    assert_equal 200, listed.status
    assert_equal 201, created.status
    assert_equal "ok", JSON.parse(created.body).fetch("status")
    assert_equal 200, updated.status
    assert_equal 200, withdrawn.status
    assert_equal [:broker_listings, "signed-init-data"], @service.requests[0]
    assert_equal [:create_broker_listing, "signed-init-data", "btc", "0.25", "65000", "USDT"], @service.requests[1]
    assert_equal(
      [:update_broker_listing, "signed-init-data", "listing-1", "0.5", "64000", "USDT", 0],
      @service.requests[2]
    )
    assert_equal [:withdraw_broker_listing, "signed-init-data", "listing-1", 1], @service.requests[3]
  end
  def leaders_failing_with(error)
    service = Object.new
    service.define_singleton_method(:trading_leaders) { |**| raise error }
    Rack::MockRequest.new(ZeroXDA::Market::TelegramBot::TelegramMiniApp.new(service: service, root: @directory))
                     .get("/webapp/trading/leaders?limit=50", "HTTP_X_TELEGRAM_INIT_DATA" => "signed-init-data")
  end

  def test_trading_leaders_http_error_mapping
    cases = {
      ArgumentError.new("limit must be between 1 and 20") => [422, "invalid_request"],
      ZeroXDA::Market::TelegramBot::TradingLabAPI::Error.new("Trading Lab leaderboard is unavailable (HTTP 503)") => [502, "trading_lab_unavailable"],
      ZeroXDA::Market::TelegramBot::PurchaseFlow::AccessDenied.new("inactive market account") => [403, "access_denied"],
      ZeroXDA::Market::TelegramBot::TelegramWebAppAuth::Invalid.new("invalid Telegram init data") => [401, "invalid_telegram_session"]
    }
    cases.each do |error, (status, code)|
      response = leaders_failing_with(error)
      document = JSON.parse(response.body)
      assert_equal [status, code, error.message], [response.status, document["error"], document["message"]], error.class.name
      refute_includes response.body, "Bearer"
    end
  end

  def test_trading_lab_outage_response_names_its_reason_without_internals
    error_class = ZeroXDA::Market::TelegramBot::TradingLabAPI::Error
    outage = leaders_failing_with(error_class.new("Trading Lab leaderboard is unavailable"))
    timeout = leaders_failing_with(error_class.new("Trading Lab leaderboard did not respond in time", code: error_class::TIMEOUT))
    assert_equal [502, "trading_lab_unavailable", "trading_lab_unavailable"],
                 [outage.status, JSON.parse(outage.body)["error"], JSON.parse(outage.body)["code"]]
    assert_equal [502, "trading_lab_unavailable", "trading_lab_timeout"],
                 [timeout.status, JSON.parse(timeout.body)["error"], JSON.parse(timeout.body)["code"]]
  end

  def test_trading_copy_replay_uses_signed_session_and_body
    response = @client.post(
      "/webapp/trading/copy-replays",
      "HTTP_X_TELEGRAM_INIT_DATA" => "signed-init-data",
      "CONTENT_TYPE" => "application/json",
      input: JSON.generate(unique_code: "9A8534AB09862774", options: { trade_notional: "50" })
    )
    assert_equal 200, response.status
    assert_equal ["ok", 2], JSON.parse(response.body).values_at("status").push(JSON.parse(response.body).dig("data", "copied"))
    assert_equal [[:trading_copy_replay, "signed-init-data", "9A8534AB09862774", { "trade_notional" => "50" }]], @service.requests
  end

  def test_async_copy_job_routes_use_signed_session
    response = @client.post("/webapp/trading/copy-replay-jobs", "HTTP_X_TELEGRAM_INIT_DATA" => "signed-init-data",
                            "CONTENT_TYPE" => "application/json", input: JSON.generate(unique_code: "9A8534AB09862774"))
    assert_equal 202, response.status
    id = JSON.parse(response.body).dig("data", "job_id")
    response = @client.get("/webapp/trading/copy-replay-jobs/#{id}", "HTTP_X_TELEGRAM_INIT_DATA" => "signed-init-data")
    assert_equal 200, response.status
    assert_equal "running", JSON.parse(response.body).dig("data", "state")
    assert_equal [[:start_trading_copy_job, "signed-init-data", "9A8534AB09862774", {}], [:trading_copy_job, "signed-init-data", id]], @service.requests
  end

  def test_watch_write_rejects_owner_and_forwards_verified_inputs
    headers = { "HTTP_X_TELEGRAM_INIT_DATA" => "signed" }
    code = "0123456789ABCDEF"
    path = "/webapp/trading/watch/traders"
    body = { unique_code: code, following: false }
    assert_equal 422, @client.post(path, headers.merge(input: JSON.generate(body.merge(owner: "other")))).status
    result = @client.post(path, headers.merge(input: JSON.generate(body)))
    assert_equal "ok", JSON.parse(result.body)["status"]
    assert_equal 200, @client.get("#{path}/#{code}/trades?before=abc", headers).status
    assert_equal [["signed", code, false], ["signed", code, "abc"]], @service.requests
  end

  def test_paper_signal_routes_reject_client_prices_and_owner
    headers = { "HTTP_X_TELEGRAM_INIT_DATA" => "signed" }
    path = "/webapp/trading/openings/987654321012345678"
    assert_equal 200, @client.get("/webapp/trading/activity", headers).status
    assert_equal 200, @client.get(path, headers).status
    assert_equal 422, @client.post(path, headers.merge(input: '{"action":"accept","price":1,"owner":"x"}')).status
    result = @client.post(path, headers.merge(input: '{"action":"accept"}'))
    assert_equal "ok", JSON.parse(result.body)["status"]
    assert_equal [[:activity, "signed"], [:signal, "signed", "987654321012345678"],
                  ["accept", "signed", "987654321012345678"]], @service.requests
  end

  def test_watch_routes_forward_signed_session_and_only_known_kinds
    headers = { "HTTP_X_TELEGRAM_INIT_DATA" => "signed" }
    %w[traders positions].each do |kind|
      response = @client.get("/webapp/trading/watch/#{kind}?owner=other", headers)
      assert_equal 200, response.status
      assert_equal [], JSON.parse(response.body).fetch("data")
    end
    assert_equal [["traders", "signed"], ["positions", "signed"]], @service.requests
  end

  def test_paper_bank_and_budget_routes_and_auth_boundary
    headers = { "HTTP_X_TELEGRAM_INIT_DATA" => "signed-init-data" }
    assert_equal "105", JSON.parse(@client.get("/webapp/trading/paper-bank", headers).body).dig("data", "equity")
    assert_equal 200, @client.get("/webapp/trading/paper-budget", headers).status
    saved = @client.put("/webapp/trading/paper-budget", headers.merge(input: '{"budget":"250.5"}'))
    assert_equal 200, saved.status
    assert_equal "250.5", JSON.parse(saved.body).dig("data", "budget")
    assert_equal 422, @client.put("/webapp/trading/paper-budget", headers.merge(input: '{"budget":"250.5","owner":"other"}')).status
    assert_equal [[:bank, "signed-init-data"], [:budget, "signed-init-data"], [:set_budget, "signed-init-data", "250.5"]], @service.requests
  end

  def test_live_route_only_posts_and_never_caches_balances
    path = "/webapp/trading/live"
    response = @client.post(path, "HTTP_X_TELEGRAM_INIT_DATA" => "signed", input: '{"action":"wallet"}')
    assert_equal 200, response.status
    assert_equal "ok", JSON.parse(response.body)["status"]
    assert_equal "no-store", response["cache-control"]
    assert_equal 404, @client.get(path).status
    assert_equal [[:live, "signed", { "action" => "wallet" }]], @service.requests
  end

  def test_quant_board_route_is_read_only_and_signed
    headers = { "HTTP_X_TELEGRAM_INIT_DATA" => "signed-init-data" }
    assert_equal true, JSON.parse(@client.get("/webapp/trading/quant", headers).body).dig("data", "complete")
    assert_equal 404, @client.post("/webapp/trading/quant", headers).status
    assert_equal [[:quant, "signed-init-data"]], @service.requests
  end

  def test_quant_alerts_route_takes_the_choice_alone
    headers = { "HTTP_X_TELEGRAM_INIT_DATA" => "signed-init-data" }
    path = "/webapp/trading/quant/alerts"
    saved = @client.put(path, headers.merge(input: '{"enabled":true}'))
    assert_equal 200, saved.status
    assert_equal({ "data" => { "enabled" => true } }, JSON.parse(saved.body))
    ['{"enabled":true,"telegram_id":1}', '{"enabled":"yes"}', "{}"].each do |input|
      assert_equal 422, @client.put(path, headers.merge(input: input)).status, input
    end
    assert_equal 404, @client.get(path, headers).status
    assert_equal [[:set_alerts, "signed-init-data", true]], @service.requests
  end

  def test_trading_leaders_uses_signed_session_and_query
    response = @client.get(
      "/webapp/trading/leaders?sort=pnl_ratio&limit=20",
      "HTTP_X_TELEGRAM_INIT_DATA" => "signed-init-data"
    )
    assert_equal 200, response.status
    document = JSON.parse(response.body)
    assert_equal ["ok", "20261105150001"], [document["status"], document.dig("data", "data_version")]
    assert_equal [[:trading_leaders, "signed-init-data", { "sort" => "pnl_ratio", "limit" => "20" }]], @service.requests
  end

  def test_paper_replay_uses_existing_signed_transport_path
    response = @client.post(
      "/webapp/trading/replays",
      "HTTP_X_TELEGRAM_INIT_DATA" => "signed-init-data",
      "CONTENT_TYPE" => "application/json",
      input: JSON.generate(events: [], options: { starting_cash: "1000" })
    )
    assert_equal 200, response.status
    assert_equal "ok", JSON.parse(response.body).fetch("status")
    assert_equal [[:paper_replay, "signed-init-data", [], { "starting_cash" => "1000" }]], @service.requests
  end

end
