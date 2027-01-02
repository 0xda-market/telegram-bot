# frozen_string_literal: true
# © 2027 aiaiaiai · aiaiaiai.org

require_relative "test_helper"
require "tmpdir"
require "zero_x_da/market/telegram_bot/game_news"

class GameNewsTest < Minitest::Test
  Bot = ZeroXDA::Market::TelegramBot
  NOW = Time.utc(2027, 1, 4, 12)

  # Keeps news until it is told, as Trading Lab does.
  class Lab
    attr_reader :news, :asked
    attr_accessor :down

    def initialize = (@news, @asked = [], [])
    def watch_owner_reference(id) = "owner-#{id}"

    def game_news(owners:)
      raise Bot::TradingLabAPI::Error, "down" if down == true

      @asked << owners
      @news.select { |item| owners.include?(item["owner"]) }.first(100)
    end

    def game_news_told(ids:)
      raise Bot::TradingLabAPI::Error, "down" if down == :acks
      raise ArgumentError, "too many" if ids.size > 100

      @news.reject! { |item| ids.include?(item["id"]) }
      ids.size
    end
  end

  Market = Struct.new(:users, :reads) do
    def active_users
      self.reads = reads.to_i + 1
      users.is_a?(Exception) ? raise(users) : users
    end
  end

  class Telegram
    attr_reader :sent, :refusals

    def initialize = (@sent, @refusals = [], {})

    def send_message(**message)
      refusal = @refusals[message[:chat_id]]
      raise refusal if refusal

      @sent << message
      { "message_id" => 100 + @sent.size }
    end

    # Whom, the first words, and whether it rang.
    def told = @sent.map { |message| [message[:chat_id], message[:text].gsub(/<[^>]+>/, "").lines.first.strip.tr("\u00a0", " "), message[:disable_notification] ? "silent" : "rings"] }
  end

  def setup
    @lab = Lab.new
    @market = Market.new([user(1), user(2, language: "en")])
    @telegram = Telegram.new
    @now = NOW
    @pauses = []
    @courier = courier
  end

  def courier(directory: nil)
    Bot::GameNews.new(trading_lab_api: @lab, market_api: @market, telegram_api: @telegram, directory: directory, clock: -> { @now }, pause: ->(seconds) { @pauses << seconds })
  end

  def user(id, role: "broker", status: "active", language: "uk")
    { "id" => id.to_s, "attributes" => { "role" => role, "status" => status, "telegram_user_id" => id.to_s, "language_code" => language } }
  end

  def happened(kind, position = nil, person: 1, coin: "SOL", left_by: "trader")
    bank = { "start" => "1000.0", "equity" => "1001.94", "result" => "1.94", "peak" => "1001.94", "drawdown" => "0.0", "brake" => "half", "next_brake" => "0.07", "open" => 0, "priced" => true }
    record = { "closed" => 7, "wins" => 4, "result" => "1.94", "in_a_row" => 1 }
    facts = { "leverage" => "3.0", "bank" => bank, "entry_gap" => nil, "left_by" => left_by, "was" => nil, "funding_known" => true, "new_high" => false, "record" => record.merge("trader" => record),
              "position" => { "instrument" => "#{coin}-USDT-SWAP", "side" => "long", "stake" => "20.0", "cut" => nil, "entry_price" => "100", "exit_price" => "103", "entered_at" => NOW.iso8601, "held_seconds" => 60 },
              "trader" => { "code" => "FE701D3CB0AC0E8F", "name" => "Kel" }, "outcome" => { "result" => "1.94", "on_stake" => "0.097", "cause" => "price", "liquidated" => false, "moved" => "0.03", "parts" => { "price" => "2.0", "fees" => "-0.06" } } }
    facts = facts.slice("leverage", "bank", "was") if position.nil?
    @lab.news << { "id" => (@id = @id.to_i + 1).to_s, "owner" => "owner-#{person}", "kind" => kind, "position" => position, "facts" => facts }
  end

  def refusal(status, message = "no") = Bot::TelegramAPI::Error.new(message, status: status)

  def test_openings_come_silently_as_one_list_and_results_ring_once
    happened("opened", "1")
    happened("opened", "2", coin: "ETH")
    happened("closed", "9", coin: "BTC")
    happened("brake")
    @courier.tick
    assert_equal [[1, "нові ставки: 2", "silent"], [1, "✅ BTC: +1,94 $", "rings"], [1, "🟡 гальмо: ставки вдвічі менші", "silent"]], @telegram.told
    assert_equal [Bot::GameNews::PACE] * 3, @pauses
    assert_empty @lab.news
    assert_equal ["HTML", { is_disabled: true }], @telegram.sent.last.values_at(:parse_mode, :link_preview_options)
    assert_equal %w[wv:FE701D3CB0AC0E8F g:o], @telegram.sent[1].dig(:reply_markup, :inline_keyboard, 0).map { |button| button[:callback_data] }

    @courier.tick
    assert_equal 3, @telegram.sent.size
  end

  def test_everybody_is_told_in_turn_and_in_their_own_language
    happened("closed", "1")
    happened("closed", "2")
    happened("closed", "3", person: 2)
    @courier.tick
    assert_equal [[1, "✅ SOL: +1,94 $", "rings"], [2, "✅ SOL: +$1.94", "rings"], [1, "✅ SOL: +1,94 $", "silent"]], @telegram.told
    assert_equal 2, @pauses.size
  end

  def test_a_result_answers_the_message_of_its_opening_even_after_a_restart
    Dir.mktmpdir do |directory|
      folder = File.join(directory, "game")
      happened("opened", "1")
      happened("opened", "2")
      courier(directory: folder).tick
      assert_equal 0o700, File.stat(folder).mode & 0o777
      restarted = courier(directory: folder)
      happened("closed", "2")
      happened("closed", "3")
      restarted.tick
      assert_equal [nil, { message_id: 101, allow_sending_without_reply: true }, nil], @telegram.sent.map { |message| message[:reply_parameters] }
      happened("closed", "2")
      restarted.tick
      assert_nil @telegram.sent.last[:reply_parameters], "an answered opening is not kept"
    end
  end

  def test_what_is_over_already_is_told_by_what_ended_it
    happened("opened", "1")
    happened("closed", "1")
    happened("opened", "2")
    happened("closed", "2", left_by: "player")
    happened("closed", "3", left_by: "player")
    happened("brake")
    @courier.tick
    assert_equal ["✅ SOL: +1,94 $", "🟡 гальмо: ставки вдвічі менші"], @telegram.told.map { |_, words, _| words }
    assert_empty @lab.news
  end

  def test_a_busy_telegram_delays_one_persons_news_and_nobody_elses
    happened("opened", "1")
    happened("closed", "9")
    happened("closed", "8", person: 2)
    @telegram.refusals[1] = refusal(429)
    capture_io { @courier.tick }
    assert_equal [2], @telegram.told.map(&:first)
    assert_equal 2, @lab.news.size

    @telegram.refusals.clear
    @courier.tick
    assert_equal [[1, "🟢 SOL: 20 $ на зростання, ×3", "silent"], [1, "✅ SOL: +1,94 $", "rings"]], @telegram.told.last(2)
    assert_empty @lab.news
  end

  def test_a_closed_chat_is_not_tried_again
    happened("closed", "1")
    @telegram.refusals[1] = refusal(403, "Forbidden: bot was blocked by the user")
    assert_output(nil, /paper game message failed/) { @courier.tick }
    assert_empty @lab.news
  end

  def test_news_is_told_once_although_the_lab_did_not_hear_it
    happened("closed", "1")
    @lab.down = :acks
    assert_raises(Bot::TradingLabAPI::Error) { @courier.tick }
    assert_raises(Bot::TradingLabAPI::Error) { @courier.tick }
    assert_equal 1, @telegram.sent.size
    @lab.down = nil
    @courier.tick
    assert_equal [1, 0], [@telegram.sent.size, @lab.news.size]
  end

  def test_news_without_words_does_not_hold_back_the_rest
    happened("rebalanced", "1")
    happened("closed", "2")
    @lab.news.last["facts"].delete("outcome")
    happened("brake")
    assert_output(nil, /left out \(ArgumentError\).*left out \(NoMethodError\)/m) { @courier.tick }
    assert_equal ["🟡 гальмо: ставки вдвічі менші"], @telegram.told.map { |_, words, _| words }
    assert_empty @lab.news
  end

  def test_a_long_list_is_read_to_its_end_and_a_busy_chat_does_not_block_it
    120.times { |index| happened("closed", index.to_s) }
    happened("closed", "200", person: 2)
    @telegram.refusals[1] = refusal(502)
    capture_io { @courier.tick }
    assert_equal [2], @telegram.told.map(&:first)
    assert_equal [%w[owner-1 owner-2], %w[owner-2]], @lab.asked

    @telegram.refusals.clear
    @courier.tick
    assert_equal [121, 0], [@telegram.sent.size, @lab.news.size]
  end

  def test_only_people_the_game_is_open_to_are_asked_about
    @market.users = [user(1), user(2, role: "admin"), user(3, role: "client"), user(4, status: "blocked"), user(5).tap { |user| user["attributes"]["telegram_user_id"] = nil }]
    @courier.tick
    assert_equal [%w[owner-1 owner-2]], @lab.asked
  end

  def test_people_are_read_again_every_five_minutes_and_whoever_opens_the_game_is_known_at_once
    @market.users = []
    @courier.tick
    assert_empty @lab.asked
    @courier.meet("owner-7", 7, "ru")
    happened("closed", "1", person: 7)
    @courier.tick
    assert_equal [[7, "✅ SOL: +1,94 $", "rings"]], @telegram.told
    assert_equal 1, @market.reads

    @market.users = Bot::MarketAPI::Error.new("down")
    @now += 301
    capture_io { @courier.tick }
    assert_equal %w[owner-7], @lab.asked.last, "without the list the known people stay"
    @market.users = [user(1)]
    @courier.tick
    assert_equal [%w[owner-1], 3], [@lab.asked.last, @market.reads]
  end

  def test_the_thread_asks_a_silent_lab_less_often
    waits = []
    @lab.down = true
    @courier.define_singleton_method(:sleep) { |seconds| waits << seconds and (throw(:enough) if waits.size == 7) }
    thread = Thread.stub(:new, ->(&work) { catch(:enough) { work.call } }) { capture_io { @courier.start } }
    assert thread
    assert_equal [15, 30, 60, 120, 240, 300, 300], waits
  end
end
