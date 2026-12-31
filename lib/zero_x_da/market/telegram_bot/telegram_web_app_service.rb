# frozen_string_literal: true

require "time"
require_relative "namespace"

require_relative "locale"
require_relative "market_api_webapp"
require_relative "purchase_flow"
require_relative "telegram_web_app_auth"
require_relative "trading_lab_api"

module ZeroXDA::Market::TelegramBot
    class TelegramWebAppService
      PAPER_TRADING_ROLES = %w[client broker admin].freeze
      QUANT_FIELDS = %w[complete main start_balance shares min_edge min_trades rejected_reasons curve].freeze
      QUANT_SUMMARY = %w[trades wins break_even_wins net_pnl luck].freeze
      PAPER_BUDGET_AMOUNT = /\A\d{1,7}(?:\.\d{1,2})?\z/

      def initialize(
        market_api:,
        authentication:,
        purchase_flow: PurchaseFlow.new(market_api: market_api),
        environment: "development",
        recipient_picker: nil,
        payments: nil,
        payment_terms: nil,
        special_checkout: nil,
        trading_lab_api: nil,
        quant_alerts: nil,
        live_spot: nil
      )
        @market_api = market_api
        @authentication = authentication
        @purchase_flow = purchase_flow
        @environment = environment.to_s
        @recipient_picker = recipient_picker
        @payments = payments
        @payment_terms = payment_terms
        @special_checkout = special_checkout
        @trading_lab_api = trading_lab_api
        @quant_alerts = quant_alerts
        @live_spot = live_spot
        if @payments && !@payment_terms
          raise ArgumentError, "payment_terms is required when real payments are enabled"
        end
      end

      def live_spot(init_data:, body:)
        raise PurchaseFlow::AccessDenied, "live unavailable" unless @environment == "production" && @live_spot
        session, user = authenticate(init_data)
        authorize_paper_trading!(user)
        unless user.dig("attributes", "role") == "admin" && (0..600).cover?(Time.now.to_i - session.auth_date.to_i)
          raise PurchaseFlow::AccessDenied, "fresh administrator session required"
        end
        { "data" => @live_spot.request(session.user.fetch("id"), body) }
      end

      def bootstrap(init_data:, locale:)
        session, user = authenticate(init_data)
        selected_locale = normalized_locale(locale)
        document = @market_api.webapp_bootstrap(locale: selected_locale)
        public_session = {
          "role" => user.dig("attributes", "role"),
          "status" => user.dig("attributes", "status"),
          "subject" => session.subject,
          "environment" => @environment,
          "paper_trading_enabled" => !!@trading_lab_api && paper_trading_user?(user)
        }
        if @environment == "production" && public_session["role"] == "admin" && @live_spot&.owner?(session.user.fetch("id"))
          public_session["live_spot"] = true
        end
        if @special_checkout && @environment == "development" && user.dig("attributes", "status") == "active"
          public_session["special_account"] = special_account(session.user.fetch("id"))
        end
        metadata = document.fetch("meta").merge(
          "channel" => "telegram",
          "session" => public_session,
          "user" => public_session.slice("role", "status"),
          "currencies" => @market_api.currencies(locale: selected_locale),
          "telegram_auth_date" => session.auth_date.iso8601(6)
        )
        if @payment_terms
          metadata["payment_terms"] = @payment_terms.metadata(locale: selected_locale).merge(
            "locale" => selected_locale
          )
        end
        document.merge("meta" => metadata)
      end

      def prepare_recipient_picker(init_data:)
        session = verified_session(init_data)
        raise ArgumentError, "recipient picker is unavailable" unless @recipient_picker

        { "data" => @recipient_picker.prepare(requester_id: session.user.fetch("id")) }
      end

      def recipient_picker_result(init_data:, token:)
        session = verified_session(init_data)
        raise ArgumentError, "recipient picker is unavailable" unless @recipient_picker

        { "data" => @recipient_picker.result(token: token, requester_id: session.user.fetch("id")) }
      end

      def paper_replay(init_data:, events:, options: {})
        raise PurchaseFlow::AccessDenied, "paper trading unavailable" unless @trading_lab_api
        _session, user = authenticate(init_data)
        authorize_paper_trading!(user)
        { "data" => @trading_lab_api.replay(events: events, options: options) }
      end

      # The bank is a shared strategy simulation; the budget and plans use the same
      # opaque owner as /budget in Telegram. Never send the raw lab response to the browser.
      def paper_bank(init_data:)
        raise PurchaseFlow::AccessDenied, "paper trading unavailable" unless @trading_lab_api
        _session, user = authenticate(init_data)
        authorize_paper_trading!(user)
        bank = @trading_lab_api.paper_bank
        result = bank.slice("equity", "return", "realized_pnl", "unrealized_pnl", "trades_closed", "started_at")
        result["starting_cash"] = bank.dig("rules", "starting_cash")
        result["trades_open"] = bank["open_positions"].size if bank["open_positions"].is_a?(Array)
        filter = bank["entry_filter"]
        if filter.is_a?(Hash)
          result["entry_filter"] = filter.slice("max_adverse_bps", "equity_delta", "trades_closed")
          result["entry_filter"]["skipped"] = filter["skipped"].slice("adverse_entry", "no_leader_entry") if filter["skipped"].is_a?(Hash)
        end
        { "data" => result }
      end

      # The BTC paper experiment, for administrators while its first weeks run. `alerts` says whether the
      # bot writes to this person about it.
      def quant_board(init_data:)
        telegram_id = quant_administrator(init_data)
        board = @trading_lab_api.quant_board
        raise TradingLabAPI::Error, "invalid quant board" unless board["windows"].is_a?(Hash)
        data = board.slice(*QUANT_FIELDS)
        data["windows"] = board["windows"].slice("first", "last", "due", "recorded", "rejected", "lost_in_a_row", "mismatches")
        data["alerts"] = @quant_alerts.enabled?(telegram_id) if @quant_alerts
        return { "data" => data } unless board["models"]

        data["week"] = board["week"].slice("number", "ends_at")
        data["models"] = board["models"].transform_values { |model| model.slice(*QUANT_SUMMARY) }
        data["weeks"] = board["weeks"].map { |week| week.slice("number", "ended_at", "verdict", *QUANT_SUMMARY) }
        data["gaps"] = board["gaps"].map { |gap| gap.slice("from", "windows", "reason") }
        data["trades"] = board["trades"].map { |trade| trade.slice("start", "side", "price", "fee", "pnl", "p_up", "outcome") }
        { "data" => data }
      end

      def set_quant_alerts(init_data:, enabled:)
        telegram_id = quant_administrator(init_data)
        raise PurchaseFlow::AccessDenied, "alerts unavailable" unless @quant_alerts
        raise ArgumentError, "enabled must be true or false" unless [true, false].include?(enabled)
        { "data" => { "enabled" => @quant_alerts.choose(telegram_id, enabled) } }
      end

      def paper_budget(init_data:)
        owner = paper_lab_owner(init_data)
        snapshot = @trading_lab_api.watch_budget_snapshot(owner: owner)
        data = { "budget" => snapshot.fetch("budget") }
        positions = snapshot["active_positions"]
        if positions.is_a?(Array) && positions.all? { |row| row.is_a?(Hash) }
          data["position_count"] = positions.size
          data["active_positions"] = positions.first(15).map do |position|
            position.slice("instrument", "side", "margin", "planned_loss")
          end
        end
        { "data" => data }
      end

      def set_paper_budget(init_data:, amount:)
        owner = paper_lab_owner(init_data)
        unless amount.is_a?(String) && PAPER_BUDGET_AMOUNT.match?(amount) && amount.to_f.between?(10, 1_000_000)
          raise ArgumentError, "paper budget must be 10–1,000,000 USDT, up to two decimal places"
        end
        { "data" => { "budget" => @trading_lab_api.set_watch_budget(owner: owner, amount: amount) } }
      end

      def trading_watch(init_data:, kind:)
        owner = paper_lab_owner(init_data)
        case kind
        when "traders"
          result = @trading_lab_api.watch_subscriptions(owner: owner)
          fields = %w[unique_code label open_positions]
          timestamp = "last_complete_read_at"
        when "positions"
          result = @trading_lab_api.watched_positions(owner: owner)
          fields = %w[unique_code instrument side status]
          timestamp = "last_seen_at"
        else
          raise ArgumentError, "unknown subscription type"
        end
        rows = result["subscriptions"] if result.is_a?(Hash)
        unless rows.is_a?(Array) && rows.all? { |row| row.is_a?(Hash) && row["unique_code"].is_a?(String) && !row["unique_code"].empty? }
          raise TradingLabAPI::Error, "invalid subscriptions"
        end

        # Lab returns oldest subscriptions first. Keep private identifiers on the server.
        data = rows.reverse.map do |row|
          item = row.slice(*fields)
          item[timestamp] = watch_time(row[timestamp])
          item
        end
        { "data" => data }
      end

      def set_trader_watch(init_data:, code:, following:)
        owner = paper_lab_owner(init_data)
        unless code.is_a?(String) && TradingLabAPI::UNIQUE_CODE.match?(code) && [true, false].include?(following)
          raise ArgumentError, "invalid trader subscription"
        end

        if following
          # Keep a label already set by the bot, including when a stale client repeats a follow.
          current = @trading_lab_api.watch_subscriptions(owner: owner)
          rows = current["subscriptions"] if current.is_a?(Hash)
          raise TradingLabAPI::Error unless rows.is_a?(Array) && rows.all? { |row| row.is_a?(Hash) && row["unique_code"] }
          unless rows.any? { |row| row["unique_code"] == code }
            result = @trading_lab_api.watch_subscribe(owner: owner, unique_code: code, label: code)
            raise TradingLabAPI::Error unless result.is_a?(Hash) && result["unique_code"] == code
          end
        else
          result = @trading_lab_api.watch_unsubscribe(owner: owner, unique_code: code)
          raise TradingLabAPI::Error unless result.is_a?(Hash) && [true, false].include?(result["removed"])
        end
        { "data" => { "unique_code" => code, "following" => following } }
      end

      def trader_history(init_data:, code:, before: nil)
        paper_lab_owner(init_data)
        raise ArgumentError, "invalid cursor" unless before.nil? || before.is_a?(String)
        page = @trading_lab_api.trader_trades(code, before: before)
        unless page.is_a?(Hash) && page["trader_code"] == code && page["summary"].is_a?(Hash) &&
               page["trades"].is_a?(Array) && page["trades"].all? { |row| row.is_a?(Hash) && row["stake"].is_a?(Hash) }
          raise TradingLabAPI::Error, "invalid trade history"
        end
        data = page.slice("trader_code", "observed_at", "next_before")
        data["summary"] = page["summary"].slice("trades_closed", "trades_measured", "hit_rate", "average_return", "trader_average_return")
        data["trades"] = page["trades"].map do |row|
          row.slice("instrument", "side", "close_price", "exchange_closed_at", "trader_return", "follower_return")
             .merge(row["stake"].slice("open_price", "leverage"))
        end
        { "data" => data }
      end

      def demo_history(init_data:)
        owner = paper_lab_owner(init_data)
        return { "data" => [] } unless defined?(OkxDemo) && OkxDemo.enabled?

        { "data" => OkxDemo.rpc("history", owner: owner) }
      rescue OkxDemo::Failure
        { "data" => [] }
      end

      def paper_activity(init_data:)
        owner = paper_lab_owner(init_data)
        result = @trading_lab_api.paper_activity(owner: owner)
        rows = result["items"] if result.is_a?(Hash)
        unless rows.is_a?(Array) && rows.all? { |row| row.is_a?(Hash) && row["opening_id"].is_a?(String) }
          raise TradingLabAPI::Error
        end
        items = rows.map do |row|
          item = row.slice("opening_id", "unique_code", "instrument", "side", "status", "accepted", "observed_at", "closed_at")
          if row["result"].is_a?(Hash) && row["status"] == "closed" && row["accepted"] == true
            item["result"] = row["result"].slice("entry", "exit", "exit_at", "fees", "slippage", "net_usdt")
          end
          item
        end
        { "data" => items }
      end

      def paper_signal(init_data:, id:)
        owner = paper_lab_owner(init_data)
        row = @trading_lab_api.opening_status(owner: owner, id: id)
        raise TradingLabAPI::JobError.new(404, "opening_not_found") unless row
        data = row.slice("instrument", "side", "status", "open_price", "last_seen_at", "close_price", "exchange_closed_at")
        opening = Array(row["timeline"]).find { |event| event.is_a?(Hash) && event["kind"] == "opened" }
        data["signal"] = opening.slice("signal_price", "observed_at") if opening
        data["plan"] = row["plan"].slice("price", "margin", "planned_loss", "stop", "leverage") if row["plan"].is_a?(Hash)
        quote = row["quote"]
        if quote.is_a?(Hash) && quote["status"] == "fresh"
          data["quote"] = quote.slice("last", "exchange_updated_at", "fetched_at")
        end
        { "data" => data }
      end

      def change_paper_signal(init_data:, id:, action:)
        owner = paper_lab_owner(init_data)
        case action
        when "accept"
          result = @trading_lab_api.accept_opening(owner: owner, id: id)
          raise TradingLabAPI::Error unless result.is_a?(Hash) && [true, false].include?(result["accepted"])
          { "data" => { "accepted" => result["accepted"], "verdict" => result.dig("plan", "verdict"),
                        "reason" => result.dig("plan", "reason") } }
        when "cancel"
          row = @trading_lab_api.opening_status(owner: owner, id: id)
          unless row && row["plan"].is_a?(Hash) && row["status"] == "open"
            raise TradingLabAPI::JobError.new(409, "position_unavailable")
          end
          result = @trading_lab_api.cancel_accepted_opening(owner: owner, id: id)
          raise TradingLabAPI::Error unless result.is_a?(Hash) && result["cancelled"] == true
          { "data" => { "cancelled" => true } }
        else
          raise ArgumentError, "invalid paper action"
        end
      end

      def trading_leaders(init_data:, options: {})
        raise PurchaseFlow::AccessDenied, "paper trading unavailable" unless @trading_lab_api
        _session, user = authenticate(init_data)
        authorize_paper_trading!(user)
        { "data" => @trading_lab_api.leaders(options: options) }
      end

      def trading_copy_replay(init_data:, unique_code:, options: {})
        raise PurchaseFlow::AccessDenied, "paper trading unavailable" unless @trading_lab_api
        _session, user = authenticate(init_data)
        authorize_paper_trading!(user)
        { "data" => @trading_lab_api.copy_replay(unique_code: unique_code, options: options) }
      end

      def start_trading_copy_job(init_data:, unique_code:, options: {})
        raise PurchaseFlow::AccessDenied, "paper trading unavailable" unless @trading_lab_api
        _session, user = authenticate(init_data)
        authorize_paper_trading!(user)
        { "data" => @trading_lab_api.start_copy_replay(unique_code: unique_code, options: options, owner: user.fetch("id")) }
      end

      def trading_copy_job(init_data:, job_id:)
        raise PurchaseFlow::AccessDenied, "paper trading unavailable" unless @trading_lab_api
        _session, user = authenticate(init_data)
        authorize_paper_trading!(user)
        { "data" => @trading_lab_api.copy_replay_job(job_id: job_id, owner: user.fetch("id")) }
      end

      def quote(init_data:, sku:, quantity:, locale:, recipient: nil)
        session, user = authenticate(init_data)
        quote = @purchase_flow.quote(
          sku: sku,
          quantity: quantity,
          recipient: recipient,
          user: user,
          telegram_user: session.user,
          chat: session.chat,
          locale: normalized_locale(locale)
        )
        { "data" => quote }
      end

      def accept(init_data:, quote_id:, consent: nil)
        session, user = authenticate(init_data)
        consent_locale = consent.is_a?(Hash) ? consent["locale"] : nil
        selected_locale = normalized_locale(consent_locale || session.user["language_code"])
        consent_proof = if @payments
                          @payment_terms.accept(
                            client_consent: consent,
                            telegram_user_id: session.user.fetch("id"),
                            locale: selected_locale
                          )
                        end
        order = @purchase_flow.accept(quote_id: quote_id, user: user)
        order = @payments.attach_invoice(
          order: order,
          telegram_user: session.user,
          consent: consent_proof
        ) if @payments
        { "data" => order }
      end

      def refresh(init_data:, order_id:)
        _session, user = authenticate(init_data)
        { "data" => @purchase_flow.refresh(order_id: order_id, user: user) }
      end

      def broker_listings(init_data:)
        _session, user = authenticate(init_data)
        { "data" => @market_api.broker_listings(actor_user_id: user.fetch("id")) }
      end

      def create_broker_listing(init_data:, sku:, quantity:, price_amount:, currency:)
        _session, user = authenticate(init_data)
        { "data" => @market_api.create_broker_listing(
          actor_user_id: user.fetch("id"),
          sku: sku,
          quantity: quantity,
          price_amount: price_amount,
          currency: currency
        ) }
      end

      def update_broker_listing(init_data:, listing_id:, quantity:, price_amount:, currency:, version:)
        _session, user = authenticate(init_data)
        { "data" => @market_api.update_broker_listing(
          actor_user_id: user.fetch("id"),
          listing_id: listing_id,
          quantity: quantity,
          price_amount: price_amount,
          currency: currency,
          version: version
        ) }
      end

      def withdraw_broker_listing(init_data:, listing_id:, version:)
        _session, user = authenticate(init_data)
        { "data" => @market_api.withdraw_broker_listing(
          actor_user_id: user.fetch("id"),
          listing_id: listing_id,
          version: version
        ) }
      end

      def admin_products(init_data:, locale:)
        _session, user = authenticate(init_data)
        {
          "data" => @market_api.admin_products(
            actor_user_id: user.fetch("id"),
            locale: normalized_locale(locale)
          )
        }
      end

      def create_admin_product(init_data:, sku:, attributes:, localization:)
        _session, user = authenticate(init_data)
        { "data" => @market_api.create_admin_product(actor_user_id: user.fetch("id"), sku: sku, attributes: attributes, localization: localization) }
      end

      def update_admin_product(init_data:, sku:, version:, attributes:)
        _session, user = authenticate(init_data)
        { "data" => @market_api.update_admin_product(actor_user_id: user.fetch("id"), sku: sku, version: version, attributes: attributes) }
      end

      def save_admin_product_localization(init_data:, sku:, locale:, full_name:, button_label:, version: nil)
        _session, user = authenticate(init_data)
        { "data" => @market_api.save_admin_product_localization(actor_user_id: user.fetch("id"), sku: sku, locale: locale,
                                                                  full_name: full_name, button_label: button_label, version: version) }
      end

      def admin_price_proposal(init_data:, locale:)
        _session, user = authenticate(init_data)
        @market_api.admin_price_proposal(actor_user_id: user.fetch("id"), locale: normalized_locale(locale))
      end

      def admin_price_history(init_data:, limit:)
        _session, user = authenticate(init_data)
        @market_api.admin_price_history(actor_user_id: user.fetch("id"), limit: limit)
      end

      def apply_admin_prices(init_data:, revision:, prices:)
        _session, user = authenticate(init_data)
        @market_api.apply_admin_prices(actor_user_id: user.fetch("id"), revision: revision, prices: prices)
      end

      private

      def special_account(telegram_id)
        account = @special_checkout.identity.telegram_account(telegram_id)
        return { "state" => account.state, "link_url" => @special_checkout.link_url,
                 "link_refusal" => account.link_refusal } unless account.linked?

        { "state" => "linked", "bond" => account.pub_dress, "seeds" => account.seeds.to_s,
          "held" => account.special_held, "purchase_open" => account.purchase_open }
      rescue NilxIdentityAPI::Error
        { "state" => "unavailable" }
      end

      def watch_time(value)
        Time.parse(value).utc.iso8601 if value.is_a?(String)
      rescue ArgumentError
        nil
      end

      def paper_lab_owner(init_data)
        raise PurchaseFlow::AccessDenied, "paper trading unavailable" unless @trading_lab_api
        _session, user = authenticate(init_data)
        authorize_paper_trading!(user)
        @trading_lab_api.watch_owner_reference(user.fetch("id"))
      end

      # The Telegram ID of the administrator who asks about the BTC experiment.
      def quant_administrator(init_data)
        raise PurchaseFlow::AccessDenied, "paper trading unavailable" unless @trading_lab_api
        session, user = authenticate(init_data)
        authorize_paper_trading!(user)
        raise PurchaseFlow::AccessDenied, "administrator access required" unless user.dig("attributes", "role") == "admin"
        session.user.fetch("id")
      end

      def paper_trading_user?(user)
        attributes = user.fetch("attributes")
        attributes["status"] == "active" && PAPER_TRADING_ROLES.include?(attributes["role"])
      end

      def authorize_paper_trading!(user)
        raise PurchaseFlow::AccessDenied, "inactive market account" unless user.dig("attributes", "status") == "active"
        raise PurchaseFlow::AccessDenied, "paper trading requires an eligible market account" unless paper_trading_user?(user)
      end

      def verified_session(init_data)
        @authentication.verify(init_data)
      end

      def authenticate(init_data)
        session = verified_session(init_data)
        user = @market_api.authenticate_telegram(user: session.user, chat: session.chat)
        [session, user]
      end

      def normalized_locale(locale)
        Locale.normalize(locale)
      end
    end
end
