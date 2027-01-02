# © 2026 aiaiaiai · aiaiaiai.org
# SPDX-License-Identifier: MIT
# frozen_string_literal: true

require "net/http"
require "json"
require "uri"
require "securerandom"
require "openssl"
require_relative "namespace"

module ZeroXDA::Market::TelegramBot
  # Server-only adapter to a private, paper-only Trading Lab service.
  class TradingLabAPI
    # `code` is the stable, locale-free reason the Mini App turns into user text. The message is an
    # English fallback only: it never carries an HTTP status or an exception class, which belong to
    # the correlated runtime log.
    class Error < StandardError
      UNAVAILABLE = "trading_lab_unavailable"
      TIMEOUT = "trading_lab_timeout"

      attr_reader :code

      def initialize(message = nil, code: UNAVAILABLE)
        super(message)
        @code = code
      end
    end

    # A job endpoint answered with a named, user-meaningful state (busy or expired).
    class JobError < Error
      attr_reader :status

      def initialize(status, code)
        @status = status
        super(code, code: code)
      end
    end

    # Read-only leaderboard filters forwarded to Trading Lab, which validates their values.
    LEADER_OPTIONS = %w[sort state min_lead_days min_assets max_assets min_aum max_aum data_version page limit].freeze
    LEADER_VALUE = /\A[A-Za-z0-9_]{1,32}\z/

    def initialize(origin:, token:, logger: $stderr)
      @base = URI.parse(origin.to_s)
      raise ArgumentError, "Trading Lab origin must not include credentials or a query" if @base.userinfo || @base.query || @base.fragment
      local = %w[127.0.0.1 localhost ::1].include?(@base.hostname)
      # Private infra aliases on nilx-edge: production (1927) and development (1703).
      docker_service = { "market-trading-lab" => 1927, "market-trading-lab-development" => 1703 }[@base.hostname] == @base.port &&
                       @base.path.match?(%r{\A/?\z})
      raise ArgumentError, "Trading Lab origin must use HTTPS outside approved private hosts" unless
        @base.scheme == "https" || (@base.scheme == "http" && (local || docker_service))
      raise ArgumentError, "Trading Lab token is required" if token.to_s.strip.empty?
      @token = token.to_s
      @logger = logger
    end

    def replay(events:, options: {})
      raise ArgumentError, "events must contain at most 500 records" unless events.is_a?(Array) && events.size <= 500
      raise ArgumentError, "options must be an object" unless options.is_a?(Hash)
      body = JSON.generate(events: events, options: options)
      raise ArgumentError, "paper replay request is too large" if body.bytesize > 65_536

      uri = endpoint("/v1/paper/replays")
      request = Net::HTTP::Post.new(uri.request_uri)
      request["content-type"] = "application/json"
      request.body = body
      perform(uri, request, "replay")
    end

    # Public OKX lead trader leaderboard via Trading Lab. Paper research only: no copy or order action.
    def leaders(options: {})
      raise ArgumentError, "options must be an object" unless options.is_a?(Hash)
      options = options.transform_keys(&:to_s)
      raise ArgumentError, "unknown leaderboard option" unless (options.keys - LEADER_OPTIONS).empty?
      options.each_value { |value| raise ArgumentError, "invalid leaderboard option" unless LEADER_VALUE.match?(value.to_s) }

      uri = endpoint("/v1/leaders/okx")
      uri.query = URI.encode_www_form(options.sort) unless options.empty?
      perform(uri, Net::HTTP::Get.new(uri.request_uri), "leaderboard")
    end

    # Paper copy of one OKX lead trader's real closed positions; no copy or order action.
    # Trading Lab may read up to 3 throttled OKX pages, so this call allows a longer read,
    # still below the Mini App transport timeout (15 s).
    def copy_replay(unique_code:, options: {})
      raise ArgumentError, "unique_code is invalid" unless unique_code.is_a?(String) && unique_code.match?(/\A(?:[0-9A-Za-z]{16}|[0-9]{18})\z/)
      raise ArgumentError, "options must be an object" unless options.is_a?(Hash)
      body = JSON.generate(unique_code: unique_code, options: options)
      raise ArgumentError, "copy replay request is too large" if body.bytesize > 4096

      uri = endpoint("/v1/paper/copy-replays")
      request = Net::HTTP::Post.new(uri.request_uri)
      request["content-type"] = "application/json"
      request.body = body
      perform(uri, request, "copy replay", read_timeout: 12)
    end

    def start_copy_replay(unique_code:, options: {}, owner:)
      raise ArgumentError, "unique_code is invalid" unless unique_code.is_a?(String) && unique_code.match?(/\A(?:[0-9A-Za-z]{16}|[0-9]{18})\z/)
      raise ArgumentError, "options must be an object" unless options.is_a?(Hash)
      body = JSON.generate(unique_code: unique_code, options: options)
      raise ArgumentError, "copy replay request is too large" if body.bytesize > 4096
      uri = endpoint("/v1/paper/copy-replay-jobs")
      request = Net::HTTP::Post.new(uri.request_uri)
      request["content-type"] = "application/json"
      request["x-trading-replay-owner"] = owner_reference(owner)
      request.body = body
      perform(uri, request, "copy job submit", accepted_status: "202", job_errors: true)
    end

    def copy_replay_job(job_id:, owner:)
      raise ArgumentError, "invalid job id" unless job_id.is_a?(String) && job_id.match?(/\A[0-9a-f]{32}\z/)
      uri = endpoint("/v1/paper/copy-replay-jobs/#{job_id}")
      request = Net::HTTP::Get.new(uri.request_uri)
      request["x-trading-replay-owner"] = owner_reference(owner)
      perform(uri, request, "copy job status", job_errors: true)
    end

    WATCH_ERRORS = %w[subscription_limit watch_capacity trader_unobservable].freeze
    UNIQUE_CODE = /\A(?:[0-9A-Za-z]{16}|[0-9]{18})\z/
    WATCH_OWNER = /\A[0-9a-f]{64}\z/
    GAME_OWNERS = 500
    GAME_NEWS = 100

    # The opaque owner Trading Lab knows a subscriber by: an HMAC of the Market user id under its
    # own domain, so it cannot be linked to copy-replay jobs and reveals nobody to Trading Lab.
    def watch_owner_reference(user_id)
      raise ArgumentError, "invalid watch owner" if user_id.to_s.empty?
      OpenSSL::HMAC.hexdigest("SHA256", @token, "lead-watch-owner:v1:#{user_id}")
    end

    def focus_opening(owner:, id:)
      raise ArgumentError, "invalid opening" unless /\A[1-9]\d{0,17}\z/.match?(id.to_s)
      uri = endpoint("/v1/watch/openings/#{id}/focus")
      perform(uri, watch_request(Net::HTTP::Put, uri, owner), "focus opening", read_timeout: 15,
              named_errors: %w[position_unavailable position_watch_limit])
    end

    def add_position_watch(owner:, unique_code:, position:)
      uri = position_watch_endpoint(unique_code, position)
      perform(uri, watch_request(Net::HTTP::Put, uri, owner), "add position watch",
              named_errors: %w[position_unavailable position_watch_limit])
    end

    def remove_position_watch(owner:, unique_code:, position:)
      uri = position_watch_endpoint(unique_code, position)
      perform(uri, watch_request(Net::HTTP::Delete, uri, owner), "remove position watch",
              named_errors: %w[position_unavailable])
    rescue JobError => error
      # Trading Lab retains the watch when a separate accepted paper plan needs it.
      raise unless error.code == "position_unavailable"
    end

    def accept_opening(owner:, id:)
      raise ArgumentError, "invalid opening" unless /\A[1-9]\d{0,17}\z/.match?(id.to_s)

      uri = endpoint("/v1/watch/openings/#{id}/accept")
      perform(uri, watch_request(Net::HTTP::Put, uri, owner), "accept paper opening", read_timeout: 15,
              named_errors: %w[opening_not_found position_unavailable position_watch_limit])
    end

    def cancel_accepted_opening(owner:, id:)
      raise ArgumentError, "invalid opening" unless /\A[1-9]\d{0,17}\z/.match?(id.to_s)

      uri = endpoint("/v1/watch/openings/#{id}/accept")
      perform(uri, watch_request(Net::HTTP::Delete, uri, owner), "cancel paper opening",
              named_errors: %w[opening_not_found])
    end

    def subscription_replay(owner:, unique_code:, budget:, days:)
      uri = endpoint("/v1/watch/subscription-replay")
      request = watch_request(Net::HTTP::Post, uri, owner)
      request["content-type"] = "application/json"
      request.body = JSON.generate(unique_code: unique_code, budget: budget, days: days)
      perform(uri, request, "subscription replay")
    end

    def paper_activity(owner:)
      uri = endpoint("/v1/watch/paper-activity")
      perform(uri, watch_request(Net::HTTP::Get, uri, owner), "paper activity")
    end

    def watched_positions(owner:)
      uri = endpoint("/v1/watch/position-subscriptions")
      perform(uri, watch_request(Net::HTTP::Get, uri, owner), "watched positions")
    end

    def watch_subscriptions(owner:)
      uri = endpoint("/v1/watch/subscriptions")
      perform(uri, watch_request(Net::HTTP::Get, uri, owner), "watch subscriptions")
    end

    def recommendation_hides(owner:)
      uri = endpoint("/v1/watch/recommendation-hides")
      perform(uri, watch_request(Net::HTTP::Get, uri, owner), "recommendation hides").fetch("hidden_traders")
    end

    def hide_recommendation(owner:, unique_code:, label:)
      uri = endpoint("/v1/watch/recommendation-hides/#{watch_code!(unique_code)}")
      request = watch_request(Net::HTTP::Put, uri, owner)
      request["content-type"] = "application/json"
      request.body = JSON.generate(label: label.to_s.gsub(/[^[:print:]]/, "")[0, 64])
      perform(uri, request, "hide recommendation", named_errors: %w[recommendation_hide_limit])
    end

    def restore_recommendation(owner:, unique_code:)
      uri = endpoint("/v1/watch/recommendation-hides/#{watch_code!(unique_code)}")
      perform(uri, watch_request(Net::HTTP::Delete, uri, owner), "restore recommendation")
    end

    # Reads the trader once from OKX on Trading Lab's side, hence the longer read.
    def watch_subscribe(owner:, unique_code:, label:)
      code = watch_code!(unique_code)
      label = label.to_s.strip[0, 64]
      raise ArgumentError, "label is empty" if label.empty?
      uri = endpoint("/v1/watch/subscriptions/#{code}")
      request = watch_request(Net::HTTP::Put, uri, owner)
      request["content-type"] = "application/json"
      request.body = JSON.generate(label: label)
      perform(uri, request, "watch subscribe", read_timeout: 12, named_errors: WATCH_ERRORS)
    end

    # How a delivered opening stands now (the trader's position, its mark or close, the market and the plan
    # the person acted on); nil when the opening is not this owner's.
    def opening_status(owner:, id:)
      raise ArgumentError, "invalid opening" unless /\A[1-9]\d{0,17}\z/.match?(id.to_s)
      uri = endpoint("/v1/watch/openings/#{id}")
      perform(uri, watch_request(Net::HTTP::Get, uri, owner), "opening status", named_errors: %w[opening_not_found])
    rescue JobError => error
      raise unless error.code == "opening_not_found"

      nil
    end

    # What the person will put at risk while following traders, in USDT; nil until they set it.
    def watch_budget(owner:)
      watch_budget_snapshot(owner: owner).fetch("budget")
    end

    def watch_budget_snapshot(owner:)
      uri = endpoint("/v1/watch/budget")
      perform(uri, watch_request(Net::HTTP::Get, uri, owner), "watch budget")
    end

    # `amount` is a decimal string (10 to 1,000,000 USDT, up to two decimals); Trading Lab refuses anything else.
    def set_watch_budget(owner:, amount:)
      uri = endpoint("/v1/watch/budget")
      request = watch_request(Net::HTTP::Put, uri, owner)
      request["content-type"] = "application/json"
      request.body = JSON.generate(budget: amount.to_s)
      perform(uri, request, "watch budget").fetch("budget")
    end

    def watch_unsubscribe(owner:, unique_code:)
      uri = endpoint("/v1/watch/subscriptions/#{watch_code!(unique_code)}")
      perform(uri, watch_request(Net::HTTP::Delete, uri, owner), "watch unsubscribe")
    end

    # Pending Trader Watch news. Schema 1 is openings only; schema 2 also carries the trader's stake and
    # the quote at the signal, confirmed closes and losing streaks, each with the trader's record.
    def prism_watch_openings(limit: 10, schema: 1)
      raise ArgumentError, "limit must be 1..100" unless limit.is_a?(Integer) && (1..100).cover?(limit)
      raise ArgumentError, "schema must be 1 or 2" unless [1, 2].include?(schema)
      uri = endpoint("/v1/watch/prism-notifications")
      uri.query = URI.encode_www_form({ limit: limit }.merge(schema == 2 ? { schema: 2 } : {}))
      request = Net::HTTP::Get.new(uri.request_uri)
      request["X-Trading-Watch-Close-Version"] = "2" if schema == 2
      perform(uri, request, "watch opening preview").fetch("notifications")
    end

    # Tells Trading Lab what became of each pending opening: "sent" once Hub accepted it, or
    # "undeliverable" when it can never be delivered (the owner is gone, it expired). Leaving one
    # out keeps it pending until its delivery window closes. Returns how many were newly recorded.
    def prism_watch_acknowledge(acks)
      raise ArgumentError, "acks must be 1..100" unless acks.is_a?(Array) && (1..100).cover?(acks.size)
      uri = endpoint("/v1/watch/prism-notifications/acks")
      request = Net::HTTP::Post.new(uri.request_uri)
      request["content-type"] = "application/json"
      request.body = JSON.generate(acks: acks)
      perform(uri, request, "watch opening acknowledgement").fetch("recorded")
    end

    # How following this trader has paid a follower, from Trading Lab's own record (a verdict and the
    # numbers behind it). It reads Trading Lab's database only, so it is quick.
    def trader_scorecard(unique_code)
      uri = endpoint("/v1/watch/traders/#{watch_code!(unique_code)}/scorecard")
      perform(uri, Net::HTTP::Get.new(uri.request_uri), "trader scorecard")
    end

    TRADES_INSTRUMENT = /\A[A-Z0-9]{1,20}(?:-[A-Z0-9]{1,20}){0,3}\z/
    TRADES_PERIODS = %w[7d 30d 90d].freeze
    TRADES_CURSOR = /\A[0-9]{1,20}-[0-9]{1,24}\z/

    # One page (20) of the trader's closed trades, newest close first (trading-lab.trader-trades.v1),
    # filtered by instrument or its base, side and period; `before` is the previous page's `next_before`.
    def trader_trades(unique_code, instrument: nil, side: nil, since: nil, before: nil)
      raise ArgumentError, "invalid instrument" unless instrument.nil? || TRADES_INSTRUMENT.match?(instrument)
      raise ArgumentError, "invalid side" unless side.nil? || %w[long short].include?(side)
      raise ArgumentError, "invalid period" unless since.nil? || TRADES_PERIODS.include?(since)
      raise ArgumentError, "invalid cursor" unless before.nil? || TRADES_CURSOR.match?(before)

      uri = endpoint("/v1/watch/traders/#{watch_code!(unique_code)}/trades")
      query = { "instrument" => instrument, "side" => side, "since" => since, "before" => before }.compact
      uri.query = URI.encode_www_form(query) unless query.empty?
      perform(uri, Net::HTTP::Get.new(uri.request_uri), "trader trades")
    end

    # A trader's return over 7, 30 and 90 days and his latest position with its result; `windows: false`
    # asks for the latest position only. Trading Lab reads OKX at its own pace, so the wait is bounded.
    def trader_activity(unique_code, windows: true)
      uri = endpoint("/v1/watch/traders/#{watch_code!(unique_code)}/activity")
      uri.query = "windows=0" unless windows
      perform(uri, Net::HTTP::Get.new(uri.request_uri), "trader activity", read_timeout: 8)
    end

    # Trading Lab's paper bank: virtual money that follows the screener's choice, never a real balance.
    def paper_bank
      uri = endpoint("/v1/paper/bank")
      perform(uri, Net::HTTP::Get.new(uri.request_uri), "paper bank")
    end

    # The person's own paper game, the latest one, and what a new one can be started with.
    def game(owner:)
      uri = endpoint("/v1/game")
      perform(uri, watch_request(Net::HTTP::Get, uri, owner), "game")
    end

    # Raises JobError "game_running" when the person plays already; rules the lab does not know are an ArgumentError.
    def start_game(owner:, cash:, leverage:, stake:)
      uri = endpoint("/v1/game")
      request = watch_request(Net::HTTP::Post, uri, owner)
      request["content-type"] = "application/json"
      request.body = JSON.generate(cash: cash, leverage: leverage, stake: stake)
      perform(uri, request, "start game", named_errors: %w[game_running])
    end

    # Asks to close every bet and end the game; JobError "game_not_found" when none is running.
    def stop_game(owner:)
      uri = endpoint("/v1/game")
      perform(uri, watch_request(Net::HTTP::Delete, uri, owner), "stop game", named_errors: %w[game_not_found])
    end

    # What these people were not told yet of their games, oldest first, at most GAME_NEWS at a time. It comes
    # again until `game_news_told`.
    def game_news(owners:)
      raise ArgumentError, "owners must be 1..#{GAME_OWNERS}" unless owners.is_a?(Array) && owners.size.between?(1, GAME_OWNERS) && owners.all?(WATCH_OWNER)
      post_json("/v1/game/news", { owners: owners }, "game news").fetch("news")
    end

    def game_news_told(ids:)
      raise ArgumentError, "ids must be 1..#{GAME_NEWS}" unless ids.is_a?(Array) && ids.size.between?(1, GAME_NEWS)
      post_json("/v1/game/news/acks", { ids: ids }, "game news acknowledgement").fetch("told")
    end

    # The BTC five-minute paper experiment: accounts, the reach of luck and what the recording lost.
    def quant_board
      uri = endpoint("/v1/paper/quant")
      perform(uri, Net::HTTP::Get.new(uri.request_uri), "quant board")
    end

    # The latest screening of lead traders, the ones that passed first by rank; nil before the first.
    def screening(limit: 10)
      raise ArgumentError, "limit must be 1..100" unless limit.is_a?(Integer) && (1..100).cover?(limit)
      uri = endpoint("/v1/screen/leaders")
      uri.query = URI.encode_www_form(limit: limit)
      perform(uri, Net::HTTP::Get.new(uri.request_uri), "screening").fetch("screening")
    end

    def trader_summary(unique_code)
      uri = endpoint("/v1/watch/traders/#{watch_code!(unique_code)}/summary")
      perform(uri, Net::HTTP::Get.new(uri.request_uri), "trader summary", read_timeout: 12, named_errors: WATCH_ERRORS)
    end

    private

    def position_watch_endpoint(unique_code, position)
      raise ArgumentError, "invalid position" unless /\A[0-9]{1,24}\z/.match?(position.to_s)

      endpoint("/v1/watch/position-subscriptions/#{watch_code!(unique_code)}/#{position}")
    end

    def watch_code!(unique_code)
      raise ArgumentError, "unique_code is invalid" unless unique_code.is_a?(String) && UNIQUE_CODE.match?(unique_code)
      unique_code
    end

    def watch_request(klass, uri, owner)
      raise ArgumentError, "invalid watch owner" unless WATCH_OWNER.match?(owner.to_s)
      klass.new(uri.request_uri).tap { |request| request["x-trading-watch-owner"] = owner.to_s }
    end

    def post_json(path, document, label)
      uri = endpoint(path)
      request = Net::HTTP::Post.new(uri.request_uri)
      request["content-type"] = "application/json"
      request.body = JSON.generate(document)
      perform(uri, request, label)
    end

    def owner_reference(owner)
      raise ArgumentError, "invalid replay owner" if owner.to_s.empty?
      OpenSSL::HMAC.hexdigest("SHA256", @token, "copy-replay-owner:v1:#{owner}")
    end

    # Trading Lab 422 messages describe the caller's own filters (e.g. "limit must be between 1 and 20").
    # Pass through only short plain text; anything else falls back to a generic message.
    def safe_message(document)
      message = document.is_a?(Hash) ? document["message"] : nil
      message if message.is_a?(String) && message.match?(/\A[\w .,:;()<>=-]{1,120}\z/)
    end

    def endpoint(path)
      uri = @base.dup
      uri.path = "#{@base.path.delete_suffix("/")}#{path}"
      uri
    end

    def perform(uri, request, label, read_timeout: 8, accepted_status: "200", job_errors: false, named_errors: [])
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      correlation_id = SecureRandom.uuid
      request["authorization"] = "Bearer #{@token}"
      request["x-correlation-id"] = correlation_id
      response = Net::HTTP.start(uri.hostname, uri.port, use_ssl: uri.scheme == "https", open_timeout: 3, read_timeout: read_timeout) do |http|
        http.request(request)
      end
      document = JSON.parse(response.body)
      # Answers the caller can act on (a limit, a trader OKX does not serve) keep their code.
      if document.is_a?(Hash) && named_errors.include?(document["error"])
        raise JobError.new(response.code.to_i, document["error"])
      end
      if response.code == "422"
        report_failure("market.trading.request.rejected", "Trading Lab rejected a paper request", label,
                       started, correlation_id, severity: "warning", upstream_status: 422)
        raise ArgumentError, safe_message(document) || "invalid #{label} request"
      end
      if job_errors && document.is_a?(Hash)
        code = document["error"]
        raise JobError.new(404, code) if response.code == "404" && code == "copy_job_not_found"
        raise JobError.new(503, code) if response.code == "503" && code == "copy_jobs_busy"
      end
      unless response.code == accepted_status && document.is_a?(Hash) && document["status"] == "ok" && document["data"].is_a?(Hash)
        report_failure("market.trading.upstream.unavailable", "Trading Lab returned an unsuccessful response", label,
                       started, correlation_id, upstream_status: response.code.to_i)
        raise Error, "Trading Lab #{label} is unavailable"
      end
      document.fetch("data")
    rescue JSON::ParserError, IOError, SystemCallError, Timeout::Error, OpenSSL::SSL::SSLError => error
      report_failure("market.trading.transport.failed", "Trading Lab transport or response failed", label,
                     started, correlation_id, exception_type: error.class.name.split("::").last)
      if error.is_a?(Timeout::Error)
        raise Error.new("Trading Lab #{label} did not respond in time", code: Error::TIMEOUT)
      end
      raise Error, "Trading Lab #{label} is unavailable"
    end

    # Keep request data and credentials out of logs. Record only a fixed
    # operation name, the correlation ID and bounded diagnostic metadata.
    def report_failure(error_id, message, label, started, correlation_id, severity: "error", **details)
      elapsed_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round
      @logger&.puts(JSON.generate(
        error_id: error_id, message: message, severity: severity, correlation_id: correlation_id,
        context: { operation: label.tr(" ", "_"), elapsed_ms: elapsed_ms }.merge(details)
      ))
    rescue StandardError
      nil
    end
  end
end
