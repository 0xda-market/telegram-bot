# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org
# SPDX-License-Identifier: MIT

require "digest"
require "time"
require_relative "namespace"
require_relative "trading_lab_api"
require_relative "trader_watch_preview"
require_relative "telegram_api"

module ZeroXDA::Market::TelegramBot
  # /trades: one page of a trader's closed trades, newest close first. Trading Lab gives the page,
  # Prism Hub has Porter render it and hands it back to this bot's delivery endpoint, and what the
  # page shows (the filter, its cursor, the message it is in) is kept as a Prism record, not here:
  # a button press reads it back from Hub. Nothing places or copies an order.
  class TraderTrades
    KIND = "trading.trader-trades"
    SCHEMA = "trading-lab.trader-trades.v1"
    MORE = "trades_more"
    REFRESH = "trades_refresh"
    OFFERS = [MORE, REFRESH].freeze
    LABELS = {
      "uk" => { MORE => "⬇️ Ще 20", REFRESH => "🔄 Оновити" },
      "en" => { MORE => "⬇️ 20 more", REFRESH => "🔄 Refresh" }
    }.freeze
    PERIODS = TradingLabAPI::TRADES_PERIODS
    SIDES = %w[long short].freeze
    PAGE = 20
    # How long Hub may still deliver a page after Trading Lab read it.
    EXPIRES_SECONDS = 600
    Query = Struct.new(:code, :instrument, :side, :since)
    # The press cannot be served: the page is not this bot's, or what it showed is gone from Prism.
    Gone = Class.new(StandardError)
    # Hub delivered a page this bot is not waiting for.
    Unexpected = Class.new(StandardError)

    T = TraderWatchPreview
    FILTER = { "instrument" => :nullable, "side" => :nullable, "since" => :nullable }.freeze
    SUMMARY = { "trades_closed" => :integer, "trades_measured" => :integer, "wins" => :integer, "losses" => :integer,
                "hit_rate" => :nullable, "average_return" => :nullable, "total_return" => :nullable,
                "trader_average_return" => :nullable }.freeze
    TRADE = { "sub_position_id" => :string, "instrument" => :nullable, "side" => :nullable, "stake" => T::STAKE,
              "close_price" => :nullable, "exchange_opened_at" => :nullable, "exchange_closed_at" => :string,
              "held_seconds" => :nullable, "trader_return" => :nullable, "trader_return_levered" => :nullable,
              "follower_return" => :nullable, "follower_unmeasured_reason" => :nullable }.freeze
    PAGE_SHAPE = { "schema_version" => :string, "venue" => :string, "trader_code" => :string, "filter" => FILTER,
                   "observed_at" => :string, "summary" => SUMMARY, "next_before" => :nullable }.freeze

    # "<code> [MU] [long|short] [7d|30d|90d]" in any order after the code, each at most once; nil otherwise.
    def self.parse(argument)
      words = argument.to_s.split
      code = words.shift
      return nil unless TradingLabAPI::UNIQUE_CODE.match?(code.to_s)

      words.each_with_object(Query.new(code)) do |word, query|
        lower = word.downcase
        field, value = if SIDES.include?(lower) then [:side, lower]
                       elsif PERIODS.include?(lower) then [:since, lower]
                       # 1y or 14d is a period this command does not have, not an asset.
                       elsif lower.match?(/\A\d+[a-z]\z/) then nil
                       elsif TradingLabAPI::TRADES_INSTRUMENT.match?(word.upcase) then [:instrument, word.upcase]
                       end
        return nil if field.nil? || query[field]

        query[field] = value
      end
    end

    # The number a button carries back (Telegram allows 64 bytes of callback data): the same for the
    # same person and filter, so a repeated /trades continues the same record.
    def self.ref(chat_id, query)
      Integer(Digest::SHA256.hexdigest([chat_id, *query.to_a].join("|"))[0, 14], 16).to_s
    end

    # The record's subject names no person: it is a digest of the chat and the button's number.
    def self.subject(chat_id, ref)
      "tt-#{Digest::SHA256.hexdigest("telegram:#{chat_id}:#{ref}")[0, 40]}"
    end

    def initialize(lab:, hub:, telegram:, logger: $stdout)
      @lab = lab
      @hub = hub
      @telegram = telegram
      @logger = logger
      @workspaces = {}
      @pending = {}
      @busy = {}
      @lock = Mutex.new
    end

    # Sends (or, with `edit`, replaces) the page in the person's private chat, whose id is their Telegram id.
    def show(chat_id, query, locale:, before: nil, edit: nil)
      ref = self.class.ref(chat_id, query)
      with_page(chat_id, ref) { show_page(chat_id, query, locale: locale, before: before, edit: edit) }
    end

    def show_page(chat_id, query, locale:, before:, edit:)
      ref = self.class.ref(chat_id, query)
      page = @lab.trader_trades(query.code, instrument: query.instrument, side: query.side, since: query.since, before: before)
      expected_filter = { "instrument" => query.instrument, "side" => query.side, "since" => query.since }
      raise ArgumentError, "Trading Lab trades query mismatch" unless page["trader_code"] == query.code && page["filter"] == expected_filter

      artifact = artifact(chat_id, ref, page, before)
      offers = [(page["next_before"] && { "id" => MORE, "ref" => ref }), { "id" => REFRESH, "ref" => ref }].compact
      workspace = workspace_for(chat_id)
      message_id = pending(chat_id, ref, edit, locale) do
        extra = edit ? { edit_message_id: edit } : {}
        @hub.deliver_opening(workspace_id: workspace, opening: artifact, offers: offers, **extra)
      end
      raise PrismHubClient::Unavailable, "Hub sent the page nowhere" unless message_id

      remember(chat_id, ref, query, before, page["next_before"], message_id)
      message_id
    end

    # A press on a page: the next older page in place, or the newest one again.
    def press(chat_id, message_id, offer, ref, locale:)
      raise Gone, "unknown offer" unless OFFERS.include?(offer)

      with_page(chat_id, ref) { press_page(chat_id, message_id, offer, ref, locale: locale) }
    end

    def press_page(chat_id, message_id, offer, ref, locale:)
      record = @hub.read_record(kind: KIND, subject: self.class.subject(chat_id, ref))
      body = record&.fetch("body")
      raise Gone, "no such page" unless body && body["message_id"] == message_id

      filter = body.fetch("filter")
      query = Query.new(body.fetch("trader_code"), filter["instrument"], filter["side"], filter["since"])
      raise Gone, "the page is not this filter's" unless self.class.ref(chat_id, query) == ref

      before = offer == MORE ? body["next_before"] : nil
      raise Gone, "no older trades" if offer == MORE && before.nil?

      show_page(chat_id, query, locale: locale, before: before, edit: message_id)
    end

    # PrismDeliveryEndpoint: whether these offers are a page's buttons.
    def draws?(offers)
      !offers.empty? && offers.all? { |offer| OFFERS.include?(offer["id"]) }
    end

    # PrismDeliveryEndpoint: only the page this bot is replacing right now may be changed.
    def expects_edit?(chat_id, message_id)
      @lock.synchronize { @pending.any? { |(chat, _), slot| chat == chat_id && slot[:edit] == message_id } }
    end

    # PrismDeliveryEndpoint: Porter's page arrives while #show waits for Hub. A retry returns the same message.
    def deliver(chat_id, text, offers, edit)
      key = [chat_id, offers.first.fetch("ref")]
      slot = @lock.synchronize { @pending[key] }
      raise Unexpected, "No page is being shown here" unless slot && slot[:edit] == edit && offers.all? { |offer| offer["ref"] == key.last }
      return slot[:message_id] if slot[:message_id]

      markup = keyboard(slot.fetch(:locale), offers)
      sent = edit ? replace(chat_id, edit, text, markup) : @telegram.send_message(chat_id: chat_id, text: text, reply_markup: markup).fetch("message_id")
      @lock.synchronize { slot[:message_id] = sent }
    end

    private

    private :show_page, :press_page

    # Reserve the filter before reading Prism and hold it until the new record is saved.
    def with_page(chat_id, ref)
      key = [chat_id, ref]
      @lock.synchronize do
        raise Gone, "a page is already on its way" if @busy.key?(key)

        @busy[key] = true
      end
      begin
        yield
      ensure
        @lock.synchronize { @busy.delete(key) }
      end
    end

    def replace(chat_id, message_id, text, markup)
      @telegram.edit_message_text(chat_id: chat_id, message_id: message_id, text: text, reply_markup: markup)
      message_id
    rescue TelegramAPI::Error => error
      raise unless error.message.match?(/message is not modified/i)

      message_id
    end

    def keyboard(locale, offers)
      labels = LABELS.fetch(locale) { LABELS.fetch("en") }
      { inline_keyboard: [offers.map { |offer| { text: labels.fetch(offer["id"]), callback_data: "o:#{offer["id"]}:#{offer["ref"]}" } }] }
    end

    # One page at a time per person and filter: a second press while one is on its way is refused.
    def pending(chat_id, ref, edit, locale)
      key = [chat_id, ref]
      @lock.synchronize do
        raise Gone, "a page is already on its way" if @pending.key?(key)

        @pending[key] = { edit: edit, locale: locale, message_id: nil }
      end
      begin
        yield
        @lock.synchronize { @pending.fetch(key)[:message_id] }
      ensure
        @lock.synchronize { @pending.delete(key) }
      end
    end

    # What the page showed goes to Prism: issued the first time, a new version after that. A failure is
    # logged; the page stays, only its buttons will not find it.
    def remember(chat_id, ref, query, before, next_before, message_id)
      subject = self.class.subject(chat_id, ref)
      body = { "trader_code" => query.code, "filter" => { "instrument" => query.instrument, "side" => query.side, "since" => query.since },
               "before" => before, "next_before" => next_before, "message_id" => message_id }
      2.times do
        found = @hub.read_record(kind: KIND, subject: subject)
        return @hub.issue_record(kind: KIND, subject: subject, body: body, keys: [query.code], offers: []) unless found

        return @hub.supersede_record(kind: KIND, subject: subject, expected: found.fetch("version"), body: body)
      rescue PrismHubClient::Rejected => error
        raise unless error.code == "hub.records.stale_version"
      end
    rescue PrismHubClient::Unauthorized
      raise
    rescue PrismHubClient::Error => error
      @logger&.puts("trader trades: record failed #{error.class.name.split('::').last}#{" #{error.code}" if error.respond_to?(:code) && error.code}")
    end

    # The page as it may cross the Market boundary: rebuilt from a fixed list of fields at every level.
    def artifact(chat_id, ref, page, before)
      payload = T.rebuild(page, PAGE_SHAPE)
      trades = page["trades"]
      raise ArgumentError, "invalid Trading Lab trades" unless payload["schema_version"] == SCHEMA && trades.is_a?(Array) && trades.size <= PAGE

      payload["trades"] = trades.map { |trade| T.rebuild(trade, TRADE) }
      observed = Time.iso8601(payload.fetch("observed_at")).utc
      digest = Digest::SHA256.hexdigest([self.class.subject(chat_id, ref), before, payload["observed_at"]].join("|"))[0, 32]
      { "expires_at" => (observed + EXPIRES_SECONDS).iso8601,
        "artifact" => { "artifact_id" => "trading-lab-trader-trades-#{digest}", "artifact_kind" => KIND, "payload" => payload } }
    end

    # The person's personal workspace in Hub, bound to their private chat; the steps are idempotent.
    def workspace_for(chat_id)
      @lock.synchronize { @workspaces[chat_id] } || begin
        workspace = @hub.onboard(telegram_user_id: chat_id)
        @hub.ensure_bot_instance(telegram_user_id: chat_id)
        @hub.bind_private_chat(workspace_id: workspace, telegram_user_id: chat_id, chat_id: chat_id)
        @lock.synchronize { @workspaces[chat_id] = workspace }
      end
    end
  end
end
