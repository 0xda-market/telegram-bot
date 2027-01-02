# frozen_string_literal: true
# © 2027 aiaiaiai · aiaiaiai.org

require_relative "test_helper"
require "zero_x_da/market/telegram_bot/bot_game"

class PaperGameTest < Minitest::Test
  Bot = ZeroXDA::Market::TelegramBot
  CHOICES = { "leverage" => [1, 2, 3], "stake" => { "0.02" => { "least_cash" => 267 }, "0.05" => { "least_cash" => 107 } }, "most_cash" => 1_000_000,
              "brakes" => { "half" => "0.07", "quarter" => "0.12", "pause" => "0.18", "stop" => "0.25" } }.freeze

  # One game, as Trading Lab keeps it.
  class Lab
    attr_reader :calls
    attr_accessor :failure, :open

    def initialize = (@calls, @open = [], 0)
    def watch_owner_reference(id) = "owner-#{id}"
    def game(owner:) = answer(:game, owner)

    def start_game(owner:, **rules)
      raise Bot::TradingLabAPI::JobError.new(409, "game_running") if @rules && !@ended
      raise ArgumentError, "cash is too small" if rules[:cash] < 100

      @rules, @ended, @stopping = rules, false, false
      answer(:start, owner, rules)
    end

    def stop_game(owner:)
      raise Bot::TradingLabAPI::JobError.new(404, "game_not_found") if @rules.nil? || @ended

      @stopping = true
      answer(:stop, owner)
    end

    def finish = @ended = true

    private

    def answer(*call)
      raise failure if failure

      @calls << call
      bank = { "start" => "1000.0", "equity" => "1000.0", "result" => "0.0", "peak" => "1000.0", "drawdown" => "0.0", "brake" => nil, "next_brake" => "0.07", "open" => open, "priced" => true }
      game = @rules && { "started_at" => "2027-01-05T10:00:00Z", "ended_at" => ("2027-01-06T10:00:00Z" if @ended), "stopping" => @stopping, "bank" => bank, "paused_until" => nil,
                         "rules" => { "cash" => "#{@rules[:cash]}.0", "leverage" => "#{@rules[:leverage]}.0", "stake" => @rules[:stake], "max_trader_leverage" => "20.0" },
                         "record" => { "closed" => 0, "wins" => 0, "result" => "0.0" }, "traders" => [], "skipped" => {}, "open" => [] }
      { "game" => game, "choices" => CHOICES }
    end
  end

  Market = Struct.new(:role, :status) do
    def authenticate_telegram(user:, chat:) = { "id" => user.fetch("id").to_s, "attributes" => { "role" => role, "status" => status || "active" } }
  end

  class Telegram
    attr_reader :calls
    attr_accessor :failure

    def initialize = @calls = []

    def send_message(**message) = record(:send, message)
    def delete_message(chat_id:, message_id:) = record(:delete, { chat_id: chat_id, message_id: message_id })

    def answer_callback_query(callback_query_id:, text: nil) = record(:answer, { text: text })

    def edit_message_text(**message)
      raise failure if failure

      record(:edit, message)
    end

    def names = @calls.map(&:first)
    def screen = words(@calls.reverse.find { |name, _| %i[send edit].include?(name) }.last)
    def answers = @calls.select { |name, _| name == :answer }.map { |_, answer| answer[:text] }

    def buttons
      _, message = @calls.reverse.find { |name, _| %i[send edit].include?(name) }
      message[:reply_markup]&.fetch(:inline_keyboard)&.flatten&.map { |button| button[:callback_data] }
    end

    private

    def words(message) = message.fetch(:text).gsub(/<[^>]+>/, "").tr("\u00a0", " ")

    def record(name, message)
      @calls << [name, message]
      { "message_id" => 50 }
    end
  end

  def setup
    @lab = Lab.new
    @market = Market.new("broker")
    @telegram = Telegram.new
    @met = []
    met = @met
    news = Object.new.tap { |courier| courier.define_singleton_method(:meet) { |*person| met << person } }
    @game = Bot::PaperGame.new(trading_lab_api: @lab, market_api: @market, telegram_api: @telegram, news: news, clock: -> { Time.utc(2027, 1, 7, 11) })
  end

  def command(text = "/play", type: "private", chat: 7) = { "message_id" => 5, "text" => text, "from" => { "id" => 7, "language_code" => "uk" }, "chat" => { "id" => chat, "type" => type } }
  def press(data, **options) = @game.press({ "id" => "c", "data" => data, "from" => { "id" => 7, "language_code" => "uk" }, "message" => command(**options).slice("message_id", "chat") })

  def test_play_shows_the_offer_and_takes_the_command_away
    @game.show(command)
    assert_includes @telegram.screen, "банк 1 000 $, на одну угоду 2 %, тобто 20 $, плече ×3."
    assert_includes @telegram.buttons, "g:s:1000:3:0.02"
    assert_equal %i[send delete], @telegram.names
    assert_equal [["owner-7", 7, "uk"]], @met
  end

  def test_the_sum_after_the_command_is_the_bank
    { "750" => "750", "1 500" => "1500", "$2,500" => "2500", "800 $" => "800", "1000.50" => "1000", "1 000,5" => "1000" }.each do |sum, cash|
      @game.show(command, sum)
      assert_includes @telegram.buttons, "g:s:#{cash}:3:0.02", sum
    end
    ["скільки завгодно", "-5", "", nil].each do |sum|
      @game.show(command, sum)
      assert_includes @telegram.buttons, "g:s:1000:3:0.02", sum.inspect
    end
    %w[5 99999999999].each do |sum|
      @game.show(command, sum)
      assert_includes @telegram.screen, "для такої ставки банк може бути від 267 $ до 1 000 000 $.", sum
      refute(@telegram.buttons.any? { |data| data.start_with?("g:s:") })
      assert(@telegram.buttons.all? { |data| Bot::StatusCards::GAME_CALLBACK.match?(data) })
    end
  end

  def test_a_game_from_the_first_choice_to_its_end
    press("g:c:300:2:0.05")
    assert_includes @telegram.screen, "банк 300 $, на одну угоду 5 %, тобто 15 $, плече ×2."
    press("g:s:300:2:0.05")
    assert_equal [:start, "owner-7", { cash: 300, leverage: 2, stake: "0.05" }], @lab.calls.last
    assert_includes @telegram.screen, "ставок ще немає"
    assert_equal %w[g:p g:x], @telegram.buttons

    press("g:x")
    assert_includes @telegram.screen, "закінчити гру? відкритих ставок немає"
    assert_equal %w[g:y g:p], @telegram.buttons
    press("g:p")
    assert_equal %w[g:p g:x], @telegram.buttons
    @lab.open = 2
    press("g:x")
    assert_includes @telegram.screen, "2 відкриті ставки"
    press("g:y")
    assert_includes @telegram.screen, "закриваю відкриті ставки"
    assert_equal %w[g:p], @telegram.buttons

    @lab.finish
    press("g:o")
    assert_includes @telegram.screen, "минула гра: 0 $ за 1 день."
    assert_includes @telegram.buttons, "g:s:300:2:0.05"
    assert_equal [*%i[edit answer] * 6, :send, :answer], @telegram.names
  end

  def test_an_old_button_shows_what_is
    press("g:y")
    assert_includes @telegram.buttons, "g:s:1000:3:0.02"
    press("g:x")
    assert_includes @telegram.buttons, "g:s:1000:3:0.02"
    press("g:s:5:3:0.02")
    assert_includes @telegram.screen, "для такої ставки банк може бути"
    press("g:s:1000:3:0.02")
    press("g:s:300:1:0.05")
    assert_equal %w[g:p g:x], @telegram.buttons
    assert_equal [[:start, "owner-7", { cash: 1000, leverage: 3, stake: "0.02" }]], @lab.calls.select { |call| call.first == :start }
    press("g:c:300:1:0.05")
    assert_equal %w[g:p g:x], @telegram.buttons
  end

  def test_the_game_is_open_to_brokers_and_administrators
    [["client", "active"], ["broker", "blocked"]].each do |role, status|
      @market.role, @market.status = role, status
      @game.show(command)
      assert_equal "гра поки відкрита для адмінів і брокерів.", @telegram.screen
      assert_nil @telegram.buttons
      press("g:s:1000:3:0.02")
      assert_equal "гра поки відкрита для адмінів і брокерів.", @telegram.answers.last
    end
    assert_empty @lab.calls
    assert_empty @met
  end

  def test_it_is_played_in_the_private_chat_only
    @game.show(command(type: "supergroup", chat: -100))
    assert_empty @telegram.calls
    press("g:s:1000:3:0.02", type: "supergroup", chat: -100)
    assert_equal [[:answer, { text: nil }]], @telegram.calls
    assert_empty @lab.calls
  end

  def test_a_silent_lab_is_said_to_be_silent
    @lab.failure = Bot::TradingLabAPI::Error.new("down")
    @game.show(command)
    assert_includes @telegram.screen, "лаба зараз не відповідає"
    assert_equal %w[g:p], @telegram.buttons
    press("g:p")
    assert_includes @telegram.answers.last, "лаба зараз не відповідає"
    assert_equal %i[send answer], @telegram.names
  end

  def test_a_screen_that_cannot_be_changed_comes_as_a_new_message
    @telegram.failure = Bot::TelegramAPI::Error.new("Bad Request: message to edit not found", status: 400)
    press("g:p")
    assert_equal %i[send answer], @telegram.names
    @telegram.failure = Bot::TelegramAPI::Error.new("Too Many Requests", status: 429)
    assert_raises(Bot::TelegramAPI::Error) { press("g:p") }
  end

  def test_the_bot_brings_the_command_the_link_and_the_buttons_here
    calls = []
    game = Object.new
    game.define_singleton_method(:show) { |message, sum| calls << [:show, message["text"], sum] }
    game.define_singleton_method(:press) { |callback| calls << [:press, callback["data"]] }
    telegram = FakeTelegramAPI.new
    bot = ->(**options) { Bot::Bot.new(market_api: FakeMarketAPI.new, telegram_api: telegram, status_message_ttl: 0, **options) }
    playing = bot.(game: game)
    ["/play", "/play 750 $", "/start play"].each { |text| playing.handle({ "message" => command(text) }) }
    playing.handle({ "callback_query" => { "id" => "c", "data" => "g:s:750:3:0.02", "from" => { "id" => 7 } } })
    assert_equal [[:show, "/play", nil], [:show, "/play 750 $", "750 $"], [:show, "/start play", nil], [:press, "g:s:750:3:0.02"]], calls

    bot.().handle({ "callback_query" => { "id" => "old", "data" => "g:p", "from" => { "id" => 7 } } })
    assert_equal [{ callback_query_id: "old", text: nil }], telegram.answered_callbacks
  end
end
