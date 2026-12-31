# frozen_string_literal: true

require_relative "test_helper"
require "time"
require "zero_x_da/market/telegram_bot/nilx_identity_api"
require "zero_x_da/market/telegram_bot/telegram_web_app_service"

class TelegramWebAppServiceTest < Minitest::Test
  Session = ZeroXDA::Market::TelegramBot::TelegramWebAppAuth::Session

  class Authentication
    attr_reader :requests

    def initialize
      @requests = []
    end

    def verify(init_data)
      @requests << init_data
      Session.new(
        user: { "id" => 99, "username" => "sasha", "language_code" => "uk" },
        chat: { "id" => 990, "type" => "private" },
        auth_date: Time.utc(2026, 7, 31, 17, 0, 0),
        query_id: "query-1",
        subject: "opaque-subject"
      )
    end
  end

  class Market
    attr_reader :authentications, :bootstrap_requests, :listing_requests, :admin_requests

    def initialize
      @authentications = []
      @bootstrap_requests = []
      @listing_requests = []
      @admin_requests = []
    end

    def authenticate_telegram(user:, chat:)
      @authentications << { user: user, chat: chat }
      {
        "type" => "user",
        "id" => "internal-user-id",
        "attributes" => { "role" => "broker", "status" => "active" }
      }
    end

    def currencies(locale:)
      [
        {
          "type" => "currency",
          "id" => "USDT",
          "attributes" => { "short_name" => "USDT", "name" => "Tether" }
        }
      ]
    end

    def webapp_bootstrap(locale:, currency: nil)
      @bootstrap_requests << { locale: locale, currency: currency }
      presentation_currency = currency || (locale == "uk_UA" ? "UAH" : "USDT")
      presentation_amount = presentation_currency == "UAH" ? "550.0" : "13.25"
      {
        "data" => [
          {
            "type" => "product",
            "id" => "premium_3m",
            "attributes" => {
              "name" => "Telegram Premium 3 months",
              "price" => {
                "amount_usdt" => "13.25",
                "amount" => presentation_amount,
                "currency" => presentation_currency
              }
            }
          }
        ],
        "meta" => {
          "schema_version" => 1,
          "snapshot_id" => "snapshot-1",
          "generated_at" => "2026-07-31T17:00:00Z",
          "count" => 1,
          "complete" => true,
          "pagination" => "client",
          "currency" => presentation_currency,
          "locale" => locale
        }
      }
    end

    def broker_listings(actor_user_id:)
      @listing_requests << [:list, actor_user_id]
      [listing]
    end

    def create_broker_listing(**attributes)
      @listing_requests << [:create, attributes]
      listing
    end

    def update_broker_listing(**attributes)
      @listing_requests << [:update, attributes]
      listing.merge("attributes" => listing.fetch("attributes").merge("version" => 1))
    end

    def withdraw_broker_listing(**attributes)
      @listing_requests << [:withdraw, attributes]
      listing.merge("attributes" => listing.fetch("attributes").merge("status" => "withdrawn", "version" => 2))
    end

    def create_admin_product(**attributes)
      @admin_requests << [:create_product, attributes]
      {
        "type" => "product",
        "id" => attributes.fetch(:sku),
        "attributes" => attributes.fetch(:attributes).merge("version" => 0)
      }
    end

    def listing
      {
        "type" => "broker_listing",
        "id" => "listing-1",
        "attributes" => {
          "sku" => "btc",
          "quantity" => "0.25",
          "available_quantity" => "0.25",
          "reserved_quantity" => "0",
          "sold_quantity" => "0",
          "price_amount" => "65000",
          "currency" => "USDT",
          "status" => "active",
          "version" => 0
        }
      }
    end
  end

  class Purchase
    attr_reader :quotes, :accepts, :refreshes

    def initialize
      @quotes = []
      @accepts = []
      @refreshes = []
    end

    def quote(sku:, quantity:, recipient:, user:, telegram_user:, chat:, locale:)
      @quotes << {
        sku: sku,
        quantity: quantity,
        recipient: recipient,
        user: user,
        telegram_user: telegram_user,
        chat: chat,
        locale: locale
      }
      {
        "type" => "quote",
        "id" => "quote-1",
        "attributes" => {
          "quantity" => quantity,
          "total_price_usdt" => "13.25",
          "currency" => "USDT",
          "expires_at" => "2026-07-31T18:00:00Z"
        }
      }
    end

    def accept(quote_id:, user:)
      @accepts << { quote_id: quote_id, user: user }
      { "type" => "order", "id" => "order-1", "attributes" => { "status" => "pending" } }
    end

    def refresh(order_id:, user:)
      @refreshes << { order_id: order_id, user: user }
      { "type" => "order", "id" => order_id, "attributes" => { "status" => "succeeded" } }
    end
  end

  def setup
    @authentication = Authentication.new
    @market = Market.new
    @purchase = Purchase.new
    @service = ZeroXDA::Market::TelegramBot::TelegramWebAppService.new(
      market_api: @market,
      authentication: @authentication,
      purchase_flow: @purchase
    )
  end

  def test_special_summary_uses_the_verified_telegram_id_in_development_only
    ids = []
    identity = Object.new
    identity.define_singleton_method(:telegram_account) do |id|
      ids << id
      ZeroXDA::Market::TelegramBot::NilxIdentityAPI::Account.new(
        state: "linked", pub_dress: "0x1buyer", seeds: 640, special_held: true,
        special_ends_at: nil, purchase_open: false, link_refusal: nil
      )
    end
    configuration = Struct.new(:identity).new(identity)
    read = lambda do |environment|
      service = ZeroXDA::Market::TelegramBot::TelegramWebAppService.new(
        market_api: Market.new, authentication: Authentication.new, environment: environment,
        special_checkout: configuration
      )
      service.bootstrap(init_data: "signed", locale: "en_US").dig("meta", "session", "special_account")
    end

    assert_equal({ "state" => "linked", "bond" => "0x1buyer", "seeds" => "640",
                   "held" => true, "purchase_open" => false }, read.call("development"))
    assert_nil read.call("production")
    assert_equal [99], ids
  end

  def test_bootstrap_returns_locale_derived_currency_with_public_session_meta
    document = @service.bootstrap(init_data: "signed", locale: "uk")

    assert_equal "snapshot-1", document.dig("meta", "snapshot_id")
    assert_equal true, document.dig("meta", "complete")
    assert_equal "client", document.dig("meta", "pagination")
    assert_equal "telegram", document.dig("meta", "channel")
    assert_equal "broker", document.dig("meta", "user", "role")
    assert_equal "active", document.dig("meta", "user", "status")
    assert_equal "broker", document.dig("meta", "session", "role")
    assert_equal "opaque-subject", document.dig("meta", "session", "subject")
    assert_equal "development", document.dig("meta", "session", "environment")
    assert_equal "UAH", document.dig("meta", "currency")
    assert_equal "550.0", document.dig("data", 0, "attributes", "price", "amount")
    assert_equal "USDT", document.dig("meta", "currencies", 0, "id")
    refute document.dig("meta", "user").key?("id")
    assert_equal [{ locale: "uk_UA", currency: nil }], @market.bootstrap_requests
    assert_equal 1, @market.authentications.length
  end

  def test_quote_passes_single_quantity_recipient_and_verified_identity_without_an_extra_catalog_read
    document = @service.quote(
      init_data: "signed",
      sku: "premium_3m",
      quantity: "1",
      recipient: { "mode" => "username", "username" => "recipient" },
      locale: "uk_UA"
    )

    assert_equal "quote-1", document.dig("data", "id")
    assert_equal "1", document.dig("data", "attributes", "quantity")
    assert_equal "premium_3m", @purchase.quotes.first.fetch(:sku)
    assert_equal "1", @purchase.quotes.first.fetch(:quantity)
    assert_equal({ "mode" => "username", "username" => "recipient" }, @purchase.quotes.first.fetch(:recipient))
    assert_equal "internal-user-id", @purchase.quotes.first.dig(:user, "id")
    assert_empty @market.bootstrap_requests
  end

  def test_accept_and_refresh_use_the_verified_internal_user
    accepted = @service.accept(init_data: "signed", quote_id: "quote-1")
    refreshed = @service.refresh(init_data: "signed", order_id: "order-1")

    assert_equal "pending", accepted.dig("data", "attributes", "status")
    assert_equal "succeeded", refreshed.dig("data", "attributes", "status")
    assert_equal "internal-user-id", @purchase.accepts.first.dig(:user, "id")
    assert_equal "internal-user-id", @purchase.refreshes.first.dig(:user, "id")
  end

  def test_broker_listing_operations_use_the_verified_internal_user
    listed = @service.broker_listings(init_data: "signed")
    created = @service.create_broker_listing(
      init_data: "signed", sku: "btc", quantity: "0.25", price_amount: "65000", currency: "USDT"
    )
    updated = @service.update_broker_listing(
      init_data: "signed", listing_id: "listing-1", quantity: "0.5", price_amount: "64000",
      currency: "USDT", version: 0
    )
    withdrawn = @service.withdraw_broker_listing(
      init_data: "signed", listing_id: "listing-1", version: 1
    )

    assert_equal "listing-1", listed.dig("data", 0, "id")
    assert_equal "listing-1", created.dig("data", "id")
    assert_equal 1, updated.dig("data", "attributes", "version")
    assert_equal "withdrawn", withdrawn.dig("data", "attributes", "status")
    assert_equal [:list, "internal-user-id"], @market.listing_requests[0]
    assert_equal "internal-user-id", @market.listing_requests[1][1].fetch(:actor_user_id)
    assert_equal "internal-user-id", @market.listing_requests[2][1].fetch(:actor_user_id)
    assert_equal "internal-user-id", @market.listing_requests[3][1].fetch(:actor_user_id)
  end

  def test_product_creation_uses_the_verified_internal_administrator
    document = @service.create_admin_product(
      init_data: "signed",
      sku: "premium_12m",
      attributes: {
        "short_name" => "Premium · 12m",
        "status" => "inactive",
        "position" => 3,
        "marketable" => true,
        "metadata" => { "family" => "telegram_premium", "duration_months" => 12 }
      },
      localization: {
        "locale" => "uk_UA",
        "full_name" => "Telegram Premium на 12 місяців",
        "button_label" => "Premium · 12 міс."
      }
    )

    assert_equal "premium_12m", document.dig("data", "id")
    request = @market.admin_requests.first.fetch(1)
    assert_equal "internal-user-id", request.fetch(:actor_user_id)
    assert_equal "inactive", request.dig(:attributes, "status")
    assert_equal "uk_UA", request.dig(:localization, "locale")
  end

  class TradingLab
    attr_reader :calls

    def initialize
      @calls = []
    end

    def leaders(options:)
      @calls << options
      { "data_version" => "20261105150001", "traders" => [] }
    end
  end

  class InactiveMarket < Market
    def authenticate_telegram(user:, chat:)
      super.tap { |account| account["attributes"]["status"] = "suspended" }
    end
  end

  class ClientMarket < Market
    def authenticate_telegram(user:, chat:)
      super.tap { |account| account["attributes"]["role"] = "client" }
    end
  end

  class UnknownRoleMarket < Market
    def authenticate_telegram(user:, chat:)
      super.tap { |account| account["attributes"]["role"] = "unknown" }
    end
  end

  class AdminMarket < Market
    def authenticate_telegram(user:, chat:)
      super.tap { |account| account["attributes"]["role"] = "admin" }
    end
  end

  class RejectingAuthentication < Authentication
    def verify(init_data)
      @requests << init_data
      raise ZeroXDA::Market::TelegramBot::TelegramWebAppAuth::Invalid, "invalid Telegram init data"
    end
  end

  def trading_service(market: Market.new, authentication: Authentication.new, lab: TradingLab.new, **options)
    ZeroXDA::Market::TelegramBot::TelegramWebAppService.new(market_api: market, authentication: authentication, trading_lab_api: lab, **options)
  end

  def test_trading_leaders_for_active_verified_account
    lab = TradingLab.new
    result = trading_service(lab: lab).trading_leaders(init_data: "signed", options: { "sort" => "pnl_ratio" })
    assert_equal "20261105150001", result.dig("data", "data_version")
    assert_equal [{ "sort" => "pnl_ratio" }], lab.calls
  end

  def test_trading_leaders_rejects_invalid_init_data_before_market_or_lab
    lab = TradingLab.new
    market = Market.new
    assert_raises(ZeroXDA::Market::TelegramBot::TelegramWebAppAuth::Invalid) do
      trading_service(market: market, authentication: RejectingAuthentication.new, lab: lab).trading_leaders(init_data: "", options: {})
    end
    assert_empty market.authentications
    assert_empty lab.calls
  end

  def test_paper_trading_is_available_to_all_active_market_roles
    [Market, AdminMarket, ClientMarket].each do |market|
      lab = TradingLab.new
      refute_empty trading_service(market: market.new, lab: lab).trading_leaders(init_data: "signed", options: {})
      refute_empty lab.calls
    end
  end

  def test_bootstrap_enables_paper_trading_for_active_accounts
    { Market => true, AdminMarket => true, ClientMarket => true, InactiveMarket => false }.each do |market_class, expected|
      document = trading_service(market: market_class.new).bootstrap(init_data: "signed", locale: "en_US")
      assert_equal expected, document.dig("meta", "session", "paper_trading_enabled"), market_class.name
    end
  end

  def test_paper_bank_and_budget_only_expose_their_documented_fields
    lab = TradingLab.new
    lab.define_singleton_method(:paper_bank) do
      { "equity" => "105", "rules" => { "starting_cash" => "100" }, "open_positions" => [{ "private" => true }],
        "entry_filter" => { "equity_delta" => "3", "skipped" => { "adverse_entry" => 2, "private" => 1 } } }
    end
    lab.define_singleton_method(:watch_owner_reference) do |id|
      calls << [:owner, id]
      "owner-reference"
    end
    lab.define_singleton_method(:watch_budget_snapshot) do |owner:|
      calls << [:budget, owner]
      { "budget" => "300", "active_positions" => Array.new(16, { "instrument" => "BTC-USDT-SWAP", "owner" => owner }) }
    end
    lab.define_singleton_method(:set_watch_budget) do |owner:, amount:|
      calls << [:set_budget, owner, amount]
      amount
    end
    service = trading_service(market: ClientMarket.new, lab: lab)
    bank = service.paper_bank(init_data: "signed").fetch("data")
    assert_equal "105", bank["equity"]
    assert_equal "100", bank["starting_cash"]
    assert_equal 1, bank["trades_open"]
    refute bank.key?("open_positions")
    assert_equal({ "adverse_entry" => 2 }, bank.dig("entry_filter", "skipped"))
    budget = service.paper_budget(init_data: "signed").fetch("data")
    assert_equal "300", budget["budget"]
    assert_equal 16, budget["position_count"]
    assert_equal 15, budget["active_positions"].length
    assert_equal({ "instrument" => "BTC-USDT-SWAP" }, budget["active_positions"].first)
    assert_equal "325.25", service.set_paper_budget(init_data: "signed", amount: "325.25").dig("data", "budget")
    [9, "9.99", "1000000.01", "1e2", "300.001", "NaN", nil].each do |amount|
      assert_raises(ArgumentError) { service.set_paper_budget(init_data: "signed", amount: amount) }
    end
    assert_equal [:owner, "internal-user-id"], lab.calls.first
    assert_equal [[:set_budget, "owner-reference", "325.25"]], lab.calls.select { |call| call.first == :set_budget }
  end

  def test_live_requires_fresh_verified_production_administrator
    denied = ZeroXDA::Market::TelegramBot::PurchaseFlow::AccessDenied
    live = Object.new
    live.define_singleton_method(:request) { |id, body| [id, body] }
    params = { init_data: "signed", body: { "action" => "wallet" } }
    options = { environment: "production", market: AdminMarket.new, live_spot: live }
    auth = Authentication.new
    session = auth.verify("signed")
    auth.define_singleton_method(:verify) { |_| session }
    options[:authentication] = auth
    session.auth_date = Time.now - 601
    assert_raises(denied) { trading_service(**options).live_spot(**params) }
    session.auth_date = Time.now
    [{ market: Market.new }, { environment: "development" }, { live_spot: nil }].each do |change|
      assert_raises(denied) { trading_service(**options.merge(change)).live_spot(**params) }
    end
    assert_equal [99, params[:body]], trading_service(**options).live_spot(**params)["data"]
  end

  def test_quant_board_is_for_administrators_and_exposes_only_documented_fields
    summary = { "trades" => 1, "wins" => 1, "break_even_wins" => 1, "net_pnl" => "1.0", "luck" => 4.9 }
    lab = TradingLab.new
    board = { "complete" => true, "main" => "kalman_twap", "private" => 1, "curve" => [["2026-12-28T14:25:00Z", "1.0", 4.9, 1]],
              "windows" => { "recorded" => 1, "private" => 1 }, "week" => { "number" => 1, "private" => 1 },
              "models" => { "kalman_twap" => summary.merge("private" => 1) }, "weeks" => [summary.merge("number" => 1, "private" => 1)],
              "gaps" => [{ "from" => "2026-12-28T14:30:00Z", "windows" => 1, "reason" => nil, "private" => 1 }],
              "trades" => [{ "side" => "up", "private" => 1 }] }
    lab.define_singleton_method(:quant_board) do
      calls << :quant
      board
    end
    [Market, ClientMarket, InactiveMarket].each do |market|
      assert_raises(ZeroXDA::Market::TelegramBot::PurchaseFlow::AccessDenied) { trading_service(market: market.new, lab: lab).quant_board(init_data: "signed") }
    end
    assert_empty lab.calls

    service = trading_service(market: AdminMarket.new, lab: lab)
    data = service.quant_board(init_data: "signed").fetch("data")
    refute_includes JSON.generate(data), "private"
    assert_equal summary, data.dig("models", "kalman_twap")
    assert_equal board["curve"], data["curve"]

    board = { "complete" => true, "windows" => { "recorded" => 0, "rejected" => 2 }, "rejected_reasons" => { "late book" => 2 } }
    assert_equal board, service.quant_board(init_data: "signed").fetch("data")
    board = {}
    assert_raises(ZeroXDA::Market::TelegramBot::TradingLabAPI::Error) { service.quant_board(init_data: "signed") }
  end

  def test_quant_alerts_are_the_choice_of_the_verified_administrator
    denied = ZeroXDA::Market::TelegramBot::PurchaseFlow::AccessDenied
    chosen = {}
    alerts = Object.new
    alerts.define_singleton_method(:enabled?) { |id| chosen.fetch(id, false) }
    alerts.define_singleton_method(:choose) { |id, enabled| chosen[id] = enabled }
    [Market, ClientMarket, InactiveMarket].each do |market|
      assert_raises(denied) { trading_service(market: market.new, quant_alerts: alerts).set_quant_alerts(init_data: "signed", enabled: true) }
    end
    assert_raises(denied) { trading_service(market: AdminMarket.new).set_quant_alerts(init_data: "signed", enabled: true) }
    assert_raises(denied) { trading_service(market: AdminMarket.new, lab: nil, quant_alerts: alerts).set_quant_alerts(init_data: "signed", enabled: true) }

    lab = TradingLab.new
    lab.define_singleton_method(:quant_board) { { "windows" => { "recorded" => 0 } } }
    service = trading_service(market: AdminMarket.new, lab: lab, quant_alerts: alerts)
    [nil, "true", 1].each { |enabled| assert_raises(ArgumentError) { service.set_quant_alerts(init_data: "signed", enabled: enabled) } }
    assert_empty chosen

    assert_equal false, service.quant_board(init_data: "signed").dig("data", "alerts")
    assert_equal({ "data" => { "enabled" => true } }, service.set_quant_alerts(init_data: "signed", enabled: true))
    # The Telegram ID of the signed session, not the market's own user ID.
    assert_equal({ 99 => true }, chosen)
    assert_equal true, service.quant_board(init_data: "signed").dig("data", "alerts")
  end

  def test_paper_budget_denies_invalid_and_inactive_sessions_before_accessing_lab
    assert_raises(ZeroXDA::Market::TelegramBot::TelegramWebAppAuth::Invalid) do
      trading_service(authentication: RejectingAuthentication.new).paper_budget(init_data: "")
    end
    assert_raises(ZeroXDA::Market::TelegramBot::PurchaseFlow::AccessDenied) do
      trading_service(market: InactiveMarket.new).set_paper_budget(init_data: "signed", amount: "100")
    end
  end

  def test_trading_leaders_rejects_inactive_account
    lab = TradingLab.new
    error = assert_raises(ZeroXDA::Market::TelegramBot::PurchaseFlow::AccessDenied) do
      trading_service(market: InactiveMarket.new, lab: lab).trading_leaders(init_data: "signed", options: {})
    end
    assert_equal "inactive market account", error.message
    assert_empty lab.calls
  end

  def test_trading_copy_replay_requires_active_verified_account
    lab = TradingLab.new
    lab.define_singleton_method(:copy_replay) { |unique_code:, options:| calls << [unique_code, options]; { "copied" => 1 } }
    result = trading_service(lab: lab).trading_copy_replay(init_data: "signed", unique_code: "9A8534AB09862774", options: {})
    assert_equal 1, result.dig("data", "copied")
    assert_equal [["9A8534AB09862774", {}]], lab.calls
    inactive = TradingLab.new
    inactive.define_singleton_method(:copy_replay) { |**| raise "must not be called" }
    assert_raises(ZeroXDA::Market::TelegramBot::PurchaseFlow::AccessDenied) do
      trading_service(market: InactiveMarket.new, lab: inactive).trading_copy_replay(init_data: "signed", unique_code: "9A8534AB09862774")
    end
    assert_raises(ZeroXDA::Market::TelegramBot::TelegramWebAppAuth::Invalid) do
      trading_service(authentication: RejectingAuthentication.new, lab: inactive).trading_copy_replay(init_data: "", unique_code: "9A8534AB09862774")
    end
  end

  def test_async_copy_jobs_require_an_active_authorized_owner
    lab = TradingLab.new
    lab.define_singleton_method(:start_copy_replay) { |unique_code:, options:, owner:| calls << [:start, unique_code, options, owner]; { "job_id" => "a" * 32 } }
    lab.define_singleton_method(:copy_replay_job) { |job_id:, owner:| calls << [:status, job_id, owner]; { "state" => "running" } }
    service = trading_service(lab: lab)
    id = service.start_trading_copy_job(init_data: "signed", unique_code: "9A8534AB09862774").dig("data", "job_id")
    assert_equal "running", service.trading_copy_job(init_data: "signed", job_id: id).dig("data", "state")
    assert_equal [[:start, "9A8534AB09862774", {}, "internal-user-id"], [:status, id, "internal-user-id"]], lab.calls
    client = trading_service(market: ClientMarket.new, lab: lab)
    assert_equal id, client.start_trading_copy_job(init_data: "signed", unique_code: "9A8534AB09862774").dig("data", "job_id")
    assert_equal "running", client.trading_copy_job(init_data: "signed", job_id: id).dig("data", "state")
    assert_equal lab.calls.first(2), lab.calls.last(2)
    [InactiveMarket.new, UnknownRoleMarket.new].each do |market|
      denied = trading_service(market: market, lab: lab)
      assert_raises(ZeroXDA::Market::TelegramBot::PurchaseFlow::AccessDenied) { denied.start_trading_copy_job(init_data: "signed", unique_code: "9A8534AB09862774") }
      assert_raises(ZeroXDA::Market::TelegramBot::PurchaseFlow::AccessDenied) { denied.trading_copy_job(init_data: "signed", job_id: id) }
    end
    assert_equal 4, lab.calls.size
  end

  def test_trader_actions_use_the_bot_owner_and_do_not_overwrite_existing_labels
    lab = TradingLab.new
    code = "0123456789ABCDEF"
    rows = []
    lab.define_singleton_method(:watch_owner_reference) { |id| "owner-#{id}" }
    lab.define_singleton_method(:watch_subscriptions) { |owner:| { "subscriptions" => rows } }
    lab.define_singleton_method(:watch_subscribe) do |owner:, unique_code:, label:|
      calls << [owner, unique_code, label]
      rows << { "unique_code" => unique_code }
      rows.last
    end
    lab.define_singleton_method(:watch_unsubscribe) do |owner:, unique_code:|
      calls << [owner, unique_code]
      { "removed" => false }
    end
    service = trading_service(market: ClientMarket.new, lab: lab)
    2.times { assert service.set_trader_watch(init_data: "signed", code: code, following: true).dig("data", "following") }
    assert_equal false, service.set_trader_watch(init_data: "signed", code: code, following: false).dig("data", "following")
    assert_raises(ArgumentError) { service.set_trader_watch(init_data: "signed", code: code, following: "false") }
    assert_raises(ArgumentError) { service.set_trader_watch(init_data: "signed", code: "../bad", following: true) }
    assert_raises(ZeroXDA::Market::TelegramBot::PurchaseFlow::AccessDenied) do
      trading_service(market: InactiveMarket.new, lab: lab).set_trader_watch(init_data: "signed", code: code, following: false)
    end
    assert_equal [["owner-internal-user-id", code, code], ["owner-internal-user-id", code]], lab.calls
  end

  def test_trader_history_filters_trade_and_summary_fields
    lab = TradingLab.new
    lab.define_singleton_method(:watch_owner_reference) { |id| id }
    lab.define_singleton_method(:trader_trades) do |code, before:|
      { "trader_code" => code, "summary" => { "trades_closed" => 1, "private" => true },
        "trades" => [{ "sub_position_id" => "private", "stake" => { "open_price" => "123", "margin" => "10" } }] }
    end
    data = trading_service(lab: lab).trader_history(init_data: "signed", code: "0123456789ABCDEF").fetch("data")
    assert_equal [{ "open_price" => "123" }], data["trades"]
    assert_equal({ "trades_closed" => 1 }, data["summary"])
  end

  def test_paper_signal_reads_and_actions_share_the_verified_owner
    lab = TradingLab.new
    lab.define_singleton_method(:watch_owner_reference) { |id| "owner-#{id}" }
    lab.define_singleton_method(:paper_activity) do |owner:|
      calls << owner
      { "items" => [{ "opening_id" => "7", "status" => "open", "owner_ref" => owner, "result" => { "net_usdt" => "1" } }] }
    end
    lab.define_singleton_method(:opening_status) do |owner:, id:|
      calls << owner
      next nil unless id == "7"
      { "status" => "open", "owner_ref" => owner, "plan" => { "price" => "105", "budget" => "100" },
        "quote" => { "status" => "stale", "last" => "99" },
        "timeline" => [{ "kind" => "opened", "signal_price" => "102", "private" => true }] }
    end
    lab.define_singleton_method(:accept_opening) do |owner:, id:|
      calls << owner
      { "accepted" => false, "plan" => { "verdict" => "blocked" } }
    end
    lab.define_singleton_method(:cancel_accepted_opening) do |owner:, id:|
      calls << owner
      { "cancelled" => true }
    end
    service = trading_service(market: ClientMarket.new, lab: lab)
    assert_equal [{ "opening_id" => "7", "status" => "open" }], service.paper_activity(init_data: "signed")["data"]
    detail = service.paper_signal(init_data: "signed", id: "7")["data"]
    assert_equal({ "status" => "open", "plan" => { "price" => "105" }, "signal" => { "signal_price" => "102" } }, detail)
    refute service.change_paper_signal(init_data: "signed", id: "7", action: "accept").dig("data", "accepted")
    assert service.change_paper_signal(init_data: "signed", id: "7", action: "cancel").dig("data", "cancelled")
    assert_raises(ZeroXDA::Market::TelegramBot::TradingLabAPI::JobError) { service.paper_signal(init_data: "signed", id: "8") }
    assert_raises(ArgumentError) { service.change_paper_signal(init_data: "signed", id: "7", action: "sell") }
    assert_raises(ZeroXDA::Market::TelegramBot::PurchaseFlow::AccessDenied) do
      trading_service(market: InactiveMarket.new, lab: lab).change_paper_signal(init_data: "signed", id: "7", action: "accept")
    end
    assert_equal ["owner-internal-user-id"] * 6, lab.calls
  end

  def test_watch_lists_are_private_newest_first_and_field_limited
    lab = TradingLab.new
    lab.define_singleton_method(:watch_owner_reference) { |id| "owner-#{id}" }
    lab.define_singleton_method(:watch_subscriptions) do |owner:|
      calls << [:traders, owner]
      { "subscriptions" => [{ "unique_code" => "old" }, { "unique_code" => "new", "label" => "Name",
        "owner_ref" => owner, "open_positions" => "0", "last_complete_read_at" => "2026-12-01 12:00:00+02" }] }
    end
    lab.define_singleton_method(:watched_positions) do |owner:|
      calls << [:positions, owner]
      { "subscriptions" => [{ "unique_code" => "old", "sub_position_id" => "private", "status" => "close_pending" }] }
    end
    service = trading_service(market: ClientMarket.new, lab: lab)
    rows = service.trading_watch(init_data: "signed", kind: "traders").fetch("data")
    assert_equal %w[new old], rows.map { |row| row.fetch("unique_code") }
    assert_equal({ "unique_code" => "new", "label" => "Name", "open_positions" => "0",
                   "last_complete_read_at" => "2026-12-01T10:00:00Z" }, rows.first)
    positions = service.trading_watch(init_data: "signed", kind: "positions").fetch("data")
    assert_equal [{ "unique_code" => "old", "status" => "close_pending", "last_seen_at" => nil }], positions
    assert_equal [[:traders, "owner-internal-user-id"], [:positions, "owner-internal-user-id"]], lab.calls
    lab.define_singleton_method(:watched_positions) { |owner:| {} }
    assert_raises(ZeroXDA::Market::TelegramBot::TradingLabAPI::Error) do
      service.trading_watch(init_data: "signed", kind: "positions")
    end
  end

  def test_watch_lists_require_verified_active_accounts
    %w[traders positions].each do |kind|
      assert_raises(ZeroXDA::Market::TelegramBot::TelegramWebAppAuth::Invalid) do
        trading_service(authentication: RejectingAuthentication.new).trading_watch(init_data: "", kind: kind)
      end
      assert_raises(ZeroXDA::Market::TelegramBot::PurchaseFlow::AccessDenied) do
        trading_service(market: InactiveMarket.new).trading_watch(init_data: "signed", kind: kind)
      end
    end
  end

  def test_trading_leaders_unavailable_without_trading_lab
    authentication = Authentication.new
    assert_raises(ZeroXDA::Market::TelegramBot::PurchaseFlow::AccessDenied) do
      trading_service(authentication: authentication, lab: nil).trading_leaders(init_data: "signed", options: {})
    end
    assert_empty authentication.requests
  end
end
