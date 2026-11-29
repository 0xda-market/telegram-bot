# frozen_string_literal: true

require_relative "test_helper"
require "digest"
require "zero_x_da/market/telegram_bot/bot_lead_watch"

class LeadWatchAlertsTest < Minitest::Test
  Bot = ZeroXDA::Market::TelegramBot
  CODE = "FE701D3CB0AC0E8F"

  class FakeLab
    attr_reader :calls
    attr_accessor :failure, :summary_failure, :followed

    def initialize
      @calls = []
    end

    def watch_owner_reference(user_id) = Digest::SHA256.hexdigest("owner:#{user_id}")

    def watch_subscribe(owner:, unique_code:, label:)
      raise @failure if @failure
      @calls << [:subscribe, owner, unique_code, label]
      { "unique_code" => unique_code }
    end

    def watch_unsubscribe(owner:, unique_code:)
      raise @failure if @failure
      @calls << [:unsubscribe, owner, unique_code]
      { "removed" => true }
    end

    def watch_subscriptions(owner:)
      { "subscriptions" => (@followed || [CODE]).map { |code| { "unique_code" => code, "label" => "Kelcrypto (mine)" } } }
    end

    def trader_summary(unique_code)
      raise @summary_failure if @summary_failure
      { "unique_code" => unique_code, "pnl_90d" => "692347.6287", "pnl_ratio_90d" => "5.6511", "pnl_ratio_change_1d" => "0.1276",
        "win_ratio_90d" => "0.5238", "profit_days_90d" => 22, "loss_days_90d" => 20 }
    end
  end

  class FakeMarket
    def initialize(users) = @users = users
    def active_users = @users
    def authenticate_telegram(user:, chat:) = @users.find { |item| item.dig("attributes", "telegram_user_id") == user.fetch("id").to_s }
  end

  class FakeTelegram
    attr_reader :sent, :edits, :answers
    attr_accessor :failure

    def initialize
      @sent = []
      @edits = []
      @answers = []
    end

    def send_message(chat_id:, text:, reply_markup: nil, parse_mode: nil)
      raise @failure if @failure
      @sent << { chat_id: chat_id, text: text, reply_markup: reply_markup }
    end

    def edit_message_text(chat_id:, message_id:, text:, reply_markup: nil, parse_mode: nil)
      @edits << { chat_id: chat_id, message_id: message_id, text: text, reply_markup: reply_markup }
    end

    def answer_callback_query(callback_query_id:, text: nil) = @answers << text
  end

  def user(id, role: "broker", status: "active", chat: "9#{id}", language: "uk")
    { "id" => "user-#{id}", "attributes" => { "role" => role, "status" => status, "telegram_user_id" => id.to_s,
                                               "telegram_chat_id" => chat, "language_code" => language } }
  end

  def owner(id) = Digest::SHA256.hexdigest("owner:user-#{id}")

  def alerts(lab, users, telegram = FakeTelegram.new)
    [Bot::LeadWatchAlerts.new(trading_lab_api: lab, market_api: FakeMarket.new(users), telegram_api: telegram,
                              web_app_url: "https://market.example/webapp/"), telegram]
  end

  def callback(data, from: 1, language: "uk")
    { "id" => "cb-#{data}", "data" => data, "from" => { "id" => from, "language_code" => language },
      "message" => { "message_id" => 55, "chat" => { "id" => from, "type" => "private" } } }
  end

  def test_follow_replaces_the_message_with_the_result_and_the_90_day_record
    lab = FakeLab.new
    service, telegram = alerts(lab, [user(1)])
    lab.define_singleton_method(:leaders) { |options:| { "traders" => [{ "unique_code" => CODE, "nickname" => "Public nickname" }] } }
    service.show_watch_menu({ "chat" => { "id" => 1, "type" => "private" }, "from" => { "id" => 1 } })
    service.handle_action(callback("ws:#{CODE}"), "s", CODE)
    assert_equal [:subscribe, owner(1), CODE, "Kelcrypto (mine)"], lab.calls.last, "the owner label takes precedence"
    edit = telegram.edits.last
    assert_equal [1, 55], [edit[:chat_id], edit[:message_id]]
    assert_equal ["✅ Ви підписані на Kelcrypto (mine)", "", "Рейтинг за 90 днів: дохідність +565.11% · PnL 692347.63 USDT",
                  "Прибуткових днів 22 з 42 · частка прибуткових 52.38% · за останній день +12.76%", "",
                  "Підписку збережено.", "Лише інформація, не порада. Рішення за вами."], edit[:text].lines.map(&:chomp)
    assert_equal "wu:#{CODE}", edit[:reply_markup][:inline_keyboard].first.first[:callback_data]
    assert_equal ["Підписано"], telegram.answers
  end

  def test_the_menu_offers_to_unfollow_a_trader_the_broker_already_follows
    lab = FakeLab.new
    other = "ABCDEF0123456789"
    service, telegram = alerts(lab, [user(1)])
    lab.define_singleton_method(:leaders) { |options:| { "traders" => [{ "unique_code" => CODE, "nickname" => "Kelcrypto" }, { "unique_code" => other, "nickname" => "Other" }] } }
    service.show_watch_menu({ "chat" => { "id" => 1, "type" => "private" }, "from" => { "id" => 1, "language_code" => "uk" } })

    buttons = telegram.sent.last[:reply_markup][:inline_keyboard].flatten
    assert_equal ["✅ Ви слідкуєте · Kelcrypto · Відписатися", "Підписатися · Other"], buttons.map { |button| button[:text] }
    assert_equal ["wu:#{CODE}", "ws:#{other}"], buttons.map { |button| button[:callback_data] }
  end

  def test_the_menu_says_unavailable_when_the_subscriptions_cannot_be_read
    lab = FakeLab.new
    lab.define_singleton_method(:leaders) { |options:| { "traders" => [{ "unique_code" => CODE, "nickname" => "Kelcrypto" }] } }
    lab.define_singleton_method(:watch_subscriptions) { |owner:| raise Bot::TradingLabAPI::Error, "down" }
    service, telegram = alerts(lab, [user(1)])
    service.show_watch_menu({ "chat" => { "id" => 1, "type" => "private" }, "from" => { "id" => 1, "language_code" => "uk" } })

    assert_equal "Trading Lab тимчасово недоступний. Спробуйте за хвилину.", telegram.sent.last[:text]
    assert_nil telegram.sent.last[:reply_markup], "no Follow buttons that could be wrong about who is followed"
  end

  def test_unfollow_replaces_the_message_and_offers_follow_again
    lab = FakeLab.new
    service, telegram = alerts(lab, [user(1, language: "en")])
    service.handle_action(callback("wu:#{CODE}", language: "en"), "u", CODE)
    assert_equal [:unsubscribe, owner(1), CODE], lab.calls.last
    edit = telegram.edits.last
    assert_equal "🔕 You no longer follow Kelcrypto (mine)", edit[:text].lines.first.chomp, "falls back to the owner's own label"
    assert_includes edit[:text], "90-day record: return +565.11% · PnL 692347.63 USDT"
    assert_equal [[{ text: "Follow", callback_data: "ws:#{CODE}" }]], edit[:reply_markup][:inline_keyboard]
    assert_equal ["Unfollowed"], telegram.answers
  end

  def test_buttons_are_refused_to_non_brokers_and_failures_are_explained
    lab = FakeLab.new
    service, telegram = alerts(lab, [user(1, role: "client"), user(2)])
    service.handle_action(callback("ws:#{CODE}"), "s", CODE)
    assert_equal ["Стеження за трейдерами доступне брокерам."], telegram.answers
    assert_empty lab.calls

    lab.failure = Bot::TradingLabAPI::JobError.new(422, "trader_unobservable")
    service.handle_action(callback("ws:#{CODE}", from: 2), "s", CODE)
    lab.failure = Bot::TradingLabAPI::JobError.new(409, "subscription_limit")
    service.handle_action(callback("ws:#{CODE}", from: 2), "s", CODE)
    lab.failure = Bot::TradingLabAPI::Error.new("Trading Lab watch subscribe is unavailable")
    service.handle_action(callback("ws:#{CODE}", from: 2), "s", CODE)
    assert_equal ["OKX не віддає позиції цього трейдера.", "Досягнуто ліміту підписок (20).", "Trading Lab тимчасово недоступний. Спробуйте за хвилину."],
                 telegram.answers.drop(1)
    assert_empty telegram.edits, "a failed action leaves the message as it was"
  end

  def test_follow_does_not_mutate_subscriptions_outside_the_owners_private_chat
    lab = FakeLab.new
    service, telegram = alerts(lab, [user(1)])
    press = callback("ws:#{CODE}")
    press["message"]["chat"] = { "id" => -100, "type" => "group" }

    service.handle_action(press, "s", CODE)

    assert_empty lab.calls
    assert_empty telegram.edits
    assert_equal [nil], telegram.answers
  end

  def test_watch_command_offers_a_first_subscription_in_private
    lab = FakeLab.new
    lab.followed = []
    lab.define_singleton_method(:leaders) { |options:| { "traders" => [{ "unique_code" => CODE, "nickname" => "Kelcrypto" }] } }
    service, telegram = alerts(lab, [user(1), user(2, role: "client")])
    bot = Bot::Bot.new(market_api: FakeMarket.new([]), telegram_api: telegram, lead_watch: service)
    message = { "text" => "/watch", "from" => { "id" => 1, "language_code" => "uk" }, "chat" => { "id" => 1, "type" => "private" } }
    bot.handle("message" => message)
    assert_equal({ text: "Підписатися · Kelcrypto", callback_data: "ws:#{CODE}" }, telegram.sent.last[:reply_markup][:inline_keyboard].first.first)
    bot.handle("message" => message.merge("chat" => { "id" => -100, "type" => "group" }))
    assert_equal 1, telegram.sent.size
    bot.handle("message" => message.merge("from" => { "id" => 2 }, "chat" => { "id" => 2, "type" => "private" }))
    assert_nil telegram.sent.last[:reply_markup]
  end

  def test_the_bot_hands_lead_watch_buttons_to_alerts_and_ignores_them_without
    calls = []
    watch = Object.new
    watch.define_singleton_method(:handle_action) { |callback, action, code| calls << [callback["data"], action, code] }
    telegram = FakeTelegram.new
    bot = Bot::Bot.new(market_api: FakeMarket.new([]), telegram_api: telegram, lead_watch: watch)
    bot.handle("callback_query" => callback("ws:#{CODE}"))
    assert_equal [["ws:#{CODE}", "s", CODE]], calls
    plain = Bot::Bot.new(market_api: FakeMarket.new([]), telegram_api: telegram)
    plain.handle("callback_query" => callback("ws:#{CODE}"))
    assert_equal [nil], telegram.answers, "without alerts configured the press is only acknowledged"
    bot.handle("callback_query" => callback("ws:../x"))
    assert_equal 1, calls.size, "a malformed code never reaches Trading Lab"
  end
end
