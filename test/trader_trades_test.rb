# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org
# SPDX-License-Identifier: MIT

require "minitest/autorun"
require "json"
require "stringio"
require_relative "../lib/zero_x_da/market/telegram_bot/trader_trades"
require_relative "../lib/zero_x_da/market/telegram_bot/prism_hub_client"

class TraderTradesTest < Minitest::Test
  Bot = ZeroXDA::Market::TelegramBot
  Trades = Bot::TraderTrades
  CODE = "FE701D3CB0AC0E8F"
  CHAT = 42
  # prism-hub's id pattern for this kind.
  HUB_ID = /\Atrading-lab-trader-trades-[0-9a-f]{16,64}\z/

  class FakeLab
    attr_reader :calls
    attr_accessor :pages

    def initialize(pages)
      @pages = pages
      @calls = []
    end

    def trader_trades(code, instrument:, side:, since:, before:)
      @calls << { code: code, instrument: instrument, side: side, since: since, before: before }
      @pages.fetch(before)
    end
  end

  # Hub and Porter in one: a delivery comes straight back to the bot, as Hub does, with a stand-in text.
  class FakeHub
    attr_reader :records, :deliveries, :onboarded
    attr_accessor :trades, :refuse_records

    def initialize
      @records = {}
      @deliveries = []
      @onboarded = 0
    end

    def onboard(telegram_user_id:)
      @onboarded += 1
      "personal-#{telegram_user_id}"
    end

    def ensure_bot_instance(telegram_user_id:) = true
    def bind_private_chat(workspace_id:, telegram_user_id:, chat_id:) = true

    def deliver_opening(workspace_id:, opening:, offers: [], edit_message_id: nil)
      @deliveries << { workspace_id: workspace_id, opening: opening, offers: offers, edit: edit_message_id }
      ids = opening.dig("artifact", "payload", "trades").map { |trade| trade["sub_position_id"] }
      @trades.deliver(CHAT, "page #{ids.join(',')}", offers, edit_message_id)
      true
    end

    def read_record(kind:, subject:)
      raise Bot::PrismHubClient::Unavailable, "down" if @refuse_records

      @records[[kind, subject]]
    end

    def issue_record(kind:, subject:, body:, keys:, offers:)
      @records[[kind, subject]] = { "kind" => kind, "subject" => subject, "version" => 1, "body" => body, "keys" => keys }
    end

    def supersede_record(kind:, subject:, expected:, body:)
      record = @records.fetch([kind, subject])
      raise Bot::PrismHubClient::Rejected.new("stale", code: "hub.records.stale_version") unless record["version"] == expected

      record.merge!("version" => expected + 1, "body" => body)
    end
  end

  class FakeTelegram
    attr_reader :sent, :edits

    def initialize
      @sent = []
      @edits = []
    end

    def send_message(chat_id:, text:, reply_markup: nil)
      @sent << { chat_id: chat_id, text: text, reply_markup: reply_markup }
      { "message_id" => 100 + @sent.size }
    end

    def edit_message_text(chat_id:, message_id:, text:, reply_markup: nil)
      @edits << { chat_id: chat_id, message_id: message_id, text: text, reply_markup: reply_markup }
      true
    end
  end

  def trade(id, closed)
    { "sub_position_id" => id.to_s, "instrument" => "MU-USDT-SWAP", "side" => "long",
      "stake" => { "leverage" => "20", "margin" => "40", "size" => "1", "open_price" => "793.22" },
      "close_price" => "802.23", "exchange_opened_at" => "2026-12-17T23:37:00.000Z", "exchange_closed_at" => closed,
      "held_seconds" => nil, "trader_return" => "0.011", "trader_return_levered" => "0.22", "follower_return" => "0.019",
      "follower_unmeasured_reason" => nil, "private" => "never leaves" }
  end

  def page(ids, next_before)
    { "schema_version" => "trading-lab.trader-trades.v1", "venue" => "OKX", "trader_code" => CODE,
      "filter" => { "instrument" => "MU", "side" => nil, "since" => "30d" }, "observed_at" => "2026-12-19T11:30:00.000000Z",
      "summary" => { "trades_closed" => 3, "trades_measured" => 3, "wins" => 2, "losses" => 1, "hit_rate" => "0.6667",
                     "average_return" => "0.01", "total_return" => "0.03", "trader_average_return" => "0.011" },
      "trades" => ids.map { |id| trade(id, "2026-12-1#{id}T10:00:00.000Z") }, "next_before" => next_before, "owner" => "secret" }
  end

  def setup
    @lab = FakeLab.new(nil => page([3, 2], "1797600000000000-2"), "1797600000000000-2" => page([1], nil))
    @hub = FakeHub.new
    @telegram = FakeTelegram.new
    @log = StringIO.new
    @trades = Trades.new(lab: @lab, hub: @hub, telegram: @telegram, logger: @log)
    @hub.trades = @trades
    @query = Trades.parse("#{CODE} mu 30d")
    @ref = Trades.ref(CHAT, @query)
  end

  def buttons(markup) = markup.fetch(:inline_keyboard).flatten.map { |button| [button[:text], button[:callback_data]] }

  def test_the_command_takes_a_code_then_instrument_side_and_period_in_any_order_each_once
    assert_equal Trades::Query.new(CODE, "MU", "short", "7d"), Trades.parse("#{CODE} 7d SHORT mu")
    assert_equal Trades::Query.new(CODE, "BTC-USDT-SWAP", nil, nil), Trades.parse("#{CODE} btc-usdt-swap")
    assert_equal Trades::Query.new(CODE, nil, nil, nil), Trades.parse(CODE)
    [nil, "", "MU", "#{CODE} long short", "#{CODE} 7d 30d", "#{CODE} MU BTC", "#{CODE} 1y", "#{CODE} mu!"].each do |argument|
      assert_nil Trades.parse(argument), argument.inspect
    end
  end

  def test_a_page_goes_through_hub_with_its_buttons_and_what_it_shows_is_kept_in_prism
    assert_equal 101, @trades.show(CHAT, @query, locale: "uk")

    assert_equal [{ code: CODE, instrument: "MU", side: nil, since: "30d", before: nil }], @lab.calls
    delivery = @hub.deliveries.last
    artifact = delivery.fetch(:opening).fetch("artifact")
    assert_match HUB_ID, artifact["artifact_id"]
    assert_equal ["trading.trader-trades", "2026-12-19T11:40:00Z"], [artifact["artifact_kind"], delivery.fetch(:opening)["expires_at"]]
    payload = artifact.fetch("payload")
    refute payload.key?("owner")
    refute payload["trades"].first.key?("private"), "only the fixed list of fields crosses the boundary"
    assert_equal [{ "id" => "trades_more", "ref" => @ref }, { "id" => "trades_refresh", "ref" => @ref }], delivery.fetch(:offers)
    assert_equal [["⬇️ Ще 20", "o:trades_more:#{@ref}"], ["🔄 Оновити", "o:trades_refresh:#{@ref}"]], buttons(@telegram.sent.last[:reply_markup])
    assert_equal "page 3,2", @telegram.sent.last[:text]

    record = @hub.records.fetch(["trading.trader-trades", Trades.subject(CHAT, @ref)])
    assert_equal({ "trader_code" => CODE, "filter" => { "instrument" => "MU", "side" => nil, "since" => "30d" },
                   "before" => nil, "next_before" => "1797600000000000-2", "message_id" => 101 }, record["body"])
    assert_equal [CODE], record["keys"]
    refute_includes Trades.subject(CHAT, @ref), CHAT.to_s, "the subject names no person"
  end

  def test_more_replaces_the_page_with_the_older_one_and_the_last_page_offers_only_refresh
    @trades.show(CHAT, @query, locale: "uk")
    @trades.press(CHAT, 101, "trades_more", @ref, locale: "uk")

    assert_equal "1797600000000000-2", @lab.calls.last[:before]
    assert_equal({ chat_id: CHAT, message_id: 101, text: "page 1",
                   reply_markup: { inline_keyboard: [[{ text: "🔄 Оновити", callback_data: "o:trades_refresh:#{@ref}" }]] } }, @telegram.edits.last)
    assert_equal 1, @telegram.sent.size, "the same message, not a second one"
    record = @hub.records.values.last
    assert_equal [2, "1797600000000000-2", nil], [record["version"], record.dig("body", "before"), record.dig("body", "next_before")]
    assert_raises(Trades::Gone) { @trades.press(CHAT, 101, "trades_more", @ref, locale: "uk") }

    @trades.press(CHAT, 101, "trades_refresh", @ref, locale: "uk")
    assert_nil @lab.calls.last[:before]
    assert_equal "page 3,2", @telegram.edits.last[:text]
    assert_equal 1, @hub.onboarded, "the workspace is looked up once"
  end

  def test_a_press_on_a_message_that_is_not_the_page_or_of_another_filter_is_refused
    @trades.show(CHAT, @query, locale: "en")
    assert_raises(Trades::Gone) { @trades.press(CHAT, 999, "trades_more", @ref, locale: "en") }
    assert_raises(Trades::Gone) { @trades.press(CHAT, 101, "trades_more", "12345", locale: "en") }
    assert_raises(Trades::Gone) { @trades.press(CHAT, 101, "follow", @ref, locale: "en") }
    assert_equal 1, @lab.calls.size
  end

  def test_hub_may_change_only_the_page_being_replaced_and_only_while_it_is
    refute @trades.expects_edit?(CHAT, 101)
    assert_raises(Trades::Unexpected) { @trades.deliver(CHAT, "x", [{ "id" => "trades_refresh", "ref" => @ref }], nil) }
    seen = nil
    @hub.define_singleton_method(:deliver_opening) do |workspace_id:, opening:, offers: [], edit_message_id: nil|
      seen = [trades.expects_edit?(CHAT, edit_message_id), trades.expects_edit?(CHAT, 7)]
      trades.deliver(CHAT, "again", offers, edit_message_id)
      trades.deliver(CHAT, "again", offers, edit_message_id)
    end
    @hub.records[["trading.trader-trades", Trades.subject(CHAT, @ref)]] =
      { "version" => 1, "body" => { "trader_code" => CODE, "filter" => { "instrument" => "MU", "side" => nil, "since" => "30d" },
                                    "before" => nil, "next_before" => nil, "message_id" => 55 } }
    @trades.press(CHAT, 55, "trades_refresh", @ref, locale: "en")
    assert_equal [true, false], seen
    assert_equal 1, @telegram.edits.size, "a retry of the same delivery changes nothing twice"
    refute @trades.expects_edit?(CHAT, 55)
  end

  def test_a_page_is_shown_even_when_prism_cannot_keep_it_and_the_failure_is_logged
    @hub.refuse_records = true
    assert_equal 101, @trades.show(CHAT, @query, locale: "uk")
    assert_equal "trader trades: record failed Unavailable\n", @log.string
  end

  def test_overlapping_press_is_refused_before_reading_the_cursor
    @trades.show(CHAT, @query, locale: "uk")
    hub = @hub
    original = hub.method(:supersede_record)
    trades = @trades
    ref = @ref
    rejected = nil
    hub.define_singleton_method(:supersede_record) do |**options|
      begin
        trades.press(CHAT, 101, "trades_refresh", ref, locale: "uk")
      rescue Trades::Gone => error
        rejected = error
      end
      original.call(**options)
    end
    @trades.press(CHAT, 101, "trades_more", @ref, locale: "uk")
    assert_instance_of Trades::Gone, rejected
    assert_equal 2, @lab.calls.size
  end

  def test_a_mismatched_page_is_never_delivered
    @lab.pages = { nil => page([3], nil).merge("trader_code" => "AAAAAAAAAAAAAAAA") }
    assert_raises(ArgumentError) { @trades.show(CHAT, @query, locale: "uk") }
    assert_empty @hub.deliveries
  end

  def test_a_page_that_does_not_fit_the_contract_never_reaches_hub
    @lab.pages = { nil => page([3], nil).merge("schema_version" => "trading-lab.trader-trades.v2") }
    assert_raises(ArgumentError) { @trades.show(CHAT, @query, locale: "uk") }
    @lab.pages = { nil => page((1..21).to_a, nil) }
    assert_raises(ArgumentError) { @trades.show(CHAT, @query, locale: "uk") }
    assert_empty @hub.deliveries
  end
end
