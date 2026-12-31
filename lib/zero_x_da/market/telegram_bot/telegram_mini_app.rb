# frozen_string_literal: true

require_relative "namespace"

require "json"
require "net/http"
require "rack"
require_relative "market_api"
require_relative "purchase_flow"
require_relative "telegram_web_app_auth"
require_relative "trading_lab_api"

module ZeroXDA::Market::TelegramBot
    class TelegramMiniApp
      JSON_HEADERS = {
        "content-type" => "application/json; charset=utf-8",
        "cache-control" => "no-store"
      }.freeze
      ASSET_CACHE = "public, max-age=300, stale-while-revalidate=3600"
      CONTENT_SECURITY_POLICY = [
        "default-src 'self'",
        "script-src 'self' https://telegram.org https://cdn.jsdelivr.net",
        "style-src 'self'",
        "connect-src 'self'",
        "img-src 'self' data: https:",
        "font-src 'self' data:"
      ].join("; ").freeze
      RESOURCE_ID_PATTERN = /\A[A-Za-z0-9:_-]{1,80}\z/

      PRODUCTION_CORE_ASSET = %r{\A/webapp/core/(?<asset>revision\.txt|[0-9a-f]{40}/[a-z][a-z0-9-]*\.js)\z}

      def initialize(service:, root:, production_core: false)
        @service = service
        @production_core = production_core
        @files = Rack::Files.new(File.expand_path(root))
      end

      def call(environment)
        request = Rack::Request.new(environment)
        return redirect_to_index if request.get? && request.path_info == "/webapp"
        return bootstrap(request) if request.get? && request.path_info == "/webapp/bootstrap"
        if request.post? && request.path_info == "/webapp/trading/live"
          return post_document(200, @service.live_spot(init_data: init_data(request), body: request_document(request)))
        end
        return paper_replay(request) if request.post? && request.path_info == "/webapp/trading/replays"
        if request.get? && request.path_info == "/webapp/trading/paper-bank"
          return json_document(200, @service.paper_bank(init_data: init_data(request)))
        end
        if request.get? && request.path_info == "/webapp/trading/quant"
          return json_document(200, @service.quant_board(init_data: init_data(request)))
        end
        if request.put? && request.path_info == "/webapp/trading/quant/alerts"
          body = request_document(request)
          raise ArgumentError, "invalid alerts request" unless body.keys == ["enabled"]
          return json_document(200, @service.set_quant_alerts(init_data: init_data(request), enabled: body["enabled"]))
        end
        if request.path_info == "/webapp/trading/paper-budget"
          return json_document(200, @service.paper_budget(init_data: init_data(request))) if request.get?
          if request.put?
            body = request_document(request)
            raise ArgumentError, "invalid paper budget request" unless body.keys == ["budget"]
            return json_document(200, @service.set_paper_budget(init_data: init_data(request), amount: body["budget"]))
          end
        end
        if request.get? && (watch = request.path_info.match(%r{\A/webapp/trading/watch/(traders|positions)\z}))
          return json_document(200, @service.trading_watch(init_data: init_data(request), kind: watch[1]))
        end
        if request.post? && request.path_info == "/webapp/trading/watch/traders"
          body = request_document(request)
          raise ArgumentError, "invalid subscription" unless body.keys.sort == %w[following unique_code]
          return post_document(200, @service.set_trader_watch(init_data: init_data(request),
            code: body["unique_code"], following: body["following"]))
        end
        if request.get? && (profile = request.path_info.match(%r{\A/webapp/trading/watch/traders/([A-Za-z0-9]{16}|[0-9]{18})/trades\z}))
          return json_document(200, @service.trader_history(init_data: init_data(request),
            code: profile[1], before: request.GET["before"]))
        end
        if request.get? && request.path_info == "/webapp/trading/demo"
          return json_document(200, @service.demo_history(init_data: init_data(request)))
        end
        if request.get? && request.path_info == "/webapp/trading/activity"
          return json_document(200, @service.paper_activity(init_data: init_data(request)))
        end
        if (signal = request.path_info.match(%r{\A/webapp/trading/openings/([1-9]\d{0,17})\z}))
          return json_document(200, @service.paper_signal(init_data: init_data(request), id: signal[1])) if request.get?
          if request.post?
            body = request_document(request)
            raise ArgumentError, "invalid signal action" unless body.keys == ["action"]
            return post_document(200, @service.change_paper_signal(init_data: init_data(request), id: signal[1], action: body["action"]))
          end
        end
        return trading_leaders(request) if request.get? && request.path_info == "/webapp/trading/leaders"
        return trading_copy_replay(request) if request.post? && request.path_info == "/webapp/trading/copy-replays"
        return start_trading_copy_job(request) if request.post? && request.path_info == "/webapp/trading/copy-replay-jobs"
        if request.get? && (job = request.path_info.match(%r{\A/webapp/trading/copy-replay-jobs/([0-9a-f]{32})\z}))
          return post_document(200, @service.trading_copy_job(init_data: init_data(request), job_id: job[1]))
        end
        return quote(request) if request.post? && request.path_info == "/webapp/quotes"
        return broker_listings(request) if request.get? && request.path_info == "/webapp/broker/listings"
        return create_broker_listing(request) if request.post? && request.path_info == "/webapp/broker/listings"
        return admin_products(request) if request.get? && request.path_info == "/webapp/admin/products"
        return create_admin_product(request) if request.post? && request.path_info == "/webapp/admin/products"
        return admin_price_proposal(request) if request.get? && request.path_info == "/webapp/admin/prices/proposal"
        return admin_price_history(request) if request.get? && request.path_info == "/webapp/admin/prices/history"
        return apply_admin_prices(request) if request.post? && request.path_info == "/webapp/admin/prices"

        if request.post? && (match = request.path_info.match(%r{\A/webapp/quotes/([^/]+)/accept\z}))
          return accept(request, resource_id(match[1]))
        end
        if request.get? && (match = request.path_info.match(%r{\A/webapp/orders/([^/]+)\z}))
          return refresh(request, resource_id(match[1]))
        end
        if request.patch? && (match = request.path_info.match(%r{\A/webapp/broker/listings/([^/]+)\z}))
          return update_broker_listing(request, resource_id(match[1]))
        end
        if request.delete? && (match = request.path_info.match(%r{\A/webapp/broker/listings/([^/]+)\z}))
          return withdraw_broker_listing(request, resource_id(match[1]))
        end
        if request.patch? && (match = request.path_info.match(%r{\A/webapp/admin/products/([^/]+)\z}))
          return update_admin_product(request, resource_id(match[1]))
        end
        localization_match = request.path_info.match(
          %r{\A/webapp/admin/products/([^/]+)/localizations/([^/]+)\z}
        )
        if request.put? && localization_match
          return save_admin_product_localization(
            request,
            resource_id(localization_match[1]),
            resource_id(localization_match[2])
          )
        end

        if @production_core && request.get? && (match = PRODUCTION_CORE_ASSET.match(request.path_info))
          return production_core_asset(match[:asset])
        end
        return static_asset(request, environment) if request.get? || request.head?

        json_response(404, status: "error", error: "not_found")
      rescue TelegramWebAppAuth::Invalid => error
        json_response(401, status: "error", error: "invalid_telegram_session", message: error.message)
      rescue PurchaseFlow::AccessDenied => error
        json_response(403, status: "error", error: "access_denied", message: error.message)
      rescue PurchaseFlow::UnpricedProduct, ArgumentError => error
        json_response(422, status: "error", error: "invalid_request", message: error.message)
      rescue TradingLabAPI::JobError => error
        json_response(error.status, status: "error", error: error.code, code: error.code)
      rescue TradingLabAPI::Error => error
        # `error` keeps its stable value; `code` tells the client which user text to show (timeout or not).
        json_response(502, status: "error", error: "trading_lab_unavailable", code: error.code, message: error.message)
      rescue MarketAPI::Error => error
        json_response(error.status, status: "error", error: error.code, message: error.message)
      rescue JSON::ParserError
        json_response(400, status: "error", error: "invalid_json")
      end

      private

      def bootstrap(request)
        document = @service.bootstrap(
          init_data: init_data(request),
          locale: request.params["locale"]
        )
        json_document(200, document)
      end

      def paper_replay(request)
        body = request_document(request)
        document = @service.paper_replay(init_data: init_data(request), events: body.fetch("events"), options: body.fetch("options", {}))
        post_document(200, document)
      end

      def trading_leaders(request)
        document = @service.trading_leaders(init_data: init_data(request), options: request.GET)
        post_document(200, document)
      end

      def trading_copy_replay(request)
        body = request_document(request)
        document = @service.trading_copy_replay(init_data: init_data(request), unique_code: body.fetch("unique_code"),
                                                options: body.fetch("options", {}))
        post_document(200, document)
      end

      def start_trading_copy_job(request)
        body = request_document(request)
        raise ArgumentError, "invalid copy replay request" unless body.key?("unique_code") && (body.keys - %w[unique_code options]).empty?
        document = @service.start_trading_copy_job(init_data: init_data(request), unique_code: body.fetch("unique_code"), options: body.fetch("options", {}))
        post_document(202, document)
      end

      def quote(request)
        body = request_document(request)
        document = @service.quote(
          init_data: init_data(request),
          sku: body.fetch("sku"),
          quantity: body.fetch("quantity", 1),
          recipient: body["recipient"],
          locale: body["locale"]
        )
        post_document(201, document)
      end

      def accept(request, quote_id)
        request_document(request, allow_empty: true)
        document = @service.accept(init_data: init_data(request), quote_id: quote_id)
        post_document(201, document)
      end

      def refresh(request, order_id)
        document = @service.refresh(init_data: init_data(request), order_id: order_id)
        json_document(200, document)
      end

      def broker_listings(request)
        json_document(200, @service.broker_listings(init_data: init_data(request)))
      end

      def create_broker_listing(request)
        body = request_document(request)
        document = @service.create_broker_listing(
          init_data: init_data(request),
          sku: body.fetch("sku"),
          quantity: body.fetch("quantity"),
          price_amount: body.fetch("price_amount"),
          currency: body.fetch("currency")
        )
        post_document(201, document)
      end

      def update_broker_listing(request, listing_id)
        body = request_document(request)
        document = @service.update_broker_listing(
          init_data: init_data(request),
          listing_id: listing_id,
          quantity: body.fetch("quantity"),
          price_amount: body.fetch("price_amount"),
          currency: body.fetch("currency"),
          version: body.fetch("version")
        )
        json_document(200, document)
      end

      def withdraw_broker_listing(request, listing_id)
        body = request_document(request)
        document = @service.withdraw_broker_listing(
          init_data: init_data(request),
          listing_id: listing_id,
          version: body.fetch("version")
        )
        json_document(200, document)
      end

      def admin_products(request)
        document = @service.admin_products(
          init_data: init_data(request),
          locale: request.params["locale"]
        )
        json_document(200, document)
      end

      def create_admin_product(request)
        body = request_document(request)
        document = @service.create_admin_product(
          init_data: init_data(request),
          sku: body.fetch("sku"),
          attributes: body.fetch("attributes"),
          localization: body.fetch("localization")
        )
        post_document(201, document)
      end

      def update_admin_product(request, sku)
        body = request_document(request)
        document = @service.update_admin_product(
          init_data: init_data(request),
          sku: sku,
          version: body.fetch("version"),
          attributes: body.fetch("attributes")
        )
        json_document(200, document)
      end

      def save_admin_product_localization(request, sku, locale)
        body = request_document(request)
        document = @service.save_admin_product_localization(
          init_data: init_data(request),
          sku: sku,
          locale: locale,
          full_name: body.fetch("full_name"),
          button_label: body.fetch("button_label"),
          version: body["version"]
        )
        json_document(body.key?("version") ? 200 : 201, document)
      end

      def admin_price_proposal(request)
        document = @service.admin_price_proposal(
          init_data: init_data(request),
          locale: request.params["locale"]
        )
        json_document(200, document)
      end

      def admin_price_history(request)
        document = @service.admin_price_history(
          init_data: init_data(request),
          limit: request.params.fetch("limit", 20)
        )
        json_document(200, document)
      end

      def apply_admin_prices(request)
        body = request_document(request)
        document = @service.apply_admin_prices(
          init_data: init_data(request),
          revision: body.fetch("revision"),
          prices: body.fetch("prices")
        )
        post_document(201, document)
      end

      def init_data(request)
        request.get_header("HTTP_X_TELEGRAM_INIT_DATA").to_s
      end

      def request_document(request, allow_empty: false)
        body = request.body.read(65_537)
        return {} if allow_empty && body.empty?
        raise ArgumentError, "request body is too large" if body.bytesize > 65_536

        document = JSON.parse(body)
        raise ArgumentError, "request body must be an object" unless document.is_a?(Hash)

        document
      end

      def resource_id(value)
        id = value.to_s
        raise ArgumentError, "resource id is invalid" unless RESOURCE_ID_PATTERN.match?(id)

        id
      end

      def redirect_to_index
        [
          302,
          {
            "location" => "/webapp/",
            "cache-control" => "no-store",
            "content-length" => "0"
          },
          []
        ]
      end

      def production_core_asset(asset)
        upstream = Net::HTTP.new("market-webapp-production", 1927, nil)
        upstream.open_timeout = 2
        upstream.read_timeout = 3
        upstream.max_retries = 0
        response = upstream.get("/#{asset}")
        return json_response(404, status: "error", error: "not_found") if response.code == "404"
        return json_response(503, status: "error", error: "webapp_core_unavailable") unless response.is_a?(Net::HTTPOK)

        manifest = asset == "revision.txt"
        [
          200,
          {
            "content-type" => manifest ? "text/plain; charset=utf-8" : "application/javascript; charset=utf-8",
            "cache-control" => manifest ? "no-store" : "public, max-age=31536000, immutable",
            "x-content-type-options" => "nosniff"
          },
          [response.body]
        ]
      rescue IOError, SocketError, SystemCallError, Net::OpenTimeout, Net::ReadTimeout
        json_response(503, status: "error", error: "webapp_core_unavailable")
      end

      def static_asset(request, environment)
        path = request.path_info.delete_prefix("/webapp")
        path = "/index.html" if path.empty? || path == "/"
        status, headers, body = @files.call(environment.merge("PATH_INFO" => path))
        return json_response(404, status: "error", error: "not_found") unless status == 200

        cache_control = path == "/index.html" ? "no-store" : ASSET_CACHE
        [
          status,
          headers.merge(
            "cache-control" => cache_control,
            "content-security-policy" => CONTENT_SECURITY_POLICY,
            "x-content-type-options" => "nosniff"
          ),
          body
        ]
      end

      def json_document(status, document)
        [status, JSON_HEADERS, [JSON.generate(document)]]
      end

      def post_document(status, document)
        json_document(status, { "status" => "ok" }.merge(document))
      end

      def json_response(status, **document)
        json_document(status, document)
      end
    end
end
