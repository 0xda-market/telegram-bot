# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require_relative "namespace"

require "json"
require "openssl"
require "net/http"
require "timeout"
require "uri"

module ZeroXDA::Market::TelegramBot
    class MarketAPI
      OPEN_TIMEOUT = 10
      READ_TIMEOUT = 75
      MAX_REQUEST_ATTEMPTS = 6
      RETRYABLE_STATUS_CODES = %w[502 503 504].freeze
      RETRY_BACKOFF_SECONDS = [2, 4, 8, 16, 30].freeze
      TRANSIENT_ERRORS = [IOError, SystemCallError, Timeout::Error].freeze
      TELEGRAM_PROVIDER = "telegram"
      RESOURCE_ID_PATTERN = /\A[A-Za-z0-9:_-]{1,80}\z/
      TELEGRAM_USER_ID_PATTERN = /\A\d+\z/

      class RetryableResponseError < StandardError; end

      class Error < StandardError
        attr_reader :code, :status

        def initialize(message, code: "market_api_error", status: 502)
          @code = code
          @status = status
          super(message)
        end
      end

      def initialize(base_url:, token:, sleeper: Kernel.method(:sleep))
        raise ArgumentError, "Market API token must not be empty" if token.to_s.empty?

        @base_url = URI("#{base_url.delete_suffix("/")}/")
        @token = token
        @sleeper = sleeper
      end

      # Telegram is translated at the adapter boundary. Core receives only the
      # generic external-identity contract and returns an internal market user.
      def authenticate_telegram(user:, chat:)
        document = post(
          "v1/auth/external",
          provider: TELEGRAM_PROVIDER,
          provider_user_id: user.fetch("id").to_s,
          provider_data: {
            chat_id: chat.fetch("id").to_s,
            username: user["username"],
            first_name: user["first_name"],
            last_name: user["last_name"],
            language_code: user["language_code"]
          }.compact
        )
        document.fetch("data")
      end

      # Adds a verified identity of another provider to the market user of this
      # Telegram account, so signing in with either reaches that user. Core never
      # merges users: it refuses with 409 and the reason as the error code
      # (identity_linked_elsewhere, provider_already_linked, user_not_active).
      def link_to_telegram(telegram_user_id:, provider:, provider_user_id:, provider_data: {})
        document = post(
          "v1/auth/external/link",
          to: { provider: TELEGRAM_PROVIDER, provider_user_id: telegram_user_id.to_s },
          provider: provider,
          provider_user_id: provider_user_id.to_s,
          provider_data: provider_data
        )
        document.fetch("data")
      end

      def health
        get("health", authenticated: false, allow_error_status: true)
      end

      # Keep Telegram presentation fields local to the bot. The core response
      # remains provider-neutral and exposes identities[] only.
      def active_users
        raw_active_users.map { |profile| adapt_user_profile(profile) }
      end

      def products(locale: "en_US", currency: nil, preview_0x1: false)
        query = { locale: locale }
        query[:currency] = currency if currency
        query[:preview_0x1] = "true" if preview_0x1
        get(
          "v1/products?#{URI.encode_www_form(query)}",
          authenticated: true
        ).fetch("data")
      end

      # Goods the market sells in an issuer denomination right now, with the
      # current price. Only these can be ordered.
      def denomination_prices(code, locale: "en_US")
        get(
          "v1/denominations/#{resource_id(code)}/prices?#{URI.encode_www_form(locale: locale)}",
          authenticated: true
        ).fetch("data")
      end

      # Customer issuer-order routes. Each call carries a short-lived signed
      # assertion that this market user is the Telegram account the bot has
      # just verified (`X-Market-Customer-Assertion`, see core
      # docs/architecture/issuer-orders.md).
      def create_issuer_order(customer:, sku:, denomination:, idempotency_key:, **confirmed_terms)
        write_request(Net::HTTP::Post, "v1/issuer-orders",
                      { sku: sku, denomination: denomination, idempotency_key: idempotency_key, **confirmed_terms },
                      customer: customer).fetch("data")
      end

      def issuer_order(id, customer:)
        uri = URI.join(@base_url, "v1/issuer-orders/#{resource_id(id)}")
        request = Net::HTTP::Get.new(uri)
        request["authorization"] = "Bearer #{@token}"
        sign_customer(request, customer)
        perform(uri, request).fetch("data")
      end

      def cancel_issuer_order(id, customer:)
        write_request(Net::HTTP::Post, "v1/issuer-orders/#{resource_id(id)}/cancel", {}, customer: customer)
          .fetch("data")
      end

      # The signing key for customer assertions. Without it the bot never
      # calls customer issuer-order routes.
      def customer_assertions(secret:, clock: -> { Time.now.utc })
        raise ArgumentError, "customer assertion secret must be at least 32 bytes" if secret.to_s.bytesize < 32

        @assertion_secret = secret.to_s
        @assertion_clock = clock
        self
      end

      def customer_assertions?
        !@assertion_secret.nil?
      end

      def currencies(locale: "en_US")
        get(
          "v1/currencies?#{URI.encode_www_form(locale: locale)}",
          authenticated: true
        ).fetch("data")
      end

      def create_intent(capability:, payload:, context: {})
        post(
          "v1/intents",
          capability: capability,
          payload: payload,
          context: context
        ).fetch("data")
      end

      def intent(id)
        get("v1/intents/#{resource_id(id)}", authenticated: true).fetch("data")
      end

      def quote_intent(intent_id)
        post("v1/intents/#{resource_id(intent_id)}/quotes", {}).fetch("data")
      end

      def quote(id)
        get("v1/quotes/#{resource_id(id)}", authenticated: true).fetch("data")
      end

      def accept_quote(id)
        post("v1/quotes/#{resource_id(id)}/accept", {}).fetch("data")
      end

      def order(id)
        get("v1/orders/#{resource_id(id)}", authenticated: true).fetch("data")
      end

      def execute_order(id)
        post("v1/orders/#{resource_id(id)}/execute", {}).fetch("data")
      end

      def broker_listings(actor_user_id:)
        get(
          "v1/broker/listings?#{URI.encode_www_form(actor_user_id: actor_user_id)}",
          authenticated: true
        ).fetch("data")
      end

      def create_broker_listing(actor_user_id:, sku:, quantity:, price_amount:, currency:)
        post(
          "v1/broker/listings",
          actor_user_id: actor_user_id,
          sku: sku,
          quantity: quantity,
          price_amount: price_amount,
          currency: currency
        ).fetch("data")
      end

      def update_broker_listing(actor_user_id:, listing_id:, quantity:, price_amount:, currency:, version:)
        patch(
          "v1/broker/listings/#{resource_id(listing_id)}",
          actor_user_id: actor_user_id,
          quantity: quantity,
          price_amount: price_amount,
          currency: currency,
          version: version
        ).fetch("data")
      end

      def withdraw_broker_listing(actor_user_id:, listing_id:, version:)
        delete(
          "v1/broker/listings/#{resource_id(listing_id)}",
          actor_user_id: actor_user_id,
          version: version
        ).fetch("data")
      end

      def price_proposal(actor_user_id:, locale: "en_US")
        get(
          "v1/admin/prices/proposal?#{URI.encode_www_form(
            actor_user_id: actor_user_id,
            locale: locale
          )}",
          authenticated: true
        ).fetch("data")
      end

      def apply_prices(actor_user_id:, prices:)
        post(
          "v1/admin/prices",
          actor_user_id: actor_user_id,
          prices: prices
        ).fetch("data")
      end

      # Telegram-facing target references are resolved to internal UUIDs here
      # through the provider-neutral core lookup. The authenticated actor UUID
      # authorizes both lookup and assignment without enumerating active users.
      def set_admin(actor_user_id:, target:)
        profile = resolve_telegram_target(actor_user_id: actor_user_id, target: target)
        assignment = post(
          "v1/admin/users/set-admin",
          actor_user_id: actor_user_id,
          target_user_id: profile.fetch("id")
        ).fetch("data")
        assignment["attributes"] = profile.fetch("attributes").merge(
          assignment.fetch("attributes")
        )
        assignment
      end

      private

      def resource_id(value)
        id = value.to_s
        raise ArgumentError, "resource id is invalid" unless RESOURCE_ID_PATTERN.match?(id)

        id
      end

      def raw_active_users
        get("v1/users?status=active", authenticated: true).fetch("data")
      end

      def adapt_user_profile(profile)
        attributes = profile.fetch("attributes")
        identities = attributes.fetch("identities", [])
        telegram = identities.find { |identity| identity["provider"] == TELEGRAM_PROVIDER }
        data = telegram&.fetch("provider_data", {}) || {}

        profile.merge(
          "attributes" => attributes.merge(
            "telegram_user_id" => telegram&.fetch("provider_user_id", nil),
            "telegram_chat_id" => data["chat_id"],
            "telegram_username" => data["username"],
            "telegram_first_name" => data["first_name"],
            "telegram_last_name" => data["last_name"],
            "language_code" => data["language_code"]
          )
        )
      end

      def resolve_telegram_target(actor_user_id:, target:)
        normalized = target.to_s.strip
        raise ArgumentError, "target must not be empty" if normalized.empty?

        query = {
          actor_user_id: actor_user_id,
          provider: TELEGRAM_PROVIDER
        }
        if normalized.start_with?("@")
          username = normalized.delete_prefix("@")
          raise ArgumentError, "Telegram username must not be empty" if username.empty?

          query.merge!(
            provider_data_key: "username",
            provider_data_value: username,
            case_insensitive: "true"
          )
        else
          unless TELEGRAM_USER_ID_PATTERN.match?(normalized)
            raise ArgumentError, "target must be @username or Telegram user ID"
          end

          query[:provider_user_id] = normalized
        end

        profile = get(
          "v1/admin/users/by-external-identity?#{URI.encode_www_form(query)}",
          authenticated: true
        ).fetch("data")
        adapt_user_profile(profile)
      end

      def get(path, authenticated:, allow_error_status: false)
        uri = URI.join(@base_url, path)
        request = Net::HTTP::Get.new(uri)
        request["authorization"] = "Bearer #{@token}" if authenticated
        perform(uri, request, allow_error_status: allow_error_status)
      end

      def post(path, payload)
        write_request(Net::HTTP::Post, path, payload)
      end

      def patch(path, payload)
        write_request(Net::HTTP::Patch, path, payload)
      end

      def delete(path, payload)
        write_request(Net::HTTP::Delete, path, payload)
      end

      def write_request(request_class, path, payload, customer: nil)
        uri = URI.join(@base_url, path)
        request = request_class.new(uri)
        request["authorization"] = "Bearer #{@token}"
        request["content-type"] = "application/json"
        sign_customer(request, customer) if customer
        request.body = JSON.generate(payload)
        perform(uri, request)
      end

      ASSERTION_DOMAIN = "zero-x-da-market-customer-v1."
      ASSERTION_LIFETIME = 60

      # customer: { user_id:, telegram_user_id: } for a Telegram identity the
      # bot verified in this same update.
      def sign_customer(request, customer)
        raise Error.new("customer assertions are not configured", code: "issuer_orders_unavailable") unless @assertion_secret

        now = @assertion_clock.call.to_i
        claims = { "user_id" => customer.fetch(:user_id).to_s, "provider" => TELEGRAM_PROVIDER,
                   "provider_user_id" => customer.fetch(:telegram_user_id).to_s,
                   "iat" => now, "exp" => now + ASSERTION_LIFETIME }
        payload = [JSON.generate(claims)].pack("m0").tr("+/", "-_").delete("=")
        mac = OpenSSL::HMAC.hexdigest("SHA256", @assertion_secret, ASSERTION_DOMAIN + payload)
        request["x-market-customer-assertion"] = "v1.#{payload}.#{mac}"
      end

      def perform(uri, request, allow_error_status: false)
        response, document = request_with_retry(uri, request)
        return document if response.is_a?(Net::HTTPSuccess) || allow_error_status

        failure = document.fetch("errors", [{}]).first
        raise Error.new(
          failure["message"] || "Market API request failed",
          code: failure["code"] || response.code,
          status: response.code.to_i
        )
      rescue RetryableResponseError, JSON::ParserError, IOError, SystemCallError, Timeout::Error => error
        raise Error, "Market API request failed: #{error.message}"
      end

      def request_with_retry(uri, request)
        attempts = 0

        begin
          attempts += 1
          response = perform_http_request(uri, request)
          raise RetryableResponseError, "temporary HTTP #{response.code}" if retryable_status?(response)

          document = parse_document(response)
          [response, document]
        rescue *TRANSIENT_ERRORS, RetryableResponseError, JSON::ParserError
          if attempts < MAX_REQUEST_ATTEMPTS
            @sleeper.call(RETRY_BACKOFF_SECONDS.fetch(attempts - 1))
            retry
          end

          raise
        end
      end

      def retryable_status?(response)
        RETRYABLE_STATUS_CODES.include?(response.code)
      end

      def parse_document(response)
        JSON.parse(response.body)
      rescue JSON::ParserError => error
        raise JSON::ParserError, "temporary non-JSON response (HTTP #{response.code}): #{error.message}"
      end

      def perform_http_request(uri, request)
        Net::HTTP.start(
          uri.host,
          uri.port,
          use_ssl: uri.scheme == "https"
        ) do |http|
          http.open_timeout = OPEN_TIMEOUT
          http.read_timeout = READ_TIMEOUT
          http.request(request)
        end
      end
    end
end
