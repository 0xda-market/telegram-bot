# frozen_string_literal: true

require_relative "test_helper"
require "digest"
require "timeout"
require "zero_x_da/market/telegram_bot/bot_lead_watch"

class LeadWatchAlertsTest < Minitest::Test
  Bot = ZeroXDA::Market::TelegramBot
  CODE = "FE701D3CB0AC0E8F"

  class FakeLab
    attr_reader :acks, :calls
    attr_accessor :notes, :failure, :summary_failure

    def initialize(notes = [])
      @notes = notes
      @acks = []
      @calls = []
    end

    def watch_owner_reference(user_id) = Digest::SHA256.hexdigest("owner:#{user_id}")
    def watch_notifications(limit:) = (@calls << [:notifications, limit]) && @notes
    def watch_acknowledge(acks) = (@acks.concat(acks); acks.size)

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

    def watch_subscriptions(owner:) = { "subscriptions" => [{ "unique_code" => CODE, "label" => "Kelcrypto (mine)" }] }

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

  def opened(id, owner_ref, **overrides)
    { "id" => id.to_s, "kind" => "opened", "owner_ref" => owner_ref, "unique_code" => CODE, "label" => "Kelcrypto", "subscribed" => true,
      "payload" => {}, "side" => "long", "instrument" => "BTC-USDT-SWAP", "leverage" => "20.0", "open_price" => "61663.9", "size" => "100.0",
      "exchange_opened_at" => "2026-11-28 12:00:05+00", "detection_lag_seconds" => "20.400" }.merge(overrides.transform_keys(&:to_s))
  end

  def alerts(lab, users, telegram = FakeTelegram.new)
    [Bot::LeadWatchAlerts.new(trading_lab_api: lab, market_api: FakeMarket.new(users), telegram_api: telegram,
                              web_app_url: "https://market.example/webapp/", logger: StringIO.new), telegram]
  end

  def test_delivers_an_opening_to_a_broker_with_follow_buttons_and_acknowledges_it
    lab = FakeLab.new([opened(1, owner(1))])
    service, telegram = alerts(lab, [user(1, chat: "-100123456789")])
    assert_equal 1, service.deliver_pending
    message = telegram.sent.first
    assert_equal "1", message[:chat_id]
    assert_equal ["🔔 Kelcrypto відкрив LONG BTC-USDT-SWAP", "Плече 20× · вхід 61663.9 · обсяг 100",
                  "Відкрито на OKX о 12:00 UTC · Lab побачив через 20 с", "", "Лише інформація, не порада. Рішення за вами."],
                 message[:text].lines.map(&:chomp)
    assert_equal({ inline_keyboard: [[{ text: "Відписатися", callback_data: "wu:#{CODE}" }],
                                     [{ text: "Відкрити в Mini App", web_app: { url: "https://market.example/webapp/" } }]] }, message[:reply_markup])
    assert_equal [{ "id" => 1, "outcome" => "sent" }], lab.acks
  end

  def test_only_active_brokers_and_admins_receive_anything
    lab = FakeLab.new([opened(1, owner(1)), opened(2, owner(2)), opened(3, owner(3)), opened(4, "f" * 64)])
    service, telegram = alerts(lab, [user(1, role: "admin", language: "en"), user(2, role: "client"), user(3, status: "blocked")])
    assert_equal 1, service.deliver_pending
    assert_equal ["🔔 Kelcrypto opened LONG BTC-USDT-SWAP"], telegram.sent.map { |item| item[:text].lines.first.chomp }
    assert_equal [[1, "sent"], [2, "undeliverable"], [3, "undeliverable"], [4, "undeliverable"]], lab.acks.map { |ack| ack.values_at("id", "outcome") }
  end

  def test_a_blocked_bot_is_undeliverable_a_passing_failure_is_retried_and_an_unknown_kind_waits
    lab = FakeLab.new([opened(1, owner(1)), opened(2, owner(1), kind: "rumour")])
    service, telegram = alerts(lab, [user(1)])
    telegram.failure = Bot::TelegramAPI::Error.new("Forbidden: bot was blocked by the user")
    service.deliver_pending
    assert_equal [[1, "undeliverable"]], lab.acks.map { |ack| ack.values_at("id", "outcome") }
    lab.acks.clear
    lab.notes = [opened(5, owner(1))]
    telegram.failure = Bot::TelegramAPI::Error.new("Too Many Requests: retry after 3")
    service.deliver_pending
    assert_empty lab.acks, "a passing failure stays pending and is retried"
  end

  def test_loss_streak_and_suggestion_messages_offer_the_right_buttons
    service, = alerts(FakeLab.new, [])
    streak = opened(7, owner(1), kind: "loss_streak", payload: { "losses" => %w[-0.031 -0.012], "pnl_ratio_90d" => "1.078" })
    text, markup = service.render(streak, "uk")
    assert_equal ["⚠️ Kelcrypto: 2 збиткові угоди поспіль (−3.1%, −1.2%)", "За 90 днів: +107.8%", "Можливо, варто переглянути підписку."],
                 text.lines.first(3).map(&:chomp)
    assert_equal [["Відписатися", "wu:#{CODE}"], ["Залишити", "wk:#{CODE}"]], markup[:inline_keyboard].first.map { |item| [item[:text], item[:callback_data]] }

    payload = { "pnl_ratio_change_1d" => "0.0812", "pnl_ratio_90d" => "1.078", "win_ratio_90d" => "0.6957", "lead_days" => 416, "openings_12h" => 3 }
    suggestion = opened(8, owner(1), kind: "suggestion", subscribed: false, payload: payload)
    text, markup = service.render(suggestion, "uk")
    assert_equal ["💡 Кандидат для стеження: Kelcrypto", "За останній день +8.12% · за 90 днів +107.8% · частка прибуткових 69.57%",
                  "Веде угоди 416 днів · відкрив 3 позицій за 12 год"], text.lines.first(3).map(&:chomp)
    assert_equal [["Підписатися", "ws:#{CODE}"], ["Сховати", "wh:#{CODE}"]], markup[:inline_keyboard].first.map { |item| [item[:text], item[:callback_data]] }
    _, followed = service.render(suggestion.merge("subscribed" => true), "uk")
    assert_equal "wu:#{CODE}", followed[:inline_keyboard].first.first[:callback_data]
    assert_nil service.render(opened(9, owner(1), kind: "rumour"), "uk")
  end

  def callback(data, from: 1, language: "uk")
    { "id" => "cb-#{data}", "data" => data, "from" => { "id" => from, "language_code" => language },
      "message" => { "message_id" => 55, "chat" => { "id" => "9#{from}" }, "text" => "💡 Кандидат для стеження: Kelcrypto" } }
  end

  def test_follow_replaces_the_message_with_the_result_and_the_90_day_record
    lab = FakeLab.new([opened(1, owner(1))])
    service, telegram = alerts(lab, [user(1)])
    service.deliver_pending
    service.handle_action(callback("ws:#{CODE}"), "s", CODE)
    assert_equal [:subscribe, owner(1), CODE, "Kelcrypto"], lab.calls.last, "the label of the delivered alert is reused"
    edit = telegram.edits.last
    assert_equal ["9" + "1", 55], [edit[:chat_id], edit[:message_id]]
    assert_equal ["✅ Ви підписані на Kelcrypto", "", "Рейтинг за 90 днів: дохідність +565.11% · PnL 692347.63 USDT",
                  "Прибуткових днів 22 з 42 · частка прибуткових 52.38% · за останній день +12.76%", "",
                  "Я повідомлю, коли Kelcrypto відкриє позицію.", "Лише інформація, не порада. Рішення за вами."], edit[:text].lines.map(&:chomp)
    assert_equal "wu:#{CODE}", edit[:reply_markup][:inline_keyboard].first.first[:callback_data]
    assert_equal ["Підписано"], telegram.answers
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

  def test_the_result_still_shows_when_the_record_is_unavailable_and_keep_and_hide_work
    lab = FakeLab.new
    lab.summary_failure = Bot::TradingLabAPI::Error.new("down")
    service, telegram = alerts(lab, [user(1)])
    service.handle_action(callback("ws:#{CODE}"), "s", CODE)
    assert_includes telegram.edits.last[:text], "Рейтинг тимчасово недоступний."
    service.handle_action(callback("wk:#{CODE}"), "k", CODE)
    assert_equal ["💡 Кандидат для стеження: Kelcrypto", "wu:#{CODE}"],
                 [telegram.edits.last[:text], telegram.edits.last[:reply_markup][:inline_keyboard].first.first[:callback_data]]
    service.handle_action(callback("wh:#{CODE}"), "h", CODE)
    assert_equal ["Пропозицію приховано.", { inline_keyboard: [] }], telegram.edits.last.values_at(:text, :reply_markup)
  end

  def test_the_poller_backs_off_after_failures_and_recovers
    lab = FakeLab.new
    failures = [true, true, false]
    lab.define_singleton_method(:watch_notifications) { |limit:| failures.shift ? raise(Bot::TradingLabAPI::Error, "down") : [] }
    service, = alerts(lab, [])
    pauses = Queue.new
    thread = service.start(interval: 15, sleeper: ->(seconds) { pauses << seconds; Thread.stop if pauses.size >= 4 })
    Timeout.timeout(2) { sleep 0.01 until pauses.size >= 4 }
    thread.kill
    assert_equal [30, 60, 15, 15], Array.new(4) { pauses.pop }
  end

  def test_watch_command_offers_a_first_subscription_in_private
    lab = FakeLab.new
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
