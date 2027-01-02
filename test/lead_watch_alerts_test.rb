# frozen_string_literal: true

require_relative "test_helper"
require "cgi"
require "digest"
require "tmpdir"
require "pstore"
require "zero_x_da/market/telegram_bot/bot_lead_watch"
require "zero_x_da/market/telegram_bot/okx_demo"

class LeadWatchAlertsTest < Minitest::Test
  Bot = ZeroXDA::Market::TelegramBot
  CODE = "FE701D3CB0AC0E8F"

  class FakeLab
    attr_reader :calls, :scorecard_reads, :bank_reads
    attr_accessor :failure, :summary_failure, :followed, :scorecards, :scorecard_failure

    def initialize
      @calls = []
      @scorecards = {}
      @scorecard_reads = []
      @bank_reads = 0
    end

    # What Trading Lab says of a follower's record; by default a trader with too few trades.
    attr_accessor :activities, :activity_failure

    def trader_activity(unique_code, windows: true)
      raise @activity_failure if @activity_failure
      (@activity_calls ||= []) << [unique_code, windows]
      data = (@activities || {}).fetch(unique_code) { { "unique_code" => unique_code, "last_position" => nil, "windows" => windows ? {} : nil, "unavailable" => {} } }
      windows ? data : data.merge("windows" => nil)
    end

    def activity_calls = @activity_calls || []

    def trader_scorecard(unique_code)
      raise @scorecard_failure if @scorecard_failure
      @scorecard_reads << unique_code
      @scorecards.fetch(unique_code) { scorecard("insufficient_data", measured: 3) }
    end

    attr_accessor :bank, :screen, :bank_failure, :budgets, :active_positions, :budget_failure

    def watch_budget_snapshot(owner:)
      raise @budget_failure if @budget_failure

      { "budget" => @budgets&.fetch(owner, nil), "active_positions" => @active_positions ? @active_positions[owner] : [] }
    end

    def paper_bank
      @bank_reads += 1
      raise @bank_failure if @bank_failure
      @bank || { "name" => "screened", "started_at" => "2026-11-30T19:34:11.000Z",
                 "rules" => { "starting_cash" => "1000.0", "stake_share" => "0.1" }, "equity" => "1000.0", "return" => "0.0",
                 "realized_pnl" => "0", "trades_closed" => 0, "wins" => 0, "losses" => 0, "max_drawdown_realized" => "0.0", "unrealized_pnl" => "0.0",
                 "open_positions" => [], "by_trader" => [] }
    end

    def screening(limit:)
      @screen
    end

    def scorecard(verdict, measured: 34, bound: "0.5801", average: "0.008")
      { "unique_code" => "x", "verdict" => verdict, "trades_measured" => measured, "method" => { "min_trades" => 20 },
        "follower" => { "hit_rate_lower_bound" => bound, "average_return" => average } }
    end

    def add_position_watch(owner:, unique_code:, position:)
      calls << [:add, owner, unique_code, position]
    end

    def watch_owner_reference(user_id) = Digest::SHA256.hexdigest("owner:#{user_id}")

    attr_accessor :recommendation_hides_failure, :hide_failure

    def recommendation_hides(owner:)
      raise @recommendation_hides_failure if @recommendation_hides_failure

      (@recommendation_hides || {}).fetch(owner, {}).values
    end

    def hide_recommendation(owner:, unique_code:, label:)
      raise @hide_failure if @hide_failure

      @recommendation_hides ||= {}
      (@recommendation_hides[owner] ||= {})[unique_code] = { "unique_code" => unique_code, "label" => label, "hidden_until" => "2026-12-22T10:00:00Z" }
      { "hidden" => true }
    end

    def restore_recommendation(owner:, unique_code:)
      @recommendation_hides&.fetch(owner, {})&.delete(unique_code)
      { "hidden" => false }
    end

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
    attr_reader :sent, :edits, :answers, :deleted
    attr_accessor :failure, :edit_failure, :delete_failure, :pin_failure

    def initialize
      @sent = []
      @edits = []
      @answers = []
      @deleted = []
    end

    def delete_message(chat_id:, message_id:)
      raise @delete_failure if @delete_failure

      @deleted << { chat_id: chat_id, message_id: message_id }
    end

    def send_message(chat_id:, text:, reply_markup: nil, parse_mode: nil, link_preview_options: nil)
      raise @failure if @failure
      @sent << { chat_id: chat_id, text: text, reply_markup: reply_markup, parse_mode: parse_mode, link_preview_options: link_preview_options }
      { "message_id" => 54 + @sent.size }
    end

    def send_tracked_message(**options) = send_message(**options)

    # What each sent message shows now: its latest edit, or what was sent.
    def screens
      @sent.each_with_index.map do |message, index|
        edit = @edits.reverse.find { |item| item[:chat_id] == message[:chat_id] && item[:message_id] == 55 + index }
        edit ? message.merge(edit.slice(:text, :reply_markup, :parse_mode, :link_preview_options)) : message
      end
    end

    def edit_message_text(chat_id:, message_id:, text:, reply_markup: nil, parse_mode: nil, link_preview_options: nil)
      raise @edit_failure if @edit_failure

      @edits << { chat_id: chat_id, message_id: message_id, text: text, reply_markup: reply_markup, parse_mode: parse_mode,
                  link_preview_options: link_preview_options }
    end

    def answer_callback_query(callback_query_id:, text: nil) = @answers << text

    def pins = (@pins ||= [])

    def pin_chat_message(chat_id:, message_id:)
      raise @pin_failure if @pin_failure

      pins << [:pin, chat_id, message_id]
    end

    def unpin_chat_message(chat_id:, message_id:) = pins << [:unpin, chat_id, message_id]

    def send_reply(chat_id:, text:, reply_to_message_id:, reply_markup: nil)
      @sent << { chat_id: chat_id, text: text, reply_to: reply_to_message_id, reply_markup: reply_markup }
      { "message_id" => 54 + @sent.size }
    end
  end

  class BudgetTelegram < FakeTelegram
    attr_accessor :pin_failure

    def pins = (@pins ||= [])

    def pin_chat_message(chat_id:, message_id:)
      pins << [:pin, chat_id, message_id]
      raise @pin_failure if @pin_failure

      true
    end
  end

  def user(id, role: "broker", status: "active", chat: "9#{id}", language: "uk")
    { "id" => "user-#{id}", "attributes" => { "role" => role, "status" => status, "telegram_user_id" => id.to_s,
                                               "telegram_chat_id" => chat, "language_code" => language } }
  end

  def owner(id) = Digest::SHA256.hexdigest("owner:user-#{id}")

  BOT = "market_test_bot"

  def alerts(lab, users, telegram = BudgetTelegram.new, list_state_dir: nil, **options)
    [Bot::LeadWatchAlerts.new(trading_lab_api: lab, market_api: FakeMarket.new(users), telegram_api: telegram,
                              web_app_url: "https://market.example/webapp/", list_state_dir: list_state_dir,
                              bot_username: BOT, **options), telegram]
  end

  def callback(data, from: 1, language: "uk")
    { "id" => "cb-#{data}", "data" => data, "from" => { "id" => from, "language_code" => language },
      "message" => { "message_id" => 55, "chat" => { "id" => from, "type" => "private" } } }
  end

  def test_replay_budget_trader_and_days_use_one_playback_message
    lab = FakeLab.new
    lab.define_singleton_method(:watch_subscriptions) do |owner:|
      { "subscriptions" => [{ "label" => "Alice", "unique_code" => CODE, "replay_days" => 14 }] }
    end
    lab.define_singleton_method(:subscription_replay) do |**args|
      calls << args
      { "frames" => [{ "at" => "2026-12-01T00:00:00Z", "cash" => "101.2", "allocated" => {},
                       "closed" => 1, "skipped" => 0 }] }
    end
    service, telegram = alerts(lab, [user(1)])
    update = callback("")
    message = update.fetch("message").merge("from" => update.fetch("from"))
    service.start_replay(message, nil)
    assert telegram.sent.last.dig(:reply_markup, :force_reply)
    service.start_replay(message, "100 USDT")
    choose = telegram.sent.last.dig(:reply_markup, :inline_keyboard, 0, 0, :callback_data)
    service.replay_callback(callback(choose))
    buttons = telegram.edits.last.dig(:reply_markup, :inline_keyboard).flatten
    assert_equal((1..14).map(&:to_s), buttons.map { |b| b[:text] })
    service.replay_callback(callback(buttons.last[:callback_data])).value
    assert_equal({ owner: owner(1), unique_code: CODE, budget: "100", days: 14 }, lab.calls.last)
    assert_equal [55], telegram.edits.map { |edit| edit[:message_id] }.uniq
    assert_includes telegram.edits.last[:text], "101.20 USDT"
    assert_includes telegram.edits.last[:text], "Симуляцію завершено"
  end

  def test_trader_card_starts_replay_for_that_trader_and_draws_two_curves
    lab = FakeLab.new
    lab.define_singleton_method(:watch_subscriptions) do |owner:|
      { "subscriptions" => [{ "label" => "Alice", "unique_code" => CODE, "replay_days" => 14 }] }
    end
    lab.define_singleton_method(:subscription_replay) do |**args|
      calls << args
      { "frames" => [{ "at" => "2026-12-01T00:00:00Z", "cash" => "98", "allocated" => {},
                       "closed" => 1, "skipped" => 0, "leader_balance" => "104",
                       "leader_closed" => 1, "leader_skipped" => 0 }],
        "curve" => [{ "at" => "2026-11-17T00:00:00Z", "leader_balance" => "100", "follower_balance" => "100" },
                      { "at" => "2026-12-01T00:00:00Z", "leader_balance" => "104", "follower_balance" => "98" }] }
    end
    service, telegram = alerts(lab, [user(1)])
    bot = Bot::Bot.new(market_api: FakeMarket.new([user(1)]), telegram_api: telegram, lead_watch: service)
    bot.handle("callback_query" => callback("rp:pick:#{CODE}"))
    prompt = telegram.sent.last
    assert prompt.dig(:reply_markup, :force_reply)
    assert_includes prompt[:text], "/watch #{CODE}"
    reply = callback("").fetch("message").merge("from" => callback("").fetch("from"), "text" => "100",
              "reply_to_message" => { "from" => { "is_bot" => true }, "text" => prompt[:text] })
    bot.handle("message" => reply)
    assert_equal "rp:run:#{CODE}:100:14", telegram.sent.last.dig(:reply_markup, :inline_keyboard).flatten.last[:callback_data]
    service.replay_callback(callback("rp:run:#{CODE}:100:14")).value
    result = telegram.edits.last[:text]
    assert_includes result, "Банк підписника 98.00 USDT"
    assert_includes result, "За цінами трейдера · 104.00 USDT"
    assert_includes result, "Трейдер  ▃█"
    assert_includes result, "Підписник  ▃▁"
    assert_includes result, "98.00–104.00 USDT"
    assert_equal({ owner: owner(1), unique_code: CODE, budget: "100", days: 14 }, lab.calls.last)
  end

  def test_trader_card_replay_requires_current_subscription_history
    lab = FakeLab.new
    lab.define_singleton_method(:watch_subscriptions) do |owner:|
      { "subscriptions" => [{ "label" => "Alice", "unique_code" => CODE, "replay_days" => 0 }] }
    end
    service, telegram = alerts(lab, [user(1)])
    service.replay_callback(callback("rp:pick:#{CODE}"))
    assert_includes telegram.sent.last[:text], "від 1 повної доби"
    assert_nil telegram.sent.last[:reply_markup]
  end

  def test_a_replay_failure_before_the_language_was_read_is_still_reported_in_it
    lab = FakeLab.new
    lab.define_singleton_method(:watch_owner_reference) { |_user_id| raise KeyError, "no owner" }
    service, telegram = alerts(lab, [user(1)])
    service.replay_callback(callback("rp:page:#{CODE}:100:0"))
    assert_equal "Дані недоступні. /simulate", telegram.edits.last[:text]
    english, telegram = alerts(lab, [user(1)])
    english.replay_callback(callback("rp:page:#{CODE}:100:0", language: "en"))
    assert_equal "History unavailable. /simulate", telegram.edits.last[:text]
  end

  def test_a_replay_callback_without_its_message_fails_quietly
    lab = FakeLab.new
    service, telegram = alerts(lab, [user(1)])
    update = callback("rp:page:#{CODE}:100:0").reject { |key, _| key == "message" }
    assert_nil service.replay_callback(update)
    assert_empty telegram.edits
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
    assert_equal ["✅ Ви підписані на Kelcrypto (mine)", "", "Для підписника за сигналами Trading Lab: ⏳ мало даних · 3 з 20 угод",
                  "Рейтинг за 90 днів: дохідність +565.11% · PnL 692347.63 USDT",
                  "Прибуткових днів 22 з 42 · частка прибуткових 52.38% · за останній день +12.76%", "",
                  "Підписку збережено.", "Лише інформація, не порада. Рішення за вами."], edit[:text].lines.map(&:chomp)
    assert_equal "wu:#{CODE}", edit[:reply_markup][:inline_keyboard].first.first[:callback_data]
    assert_equal ["Підписано"], telegram.answers
  end

  def test_follow_shows_the_verdict_with_the_numbers_it_rests_on
    lab = FakeLab.new
    lab.scorecards[CODE] = lab.scorecard("rarely_misses")
    service, telegram = alerts(lab, [user(1)])
    service.handle_action(callback("ws:#{CODE}"), "s", CODE)
    assert_includes telegram.edits.last[:text].lines.map(&:chomp),
                    "Для підписника за сигналами Trading Lab: 🟢 рідко промазує · 34 угоди · влучання не менше 58.01% · середній +0.8% на угоду"
  end

  def test_each_verdict_has_its_own_words_in_both_languages
    {
      "not_copyable" => ["🔴 не копіюється · підписник у мінусі", "🔴 not copyable · a follower loses money"],
      "mixed" => ["🟡 змішаний · 34 угоди", "🟡 mixed · 34 trades"],
      "rarely_misses" => ["🟢 рідко промазує · 34 угоди", "🟢 rarely misses · 34 trades"],
      "insufficient_data" => ["⏳ мало даних · 34 з 20 угод", "⏳ not enough data · 34 of 20 trades"]
    }.each do |verdict, (uk, en)|
      lab = FakeLab.new
      lab.scorecards[CODE] = lab.scorecard(verdict)
      service, telegram = alerts(lab, [user(1)])
      service.handle_action(callback("ws:#{CODE}"), "s", CODE)
      assert_includes telegram.edits.last[:text], uk, verdict
      english = callback("ws:#{CODE}").tap { |item| item["from"]["language_code"] = "en" }
      service, telegram = alerts(lab, [user(1)])
      service.handle_action(english, "s", CODE)
      assert_includes telegram.edits.last[:text], en, verdict
    end
  end

  def test_a_record_that_cannot_be_read_never_breaks_the_screen
    [Bot::TradingLabAPI::Error.new("down"), KeyError.new("shape"), ArgumentError.new("bad")].each do |failure|
      lab = FakeLab.new
      lab.scorecard_failure = failure
      service, telegram = alerts(lab, [user(1)])
      service.handle_action(callback("ws:#{CODE}"), "s", CODE)
      refute_includes telegram.edits.last[:text], "Trading Lab:"
      assert_includes telegram.edits.last[:text], "Рейтинг за 90 днів"
    end
    lab = FakeLab.new
    lab.scorecards[CODE] = lab.scorecard("buy_now")
    service, telegram = alerts(lab, [user(1)])
    service.handle_action(callback("ws:#{CODE}"), "s", CODE)
    refute_includes telegram.edits.last[:text], "buy_now", "an unknown verdict is never shown"
  end

  def bank_message(from: 1, language: "uk") = { "chat" => { "id" => from, "type" => "private" }, "from" => { "id" => from, "language_code" => language } }

  def test_focus_displays_the_selected_positions_market_and_channel_readings
    lab = FakeLab.new
    lab.define_singleton_method(:focus_opening) do |owner:, id:|
      calls << [owner, id]
      { "instrument" => "ETH-USDT-SWAP", "market" => { "fetched_at" => "12:00Z", "funding" => { "rate" => "0.0001" } },
        "channel_signal" => { "channel" => "example", "side" => "short", "published_at" => "11:45Z" } }
    end
    service, telegram = alerts(lab, [user(1)])
    service.focus_opening(bank_message, "42")
    assert_equal [[owner(1), "42"]], lab.calls
    assert_includes telegram.screens.last[:text], "ETH-USDT-SWAP"
    assert_includes telegram.screens.last[:text], "0.01%"
    assert_includes telegram.screens.last[:text], "@example · SHORT"
  end

  def test_bank_compares_filtered_equity_without_replacing_the_baseline
    lab = FakeLab.new
    lab.bank = lab.paper_bank.merge("entry_filter" => { "max_adverse_bps" => 25, "equity_delta" => "-3.25",
      "trades_closed" => 8, "skipped" => { "adverse_entry" => 3, "no_leader_entry" => 2 } })
    service, telegram = alerts(lab, [user(1)])
    service.show_bank(bank_message)
    body = telegram.screens.last[:text]
    assert_includes body, "Від старту:"
    assert_includes body, "більш ніж на 0.25%"
    assert_includes body, "Різниця капіталу: −3.25 USDT · закрито: 8"
    assert_includes body, "Пропущено через ціну: 3 · без ціни трейдера: 2"
  end

  def test_bank_shows_the_paper_bank_and_the_screeners_choice
    lab = FakeLab.new
    lab.bank = lab.paper_bank.merge("equity" => "1012.4", "realized_pnl" => "10.3", "return" => "0.0124", "trades_closed" => 7, "wins" => 5, "losses" => 2,
                                    "max_drawdown_realized" => "0.018", "unrealized_pnl" => "2.1", "open_positions" => [{}, {}, {}],
                                    "by_trader" => [{ "unique_code" => "89CB0185A6F9BB72", "pnl" => "8.2", "trades" => 4 },
                                                    { "unique_code" => "F9EB111554B99DC4", "pnl" => "-1.5", "trades" => 3 }])
    lab.screen = { "finished_at" => "2026-11-30T19:50:00.000000+00:00", "candidates" => 50, "passed" => 2,
                   "results" => [{ "unique_code" => "89CB0185A6F9BB72", "nickname" => "Exhausted-Gain-Agave", "passed" => true, "rank" => 1,
                                   "metrics" => { "follower_return" => "0.129", "max_drawdown" => "0.027", "copied" => 85 } },
                                 { "unique_code" => "CEB867A1A00B6682", "nickname" => "x", "passed" => false, "rank" => nil, "metrics" => {} }] }
    service, telegram = alerts(lab, [user(1)])
    service.show_bank(bank_message)

    lines = telegram.screens.last[:text].lines.map(&:chomp)
    assert_equal "💼 Паперовий банк Trading Lab", lines.first
    assert_includes lines, "Від старту: +12.4 USDT"
    assert_includes lines, "Закриті копії (7): +10.3 USDT"
    assert_includes lines, "Відкрито копій: 3 · нереалізовано +2.1 USDT"
    refute_includes telegram.screens.last[:text], "Відбір скринера"

  end

  def test_the_per_trader_ledger_names_a_trader_by_nickname_and_falls_back_to_the_code
    service, = alerts(FakeLab.new, [user(1)])
    assert_equal "Decisive-MFI-Herb", service.send(:bank_trader_name, { "unique_code" => "89CB0185A6F9BB72", "nickname" => " Decisive-MFI-Herb " })
    assert_equal "89CB0185A6F9BB72", service.send(:bank_trader_name, { "unique_code" => "89CB0185A6F9BB72" })
    assert_equal "89CB0185A6F9BB72", service.send(:bank_trader_name, { "unique_code" => "89CB0185A6F9BB72", "nickname" => "  " })
    assert_equal "Name fake row", service.send(:bank_trader_name, { "unique_code" => "89CB0185A6F9BB72", "nickname" => "Name\nfake\trow" })
    assert_equal 32, service.send(:bank_trader_name, { "unique_code" => "89CB0185A6F9BB72", "nickname" => "n" * 60 }).length
    entity = { "id" => "7", "name" => "Entity Name", "avatar" => nil, "identities" => [{ "venue" => "okx", "code" => "89CB0185A6F9BB72" }] }
    assert_equal "Entity Name", service.send(:bank_trader_name, { "unique_code" => "89CB0185A6F9BB72", "nickname" => "Old", "trader" => entity })
    assert_equal "89CB0185A6F9BB72", service.send(:bank_trader_name, { "unique_code" => "89CB0185A6F9BB72", "trader" => entity.merge("name" => nil) })
  end

  def test_a_number_of_trades_takes_the_form_its_number_asks_for
    service, = alerts(FakeLab.new, [user(1)])
    forms = { 1 => "1 угода", 2 => "2 угоди", 4 => "4 угоди", 5 => "5 угод", 11 => "11 угод", 12 => "12 угод", 14 => "14 угод",
              21 => "21 угода", 22 => "22 угоди", 81 => "81 угода", 85 => "85 угод", 111 => "111 угод", 0 => "0 угод" }
    forms.each { |count, text| assert_equal text, service.send(:trades_text, "uk", count), count }
    assert_equal ["1 угоду", "3 угоди", "5 угод", "21 угоду"], [1, 3, 5, 21].map { |count| service.send(:trades_text, "uk", count, accusative: true) }
    assert_equal ["1 trade", "2 trades"], [1, 2].map { |count| service.send(:trades_text, "en", count) }
  end

  def test_bank_shows_the_part_that_chose_the_trader_and_the_part_that_only_confirmed_him
    lab = FakeLab.new
    split = { "follower_return" => "0.2", "max_drawdown" => "0.09", "copied" => 90,
              "selection" => { "follower_return" => "0.0872", "max_drawdown" => "0.0343", "copied" => 69 },
              "holdout" => { "follower_return" => "0.0075", "max_drawdown" => "0.01", "copied" => 30 } }
    lab.screen = { "finished_at" => "2026-12-01T10:00:00+00:00", "candidates" => 45, "passed" => 2,
                   "results" => [{ "unique_code" => "89CB0185A6F9BB72", "nickname" => "Split", "passed" => true, "rank" => 1, "metrics" => split },
                                 { "unique_code" => "F9EB111554B99DC4", "nickname" => "Old", "passed" => true, "rank" => 2,
                                   "metrics" => { "follower_return" => "0.2122", "max_drawdown" => "0.0945", "copied" => 71 } }] }
    service, telegram = alerts(lab, [user(1)])
    service.handle_action(callback("bank:screening"), "screening", nil)
    lines = telegram.screens.last[:text].lines.map(&:chomp)
    assert_includes lines, "1. Split — раніше +8.72%, просадка 3.43%, 69 угод · далі +0.75%, 30 угод"
    refute(lines.any? { |line| line.include?("Split") && line.include?("+20%") }, "the whole window, which mixes the two parts, is not shown for a screening that kept them")
    assert_includes lines, "2. Old — підписник +21.22%, просадка 9.45%, 71 угода"
    english = alerts(lab, [user(1)]).then { |svc, tg| svc.handle_action(callback("bank:screening", language: "en"), "screening", nil); tg.sent.last[:text] }
    assert_includes english, "1. Split — earlier +8.72%, drawdown 3.43%, 69 trades · later +0.75%, 30 trades"
  end

  def test_bank_before_any_trade_or_screening_says_what_it_waits_for
    service, telegram = alerts(FakeLab.new, [user(1)])
    service.show_bank(bank_message(language: "en"))
    text = telegram.screens.last[:text]
    assert_includes text, "Equity: 1000 USDT (0%)"
    assert_includes text, "No trades yet: the bank waits for new openings of the chosen traders."
    refute_includes text, "The screener has not finished its first screening yet."
  end

  def test_bank_says_which_part_is_unavailable_and_is_for_brokers_only_in_private
    lab = FakeLab.new
    lab.bank_failure = Bot::TradingLabAPI::Error.new("down")
    lab.screen = { "finished_at" => "2026-11-30", "candidates" => 50, "passed" => 0, "results" => [] }
    service, telegram = alerts(lab, [user(1)])
    service.show_bank(bank_message)
    assert_includes telegram.screens.last[:text], "Паперовий банк ще не запущено."
    refute_includes telegram.screens.last[:text], "пройшли 0 з 50"
    client, = alerts(FakeLab.new, [user(1, role: "client")])
    client_telegram = client.instance_variable_get(:@telegram)
    client.show_bank(bank_message)
    assert_equal "Стеження за трейдерами доступне брокерам.", client_telegram.screens.last[:text]
    group, group_telegram = alerts(FakeLab.new, [user(1)])
    group.show_bank(bank_message.merge("chat" => { "id" => -5, "type" => "group" }))
    assert_empty group_telegram.sent
    assert_empty group_telegram.pins
    assert_empty client_telegram.pins
  end

  def quant_document(net: "5.24", lost: 0)
    { "complete" => true, "main" => "kalman_twap", "start_balance" => "100.0", "shares" => 5, "min_trades" => 30, "weeks" => [], "gaps" => [],
      "windows" => { "first" => "2026-12-28T14:25:00Z", "last" => "2026-12-31T14:20:00Z", "due" => 864, "recorded" => 860, "lost_in_a_row" => lost },
      "week" => { "number" => 1, "ends_at" => "2027-01-04T14:25:00Z" },
      "models" => { "kalman_twap" => { "trades" => 101, "wins" => 76, "net_pnl" => net, "luck" => 33.4 } } }
  end

  def test_bank_shows_the_btc_experiment_to_administrators_alone
    lab = FakeLab.new
    lab.budgets = { owner(1) => "300" }
    lab.define_singleton_method(:quant_board) { raise "only administrators see it" }
    service, telegram = alerts(lab, [user(1)])
    service.show_bank(bank_message)
    broker = telegram.sent.last
    assert_nil broker[:parse_mode]
    assert_equal 2, broker.dig(:reply_markup, :inline_keyboard).size

    document = quant_document
    lab.define_singleton_method(:quant_board) { document }
    service, telegram = alerts(lab, [user(1, role: "admin", chat: "1")])
    service.show_bank(bank_message)
    panel = telegram.sent.last
    assert_equal "HTML", panel[:parse_mode]
    title, *report, budget = CGI.escapeHTML(broker[:text]).split("\n")
    assert_equal ["<b>#{title}</b>", *report, "<b>BTC · 5 хвилин: +5.24 USDT зі 100</b>", "У межах везіння (±33), день 3 із 7", "", budget], panel[:text].split("\n")
    rows = panel.dig(:reply_markup, :inline_keyboard)
    assert_equal [{ text: "BTC · 5 хвилин", web_app: { url: "https://market.example/webapp/?screen=quant" }, style: "primary" }], rows.first
    assert_equal broker.dig(:reply_markup, :inline_keyboard), rows.drop(1)

    # A trader's own name must not become markup.
    lab.bank = lab.paper_bank.merge("by_trader" => [{ "unique_code" => CODE, "nickname" => "<b>&", "trades" => 1, "pnl" => "1" }])
    document = quant_document(net: "-1.5")
    service.refresh_bank_messages
    assert_includes telegram.edits.last[:text], "−1.50 USDT"
    refute_includes telegram.edits.last[:text], "<b>&"
    assert_equal "HTML", telegram.edits.last[:parse_mode]

    # Without the experiment, or before its first window, the panel is the one of a broker.
    [-> { raise Bot::TradingLabAPI::Error, "down" }, -> { {} }, -> { { "complete" => true, "windows" => { "recorded" => 0 } } }].each do |answer|
      lab.bank = nil
      lab.define_singleton_method(:quant_board) { answer.call }
      service, telegram = alerts(lab, [user(1, role: "admin")])
      service.show_bank(bank_message)
      assert_equal broker, telegram.sent.last
    end
  end

  def test_bank_refresh_reads_the_btc_experiment_once_for_all_administrators_of_a_language
    lab = FakeLab.new
    reads = 0
    document = quant_document
    lab.define_singleton_method(:quant_board) { (reads += 1) && document }
    users = [user(1, role: "admin", chat: "1"), user(2, role: "admin", chat: "2"), user(3, chat: "3")]
    service, telegram = alerts(lab, users)
    (1..3).each { |id| service.show_bank(bank_message(from: id)) }
    reads = 0
    document = quant_document(lost: 3)
    service.refresh_bank_messages
    assert_equal 1, reads
    assert_equal [1, 2], telegram.edits.map { |edit| edit[:chat_id] }
    assert(telegram.edits.all? { |edit| edit[:text].include?("У межах везіння (±33), запис мовчить") })

    # A person who is no longer an administrator loses the lines and the button.
    users[1] = user(2, chat: "2")
    service.refresh_bank_messages
    assert_equal 2, telegram.edits.last[:chat_id]
    assert_nil telegram.edits.last[:parse_mode]
    refute_includes telegram.edits.last[:text], "BTC · 5 хвилин"
    assert_equal 2, telegram.edits.last.dig(:reply_markup, :inline_keyboard).size
  end

  def test_bank_edits_after_restart_and_skips_an_unchanged_snapshot
    lab = FakeLab.new
    users = [user(1, chat: "1")]
    Dir.mktmpdir do |dir|
      service, telegram = alerts(lab, users, list_state_dir: dir)
      service.show_bank(bank_message)
      restarted, = alerts(lab, users, telegram, list_state_dir: dir)
      restarted.refresh_bank_messages
      assert_empty telegram.edits

      lab.bank = lab.paper_bank.merge("equity" => "1015")
      restarted.refresh_bank_messages
      assert_equal 1, telegram.sent.size
      assert_equal 55, telegram.edits.last[:message_id]
      assert_includes telegram.edits.last[:text], "1015"
      restarted.refresh_bank_messages
      assert_equal 1, telegram.edits.size

      users.clear
      lab.bank = lab.paper_bank.merge("equity" => "1020")
      restarted.refresh_bank_messages
      assert_equal 1, telegram.edits.size
      assert_equal [[:pin, 1, 55]], telegram.pins
    end
  end

  def test_bank_refresh_keeps_the_last_budget_when_the_snapshot_fails
    lab = FakeLab.new
    lab.budgets = { owner(1) => "300" }
    service, telegram = alerts(lab, [user(1, chat: "1")])
    service.show_bank(bank_message)
    assert_includes telegram.screens.last[:text], "Бюджет особистих паперових позицій: 300 USDT"

    lab.budget_failure = Bot::TradingLabAPI::Error.new("down")
    service.refresh_bank_messages
    assert_empty telegram.edits

    service.show_bank(bank_message)
    assert_includes telegram.edits.last[:text], "Не вдалося прочитати твій бюджет."

    lab.budget_failure = nil
    service.refresh_bank_messages
    assert_includes telegram.edits.last[:text], "Бюджет особистих паперових позицій: 300 USDT"
    assert_equal [55, 55], telegram.edits.map { |edit| edit[:message_id] }
  end

  def test_bank_tracks_only_the_owners_active_paper_positions_and_restores_free_margin
    lab = FakeLab.new
    lab.budgets = { owner(1) => "300", owner(2) => "600" }
    lab.active_positions = {
      owner(1) => [{ "instrument" => "ETH-USDT-SWAP", "side" => "long", "margin" => "75", "planned_loss" => "20" }],
      owner(2) => []
    }
    service, telegram = alerts(lab, [user(1, chat: "1"), user(2, chat: "2")])
    service.show_bank(bank_message)
    service.show_bank(bank_message(from: 2))
    assert_includes telegram.sent[0][:text], "Зайнята маржа: 75 USDT · вільна: 225 USDT"
    assert_includes telegram.sent[0][:text], "ETH-USDT-SWAP LONG · маржа 75 USDT · плановий збиток на стопі: 20 USDT"
    assert_includes telegram.sent[1][:text], "Бюджет особистих паперових позицій: 600 USDT"
    refute_includes telegram.sent[1][:text], "Активні паперові позиції"

    lab.active_positions[owner(1)] = []
    lab.active_positions[owner(2)] = [{ "instrument" => "BTC-USDT-SWAP", "side" => "short", "margin" => "100", "planned_loss" => "5" }]
    service.refresh_bank_messages
    refute_includes telegram.edits.find { |entry| entry[:chat_id] == 1 }[:text], "Активні паперові позиції"
    assert_includes telegram.edits.find { |entry| entry[:chat_id] == 2 }[:text], "Зайнята маржа: 100 USDT · вільна: 500 USDT"
    assert_equal "wl", telegram.edits.last.dig(:reply_markup, :inline_keyboard, 0, 0, :callback_data)
  end

  def test_bank_does_not_guess_free_margin_with_an_unknown_or_malformed_exposure
    lab = FakeLab.new
    lab.budgets = { owner(1) => "300" }
    lab.active_positions = {}
    service, telegram = alerts(lab, [user(1)])
    service.show_bank(bank_message)
    assert_includes telegram.screens.last[:text], "Дані про твої активні паперові позиції недоступні."
    refute_includes telegram.screens.last[:text], "вільна:"
    lab.active_positions[owner(1)] = [{ "instrument" => "ETH-USDT-SWAP", "side" => "long", "margin" => "75" }]
    service.show_bank(bank_message)
    assert_empty telegram.edits, "a malformed exposure renders the same unavailable panel"
    refute_includes telegram.screens.last[:text], "вільна:"
  end

  def test_subscriptions_button_keeps_one_auxiliary_message_at_the_bottom
    lab = FakeLab.new
    lab.define_singleton_method(:leaders) do |options:|
      { "traders" => [{ "unique_code" => "1111111111111111", "nickname" => "Candidate" }] }
    end
    users = [user(1)]
    service, telegram = alerts(lab, users)
    bot = Bot::Bot.new(market_api: FakeMarket.new(users), telegram_api: telegram, lead_watch: service)
    bot.handle("message" => bank_message.merge("text" => "/bank"))
    assert_equal 1, telegram.sent.size
    assert_equal "wl", telegram.sent.first.dig(:reply_markup, :inline_keyboard, 0, 0, :callback_data)

    stale = callback("wl")
    stale["message"]["message_id"] = 60
    bot.handle("callback_query" => stale)
    assert_equal 1, telegram.sent.size

    2.times { bot.handle("callback_query" => callback("wl")) }
    assert_equal 3, telegram.sent.size, "each press shows the list at the bottom of the chat"
    assert_equal [55], telegram.pins.map(&:last)
    assert_empty telegram.edits, "an earlier list far up the chat is not edited"
    assert_equal [56], telegram.deleted.map { |item| item[:message_id] }, "the previous list is replaced"
    assert_includes telegram.screens.last[:text], "Kelcrypto (mine)"
    refute_includes telegram.screens.last[:text], "Candidate"
    bot.handle("callback_query" => callback("wf").tap { _1["message"]["message_id"] = 57 })
    assert_equal [57], telegram.edits.map { |item| item[:message_id] }
    assert_includes telegram.screens.last[:text], "Candidate"
    refute_includes telegram.screens.last[:text], "Kelcrypto (mine)"
    assert_equal [55], telegram.pins.map(&:last)
    assert_equal 3, telegram.sent.size
  end

  def test_bank_reuses_its_message_and_recreates_it_only_when_missing
    lab = FakeLab.new
    service, telegram = alerts(lab, [user(1, chat: "1")])
    service.show_bank(bank_message)
    service.show_bank(bank_message)
    assert_empty telegram.edits, "unchanged content is not edited again"
    lab.bank = lab.paper_bank.merge("equity" => "1015")
    service.show_bank(bank_message)
    assert_equal [55], telegram.edits.map { |item| item[:message_id] }

    lab.bank = lab.paper_bank.merge("equity" => "1020")
    telegram.edit_failure = Bot::TelegramAPI::Error.new("Too Many Requests", status: 429)
    assert_output(nil, /Paper bank message edit failed/) { service.show_bank(bank_message) }
    assert_equal 1, telegram.sent.size, "an ambiguous failure never creates a second panel"

    telegram.edit_failure = Bot::TelegramAPI::Error.new("Bad Request: message to edit not found", status: 400)
    service.show_bank(bank_message)
    assert_equal 2, telegram.sent.size
    telegram.edit_failure = nil
    lab.bank = lab.paper_bank.merge("equity" => "1025")
    service.show_bank(bank_message)
    assert_equal 56, telegram.edits.last[:message_id]
    assert_equal [55, 56], telegram.pins.map(&:last)
  end

  def test_bank_retries_a_failed_pin_on_the_same_message_after_restart
    lab = FakeLab.new
    users = [user(1, chat: "1")]
    Dir.mktmpdir do |dir|
      service, telegram = alerts(lab, users, list_state_dir: dir)
      telegram.pin_failure = Bot::TelegramAPI::Error.new("Too Many Requests")
      assert_output(nil, /Trading Lab main panel pin failed/) { service.show_bank(bank_message) }

      telegram.pin_failure = nil
      restarted, = alerts(lab, users, telegram, list_state_dir: dir)
      restarted.refresh_bank_messages
      assert_equal [55, 55], telegram.pins.map(&:last), "the next request pins the same candidate"

      restarted.show_bank(bank_message)
      restarted.show_bank(bank_message)
      assert_equal 1, telegram.sent.size
      assert_equal [55, 55], telegram.pins.map(&:last)
      assert_empty telegram.edits
    end
  end

  def test_bank_refresh_unbinds_unavailable_chats_until_the_next_command
    [
      Bot::TelegramAPI::Error.new("Forbidden: bot was blocked by the user", status: 403),
      Bot::TelegramAPI::Error.new("Bad Request: chat not found", status: 400)
    ].each do |error|
      lab = FakeLab.new
      users = [user(1, chat: "1")]
      Dir.mktmpdir do |dir|
        service, telegram = alerts(lab, users, list_state_dir: dir)
        service.show_bank(bank_message)
        lab.bank = lab.paper_bank.merge("equity" => "1015")
        telegram.edit_failure = error
        assert_silent { service.refresh_bank_messages }

        telegram.edit_failure = nil
        restarted, = alerts(lab, users, telegram, list_state_dir: dir)
        reads = lab.bank_reads
        restarted.refresh_bank_messages
        assert_equal reads, lab.bank_reads
        assert_empty telegram.edits
        restarted.show_bank(bank_message)
        assert_equal 2, telegram.sent.size

        lab.bank = lab.paper_bank.merge("equity" => "1020")
        restarted.refresh_bank_messages
        assert_equal 56, telegram.edits.last[:message_id]
      end
    end
  end

  def test_bank_refresh_leaves_a_chat_alone_for_as_long_as_telegram_asks
    time = 0
    lab = FakeLab.new
    service, telegram = alerts(lab, [user(1, chat: "1")], pace: Bot::ChatPace.new(clock: -> { time }, sleeper: ->(_) {}))
    service.show_bank(bank_message)
    lab.bank = lab.paper_bank.merge("equity" => "1015")
    telegram.edit_failure = Bot::TelegramAPI::Error.new("Too Many Requests: retry after 90", status: 429, retry_after: 90)
    _, log = capture_io { service.refresh_bank_messages }
    assert_match(/Paper bank message edit failed \(\S+TelegramAPI::Error http_429\)/, log)

    telegram.edit_failure = nil
    time = 89
    service.refresh_bank_messages
    assert_empty telegram.edits
    time = 90
    service.refresh_bank_messages
    assert_equal [55], telegram.edits.map { |edit| edit[:message_id] }
  end

  def test_bank_refresh_retries_a_temporary_telegram_failure_with_the_same_binding
    lab = FakeLab.new
    service, telegram = alerts(lab, [user(1, chat: "1")])
    service.show_bank(bank_message)
    lab.bank = lab.paper_bank.merge("equity" => "1015")
    telegram.edit_failure = Bot::TelegramAPI::Error.new("Too Many Requests", status: 429)
    assert_output(nil, /Paper bank message edit failed/) { service.refresh_bank_messages }

    telegram.edit_failure = nil
    service.refresh_bank_messages
    assert_equal 1, telegram.sent.size
    assert_equal 55, telegram.edits.last[:message_id]
    assert_includes telegram.edits.last[:text], "1015"
  end

  def test_legend_sends_one_localized_guide_in_a_private_chat
    service, telegram = alerts(FakeLab.new, [])
    bot = Bot::Bot.new(market_api: FakeMarket.new([]), telegram_api: telegram, lead_watch: service, status_message_ttl: 0)
    message = bank_message.merge("message_id" => 10, "text" => "/legend")

    bot.handle("message" => message)
    bot.handle("message" => message.merge("message_id" => 11, "text" => "/legend@market_bot",
                                         "from" => message.fetch("from").merge("language_code" => "en")))
    bot.handle("message" => message.merge("message_id" => 12, "chat" => { "id" => -1, "type" => "group" }))

    uk, en = telegram.sent.map { |item| item.fetch(:text) }
    assert_equal 2, telegram.sent.size
    assert_includes uk, "🔴 SHORT"
    assert_includes uk, "🔴 «Не копіюється»"
    assert_includes en, "Margin is collateral."
    assert_includes en, "⏬ Adverse move of 1% or more"
    assert [uk, en].all? { |body| body.length < 4096 }
    assert_equal [10, 11], telegram.deleted.map { |item| item.fetch(:message_id) }
  end

  def test_legend_term_and_deep_link
    service, telegram = alerts(FakeLab.new, [])
    bot = Bot::Bot.new(market_api: FakeMarket.new([]), telegram_api: telegram, lead_watch: service, status_message_ttl: 0)
    message = bank_message.merge("message_id" => 10, "text" => "/legend PnL")
    bot.handle("message" => message)
    bot.handle("message" => message.merge("message_id" => 11, "text" => "/start legend_fees"))
    bot.handle("message" => message.merge("message_id" => 12, "text" => "/legend no_such_term"))
    assert_equal 3, telegram.sent.size
    assert_includes telegram.sent[0][:text], "ℹ️ PnL"
    assert_includes telegram.sent[1][:text], "ℹ️ Комісії"
    assert_includes telegram.sent[2][:text], "Термін не знайдено"
    refute_includes telegram.sent[0][:text], "Trading Lab · Позначки"
  end

  def test_private_trading_lab_commands_are_deleted_after_handling
    service, telegram = alerts(tracking_lab(CODE), [user(1)])
    bot = Bot::Bot.new(market_api: FakeMarket.new([]), telegram_api: telegram, lead_watch: service, status_message_ttl: 0)
    message = bank_message.merge("message_id" => 10, "text" => "/bank")
    bot.handle("message" => message)
    bot.handle("message" => message.merge("message_id" => 11, "text" => "/watch_list"))
    bot.handle("message" => message.merge("message_id" => 12, "text" => "/watch"))
    bot.handle("message" => message.merge("message_id" => 13, "chat" => { "id" => -1, "type" => "group" }))

    assert_equal 3, telegram.sent.size
    assert_includes telegram.screens[1][:text], "Kelcrypto (mine)"
    assert_equal telegram.screens[1][:text], telegram.screens[2][:text], "/watch is the same screen as /watch_list"
    assert_equal [10, 11, 56, 12], telegram.deleted.map { |item| item[:message_id] }, "commands and the replaced list go; the group message stays"
    assert_equal [56, 57], telegram.edits.map { |item| item[:message_id] }, "each list command fills its own loading message"
  end

  def test_bank_command_replaces_a_stored_card_even_when_telegram_can_still_edit_it
    lab = FakeLab.new
    users = [user(1, chat: "1")]
    Dir.mktmpdir do |dir|
      service, telegram = alerts(lab, users, list_state_dir: dir)
      service.show_bank(bank_message)
      restarted, = alerts(lab, users, telegram, list_state_dir: dir)
      bot = Bot::Bot.new(market_api: FakeMarket.new(users), telegram_api: telegram, lead_watch: restarted)
      bot.handle("message" => bank_message.merge("text" => "/bank"))

      assert_equal 2, telegram.sent.size
      assert_nil telegram.screens.last[:reply_to]
      assert_includes telegram.screens.last[:text], "Паперовий банк Trading Lab"
      assert_equal [[:pin, 1, 55], [:pin, 1, 56]], telegram.pins
      assert_equal [55], telegram.deleted.map { |item| item[:message_id] }
      assert_empty telegram.edits

      lab.bank = lab.paper_bank.merge("equity" => "1015")
      restarted.refresh_bank_messages
      assert_equal [56], telegram.edits.map { |item| item[:message_id] }
    end
  end

  def test_bank_command_unpins_the_previous_card_when_telegram_refuses_deletion
    service, telegram = alerts(FakeLab.new, [user(1)])
    service.show_bank(bank_message)
    telegram.delete_failure = Bot::TelegramAPI::Error.new("Bad Request: message can't be deleted")

    service.show_bank(bank_message, replace: true)

    assert_equal [[:pin, 1, 55], [:pin, 1, 56], [:unpin, 1, 55]], telegram.pins
  end

  def test_bank_keeps_a_card_stored_before_the_shared_engine
    lab = FakeLab.new
    users = [user(1, chat: "1")]
    [[true, [], [55]], [false, [[:pin, 1, 55]], [55]]].each do |pinned, pins, edits|
      Dir.mktmpdir do |dir|
        store = PStore.new(File.join(dir, "bank-1.pstore"))
        store.transaction do
          store[:binding] = { owner: "user-1", locale: "uk", message_id: 55, digest: "old", pinned: pinned }
        end
        service, telegram = alerts(lab, users, list_state_dir: dir)
        service.refresh_bank_messages

        assert_empty telegram.sent
        assert_equal pins, telegram.pins, "an unpinned card is pinned, not replaced"
        assert_equal edits, telegram.edits.map { |item| item[:message_id] }
      end
    end
  end

  def test_an_unknown_send_result_never_sends_a_second_card_until_bank
    users = [user(1)]
    service, telegram = alerts(FakeLab.new, users)
    bot = Bot::Bot.new(market_api: FakeMarket.new(users), telegram_api: telegram, lead_watch: service)
    telegram.failure = Bot::TelegramAPI::Error.new("Telegram API request failed: Net::ReadTimeout")
    assert_output(nil, /main panel send failed/) { service.show_bank(bank_message) }

    telegram.failure = nil
    service.show_bank(bank_message)
    assert_equal ["Не вдалося перевірити, чи дійшла панель банку. Надішліть /bank, щоб отримати нову."],
                 telegram.sent.map { |item| item[:text] }

    bot.handle("message" => bank_message.merge("text" => "/bank"))
    assert_includes telegram.screens.last[:text], "Паперовий банк Trading Lab"
    assert_equal [[:pin, 1, 56]], telegram.pins
  end

  def test_bank_removes_the_previous_card_only_after_the_new_one_is_pinned
    service, telegram = alerts(FakeLab.new, [user(1)])
    service.show_bank(bank_message)
    telegram.pin_failure = Bot::TelegramAPI::Error.new("Too Many Requests", status: 429)
    assert_output(nil, /main panel pin failed/) { service.show_bank(bank_message, replace: true) }
    assert_empty telegram.deleted, "the previous card stays until the new one is pinned"

    telegram.pin_failure = nil
    service.show_bank(bank_message, replace: true)
    assert_equal 2, telegram.sent.size, "the same candidate is pinned again"
    assert_equal [55, 56, 56], telegram.pins.map(&:last)
    assert_equal [55], telegram.deleted.map { |item| item[:message_id] }
  end

  def test_bank_replaces_a_candidate_that_is_gone
    service, telegram = alerts(FakeLab.new, [user(1)])
    service.show_bank(bank_message)
    telegram.pin_failure = Bot::TelegramAPI::Error.new("Too Many Requests", status: 429)
    assert_output(nil, /main panel pin failed/) { service.show_bank(bank_message, replace: true) }

    telegram.pin_failure = Bot::TelegramAPI::Error.new("Bad Request: message to pin not found", status: 400)
    service.show_bank(bank_message, replace: true)
    telegram.pin_failure = nil
    service.show_bank(bank_message, replace: true)

    assert_equal 3, telegram.sent.size
    assert_equal 57, telegram.pins.last.last
    assert_equal [55], telegram.deleted.map { |item| item[:message_id] }
  end

  def test_the_menu_offers_to_unfollow_a_trader_the_broker_already_follows
    lab = FakeLab.new
    other = "ABCDEF0123456789"
    service, telegram = alerts(lab, [user(1)])
    lab.define_singleton_method(:leaders) { |options:| { "traders" => [{ "unique_code" => CODE, "nickname" => "Kelcrypto" }, { "unique_code" => other, "nickname" => "Other" }] } }
    service.show_watch_menu({ "chat" => { "id" => 1, "type" => "private" }, "from" => { "id" => 1, "language_code" => "uk" } })

    buttons = telegram.screens.last[:reply_markup][:inline_keyboard].flatten
    assert_equal ["✅ Ви слідкуєте · Kelcrypto · Відписатися", "Підписатися · Other"], buttons.map { |button| button[:text] }
    assert_equal ["wu:#{CODE}", "ws:#{other}"], buttons.map { |button| button[:callback_data] }
  end

  OTHER = "ABCDEF0123456789"

  def code_of(number) = format("%016X", number)

  # Subscriptions that follow what the fake does with subscribe / unsubscribe, and a ranking of
  # traders 1..40 (best first) so the best ones not followed can be offered.
  def tracking_lab(*codes, ranking: true)
    lab = FakeLab.new
    lab.followed = codes
    lab.define_singleton_method(:watch_unsubscribe) { |owner:, unique_code:| @followed -= [unique_code]; @calls << [:unsubscribe, owner, unique_code]; {} }
    lab.define_singleton_method(:watch_subscribe) { |owner:, unique_code:, label:| @followed += [unique_code]; @calls << [:subscribe, owner, unique_code, label]; {} }
    if ranking
      lab.define_singleton_method(:leaders) do |options:|
        first = (options.fetch(:page) - 1) * 20
        { "traders" => (1..20).map { |i| n = first + i; { "unique_code" => format("%016X", n), "nickname" => "Top#{n}", "pnl_ratio_90d" => "1.5" } } }
      end
    end
    lab
  end

  def list_message(from: 1) = { "chat" => { "id" => from, "type" => "private" }, "from" => { "id" => from, "language_code" => "uk" } }
  LIST_HEAD = "/watch_list — Підписки на трейдерів\n\nПереглядайте результати симуляцій та керуйте підписками.\n\n".freeze

  # The list title under the command header every list screen keeps.
  def list_title(text)
    assert text.start_with?(LIST_HEAD), "the list keeps its command header"
    text.delete_prefix(LIST_HEAD).lines.first.chomp
  end

  # The traders a list text links to, in order, and those before the "best you do not follow" divider.
  def links_of(text) = text.scan(%r{<a href="https://t\.me/#{BOT}\?start=watch_(\w+)">}).flatten
  def followed_links_of(text) = links_of(text.split("⭐").first)
  def visible(text) = CGI.unescapeHTML(text.gsub(/<[^>]*>/, ""))

  def data_of(markup) = markup[:inline_keyboard].flatten.map { |button| button[:callback_data] }
  def texts_of(markup) = markup[:inline_keyboard].flatten.map { |button| button[:text] }
  def discovery_codes(screen) = data_of(screen.fetch(:reply_markup)).grep(/\Awv:/).map { |data| data.delete_prefix("wv:") }

  def test_overview_keeps_candidates_separate
    service, telegram = alerts(tracking_lab(CODE, code_of(1), code_of(2)), [user(1)])
    service.show_watch_list(list_message)

    sent = telegram.screens.last
    assert_equal "📋 Підписки: 3 з 20", list_title(sent[:text])
    assert_equal [CODE, code_of(1), code_of(2)], followed_links_of(sent[:text])
    refute_includes sent[:text], "Top3"
    assert_includes sent[:text], %(2. 🔗 <a href="https://t.me/#{BOT}?start=watch_#{code_of(1)}">Kelcrypto (mine)</a>)
    assert_equal ["wf", "wc:#{revision_of(CODE, code_of(1), code_of(2))}", "wg", "bank:screening"], data_of(sent[:reply_markup])
    assert_equal "HTML", sent[:parse_mode]
    assert_equal({ is_disabled: true }, sent[:link_preview_options], "a list of links grows no preview card")
  end

  def test_watch_list_replaces_each_refused_candidate_and_reoffers_them_after_the_cooldown
    lab = tracking_lab
    telegram = BudgetTelegram.new
    now = Time.utc(2026, 12, 5)
    service = Bot::LeadWatchAlerts.new(trading_lab_api: lab, market_api: FakeMarket.new([user(1)]),
                                       telegram_api: telegram, bot_username: BOT, clock: -> { now })
    lab.define_singleton_method(:watch_subscribe) do |owner:, unique_code:, label:|
      raise Bot::TradingLabAPI::JobError.new(422, "trader_unobservable") if unique_code.to_i(16) <= 3

      @followed << unique_code
    end
    service.show_watch_list(list_message)

    (1..3).each do |id|
      code = code_of(id)
      service.handle_action(callback("wr:#{code}"), "r", code)
      expected = ((id + 1)..(id + 3)).map { |next_id| code_of(next_id) }
      assert_equal expected, discovery_codes(telegram.edits.last)
    end
    assert_empty lab.followed

    code = code_of(4)
    service.handle_action(callback("wr:#{code}"), "r", code)
    assert_equal [code], lab.followed
    now += Bot::LeadWatchAlerts::UNAVAILABLE_TRADER_TTL_SECONDS
    service.handle_action(callback("wf"), "f", nil)
    assert_equal (1..3).map { |id| code_of(id) }, discovery_codes(telegram.edits.last)
  end

  def test_watch_list_names_each_followed_trader_with_the_verdict_and_reads_each_record_once_a_minute
    lab = tracking_lab(CODE, code_of(1))
    lab.scorecards[CODE] = lab.scorecard("rarely_misses")
    lab.scorecards[code_of(1)] = lab.scorecard("not_copyable", bound: "0.4", average: "-0.004")
    service, telegram = alerts(lab, [user(1)])
    service.show_watch_list(list_message)
    service.show_watch_list(list_message)

    lines = visible(telegram.screens.first[:text]).lines.map(&:chomp)
    assert_includes lines, "1. 🔗 Kelcrypto (mine) — 🟢 рідко промазує · 34 угоди · влучання не менше 58.01% · середній +0.8% на угоду"
    assert_includes lines, "2. 🔗 Kelcrypto (mine) — 🔴 не копіюється · підписник у мінусі · 34 угоди · влучання не менше 40% · середній −0.4% на угоду"
    assert_equal 2, lab.scorecard_reads.size, "the second screen reuses what was just read"
  end

  def test_watch_list_without_records_is_the_same_screen_as_before
    lab = tracking_lab(CODE)
    lab.scorecard_failure = Bot::TradingLabAPI::Error.new("down")
    service, telegram = alerts(lab, [user(1)])
    service.show_watch_list(list_message)

    refute_includes telegram.screens.last[:text], "•"
    assert_equal "📋 Підписки: 1 з 20", list_title(telegram.screens.last[:text])
  end

  def test_watch_list_command_puts_a_fresh_list_at_the_bottom_and_removes_the_old_one
    lab = tracking_lab(code_of(1))
    service, telegram = alerts(lab, [user(1), user(2)])
    service.show_watch_list(list_message)
    service.handle_action(callback("wr:#{code_of(2)}"), "r", code_of(2))
    service.show_watch_list(list_message)
    service.show_watch_list(list_message)
    service.show_watch_list(list_message(from: 2))

    assert_equal [1, 1, 1, 2], telegram.sent.map { |message| message[:chat_id] }
    assert_equal [55, 56], telegram.deleted.map { |message| message[:message_id] }
    assert_equal 5, telegram.edits.size, "each command fills its own loading message; the press edits in place"
    assert(telegram.sent.all? { |message| message[:text].end_with?("Завантаження підписок…") }, "a command answers with loading first")
    assert_includes telegram.screens[2][:text], "Підписки: 2 з 20"
  end

  def test_watch_and_watch_list_replace_the_same_panel_and_keep_the_bank
    lab = FakeLab.new
    lab.define_singleton_method(:leaders) { |options:| { "traders" => [{ "unique_code" => CODE, "nickname" => "Trader" }] } }
    Dir.mktmpdir do |dir|
      service, telegram = alerts(lab, [user(1)], list_state_dir: dir)
      service.show_bank(bank_message)
      legacy_store = PStore.new(File.join(dir, "1.pstore"))
      legacy_store.transaction { legacy_store[owner(1)] = 54 }

      service.show_watch_menu(list_message)
      service.show_watch_list(list_message)
      service.show_watch_menu(list_message)
      service.handle_action(callback("wd:#{CODE}").tap { _1["message"]["message_id"] = 57 }, "d", CODE)

      assert_equal [54, 56, 57], telegram.deleted.map { |message| message[:message_id] }
      assert_equal 4, telegram.sent.size
      assert_includes telegram.answers.last, "/watch_list"
      assert_empty lab.calls
    end
  end

  def test_watch_list_command_still_answers_when_the_old_list_cannot_be_removed
    service, telegram = alerts(tracking_lab(code_of(1)), [user(1)])
    service.show_watch_list(list_message)
    telegram.delete_failure = Bot::TelegramAPI::Error.new("Bad Request: message can't be deleted")
    service.show_watch_list(list_message)

    assert_equal 2, telegram.sent.size
  end

  def test_a_press_on_the_new_list_edits_it_and_the_old_buttons_are_ignored
    lab = tracking_lab(code_of(1))
    service, telegram = alerts(lab, [user(1)])
    service.show_watch_list(list_message)
    service.show_watch_list(list_message)
    service.handle_action(callback("wd:#{code_of(1)}"), "d", code_of(1))

    assert_empty lab.calls, "a press on the replaced list changes nothing"
    assert_equal [55], telegram.deleted.map { |message| message[:message_id] }
  end

  def test_watch_menu_changes_refresh_the_existing_list_after_restart
    Dir.mktmpdir do |directory|
      lab = tracking_lab(code_of(1))
      service, telegram = alerts(lab, [user(1)], list_state_dir: directory)
      service.show_watch_list(list_message)
      # The action originates from a separate /watch menu message.
      menu_id = telegram.send_message(chat_id: 1, text: "Trader menu").fetch("message_id")
      restarted, _ = alerts(lab, [user(1)], telegram, list_state_dir: directory, undo_seconds: 0)
      trader = code_of(2)

      %w[s u].each do |action|
        press = callback("w#{action}:#{trader}")
        press.fetch("message")["message_id"] = menu_id
        restarted.handle_action(press, action, trader)
      end

      restarted.await_transitions
      assert_equal 2, telegram.sent.size
      list_edits = telegram.edits.select { |edit| edit[:message_id] == 55 }
      # The first edit fills the loading message; the follow then refreshes that same list.
      assert_equal ["📋 Підписки: 1 з 20", "📋 Підписки: 2 з 20"], list_edits.map { |edit| list_title(edit[:text]) }
      assert_includes followed_links_of(list_edits.last[:text]), trader
      # The unfollow turns the menu message into the list and the older list goes.
      final = telegram.edits.select { |edit| edit[:message_id] == menu_id }.last
      assert_equal "📋 Підписки: 1 з 20", list_title(final[:text])
      refute_includes followed_links_of(final[:text]), trader
      assert_equal [55], telegram.deleted.map { |item| item[:message_id] }
      assert_equal [[:subscribe, owner(1), trader], [:unsubscribe, owner(1), trader]],
                   lab.calls.map { |call| call.take(3) }
    end
  end

  def test_watch_list_command_after_a_bot_restart_still_removes_the_previous_list
    Dir.mktmpdir do |directory|
      lab = tracking_lab(code_of(1))
      service, telegram = alerts(lab, [user(1)], list_state_dir: directory)
      service.show_watch_list(list_message)

      restarted, _ = alerts(lab, [user(1)], telegram, list_state_dir: directory)
      restarted.show_watch_list(list_message)

      assert_equal 2, telegram.sent.size
      assert_equal [55], telegram.deleted.map { |message| message[:message_id] }
    end
  end

  def test_watch_list_keeps_the_old_list_when_the_new_one_cannot_be_sent
    service, telegram = alerts(tracking_lab(code_of(1)), [user(1)])
    service.show_watch_list(list_message)
    telegram.failure = Bot::TelegramAPI::Error.new("Too Many Requests")

    assert_raises(Bot::TelegramAPI::Error) { service.show_watch_list(list_message) }
    assert_empty telegram.deleted
    telegram.failure = nil
    service.show_watch_list(list_message)
    assert_equal [55], telegram.deleted.map { |message| message[:message_id] }
  end

  def test_following_one_of_the_best_moves_it_up_and_the_next_best_takes_its_place
    lab = tracking_lab(code_of(1))
    service, telegram = alerts(lab, [user(1)])
    service.handle_action(callback("wr:#{code_of(2)}"), "r", code_of(2))

    assert_equal :subscribe, lab.calls.last.first
    markup = telegram.edits.last[:reply_markup]
    assert_includes telegram.edits.last[:text], "OKX"
    assert_equal [code_of(3), code_of(4), code_of(5)], discovery_codes(telegram.edits.last)
    assert_equal [3, 4, 5].flat_map { |id| ["wv:#{code_of(id)}", "wr:#{code_of(id)}", "wm:#{code_of(id)}"] } + ["wb"], data_of(markup)
    assert_includes telegram.edits.last[:text], "Підписки: 2 з 20"
  end

  def test_candidate_card_opens_via_bot_callback_without_a_start_link_or_subscription
    lab = tracking_lab
    service, telegram = alerts(lab, [user(1)])
    bot = Bot::Bot.new(market_api: FakeMarket.new([]), telegram_api: telegram, lead_watch: service)
    service.show_watch_list(list_message)
    bot.handle("callback_query" => callback("wf"))

    discovery = telegram.screens.last
    refute_includes discovery[:text], "?start="
    code = discovery_codes(discovery).first
    assert code
    bot.handle("callback_query" => callback("wv:#{code}"))

    assert_includes telegram.screens.last[:text], "/watch #{code}"
    assert_includes data_of(telegram.screens.last.fetch(:reply_markup)), "ws:#{code}"
    assert_empty lab.followed
    refute_includes lab.calls.map(&:first), :subscribe
  end

  def test_hiding_a_candidate_replaces_it_using_shared_account_preferences
    lab = tracking_lab
    service, telegram = alerts(lab, [user(1), user(2)])
    bot = Bot::Bot.new(market_api: FakeMarket.new([]), telegram_api: telegram, lead_watch: service)
    service.show_watch_list(list_message)
    bot.handle("callback_query" => callback("wf"))
    first = code_of(1)
    assert_includes data_of(telegram.screens.last[:reply_markup]), "wm:#{first}"
    bot.handle("callback_query" => callback("wm:#{first}"))
    assert_equal [2, 3, 4].map { |id| code_of(id) }, discovery_codes(telegram.screens.last)
    assert_includes telegram.screens.last[:text], "Сховано на 7 днів"
    assert_equal 1, telegram.sent.size, "hiding only edits the discovery message"
    assert_empty lab.followed

    fresh, fresh_telegram = alerts(lab, [user(1), user(2)])
    fresh.handle_action(callback("wf"), "f", nil)
    assert_equal [2, 3, 4].map { |id| code_of(id) }, discovery_codes(fresh_telegram.edits.last)
    fresh.handle_action(callback("wf", from: 2), "f", nil)
    assert_equal [1, 2, 3].map { |id| code_of(id) }, discovery_codes(fresh_telegram.edits.last)
  end

  def test_hidden_list_restores_an_individual_trader_without_subscribing
    lab = tracking_lab
    service, telegram = alerts(lab, [user(1)])
    bot = Bot::Bot.new(market_api: FakeMarket.new([]), telegram_api: telegram, lead_watch: service)
    first = code_of(1)
    second = code_of(2)
    lab.hide_recommendation(owner: owner(1), unique_code: first, label: "First")
    lab.hide_recommendation(owner: owner(1), unique_code: second, label: "Second")
    service.show_watch_list(list_message)
    bot.handle("callback_query" => callback("wg"))
    assert_includes telegram.screens.last[:text], "First · приховано до 2026-12-22 10:00 UTC"
    assert_includes data_of(telegram.screens.last[:reply_markup]), "wj:#{first}"
    bot.handle("callback_query" => callback("wj:#{first}"))
    refute_includes telegram.screens.last[:text], "First"
    assert_includes telegram.screens.last[:text], "Second"
    assert_empty lab.followed

    bot.handle("callback_query" => callback("wb"))
    bot.handle("callback_query" => callback("wf"))
    assert_equal [1, 3, 4].map { |id| code_of(id) }, discovery_codes(telegram.screens.last)
    assert_equal 1, telegram.sent.size
  end

  def test_restoring_keeps_the_page_that_held_the_trader
    lab = tracking_lab
    service, telegram = alerts(lab, [user(1)])
    bot = Bot::Bot.new(market_api: FakeMarket.new([]), telegram_api: telegram, lead_watch: service)
    (1..17).to_a.reverse_each { |id| lab.hide_recommendation(owner: owner(1), unique_code: code_of(id), label: "Hidden #{id}") }
    service.show_watch_list(list_message)
    bot.handle("callback_query" => callback("wg:1"))
    assert_includes telegram.screens.last[:text], "2/3"
    assert_includes data_of(telegram.screens.last[:reply_markup]), "wj:#{code_of(9)}"
    bot.handle("callback_query" => callback("wj:#{code_of(9)}"))
    screen = telegram.screens.last
    assert_includes screen[:text], "2/2"
    refute_includes screen[:text], "Hidden 9 ·"
    assert_equal (10..17).map { |id| "wj:#{code_of(id)}" }, data_of(screen[:reply_markup]).grep(/\Awj:/)
  end

  def test_a_restore_whose_list_cannot_be_reread_still_says_it_restored
    lab = tracking_lab
    service, telegram = alerts(lab, [user(1)])
    bot = Bot::Bot.new(market_api: FakeMarket.new([]), telegram_api: telegram, lead_watch: service)
    lab.hide_recommendation(owner: owner(1), unique_code: code_of(1), label: "First")
    service.show_watch_list(list_message)
    bot.handle("callback_query" => callback("wg"))
    lab.recommendation_hides_failure = Bot::TradingLabAPI::Error.new("down")
    bot.handle("callback_query" => callback("wj:#{code_of(1)}"))
    screen = telegram.screens.last
    refute_includes screen[:text], "First"
    assert_includes screen[:text], "Знову може з’явитися в рекомендаціях."
    assert_equal %w[wg wb], data_of(screen[:reply_markup])
    assert_equal "Знову може з’явитися в рекомендаціях.", telegram.answers.last
  end

  def test_hiding_past_the_lab_limit_explains_it
    lab = tracking_lab
    lab.hide_failure = Bot::TradingLabAPI::JobError.new(409, "recommendation_hide_limit")
    service, telegram = alerts(lab, [user(1)])
    bot = Bot::Bot.new(market_api: FakeMarket.new([]), telegram_api: telegram, lead_watch: service)
    service.show_watch_list(list_message)
    bot.handle("callback_query" => callback("wf"))
    bot.handle("callback_query" => callback("wm:#{code_of(1)}"))
    assert_equal "Приховано вже 200 трейдерів. Поверніть когось, щоб сховати іншого.", telegram.answers.last
  end

  def test_discovery_does_not_offer_unfiltered_candidates_when_shared_hides_are_unavailable
    lab = tracking_lab
    lab.recommendation_hides_failure = Bot::TradingLabAPI::Error.new("down")
    service, telegram = alerts(lab, [user(1)])
    service.show_watch_list(list_message)
    service.handle_action(callback("wf"), "f", nil)

    assert_empty discovery_codes(telegram.screens.last)
    assert_includes telegram.screens.last[:text], "Спробуйте ще раз"
  end

  def test_a_trader_card_offers_follow_and_hide_and_restores_in_place
    lab = tracking_lab
    service, telegram = alerts(lab, [user(1)])
    bot = Bot::Bot.new(market_api: FakeMarket.new([]), telegram_api: telegram, lead_watch: service)
    code = code_of(1)
    bot.handle("callback_query" => callback("wv:#{code}"))
    card = telegram.screens.last
    assert_equal [["ws:#{code}", "wx:#{code}"]], card.fetch(:reply_markup)[:inline_keyboard].map { |row| row.map { |item| item[:callback_data] } },
                 "Follow and Hide share one row"
    assert_equal %w[Підписатися Сховати], texts_of(card[:reply_markup])

    bot.handle("callback_query" => callback("wx:#{code}"))
    assert_equal [code], lab.recommendation_hides(owner: owner(1)).map { |row| row["unique_code"] }
    assert_includes telegram.screens.last[:text], "Сховано на 7 днів."
    assert_equal ["ws:#{code}", "wo:#{code}"], data_of(telegram.screens.last[:reply_markup])
    assert_equal "Сховано на 7 днів.", telegram.answers.last
    assert_empty lab.followed, "hiding never subscribes"

    bot.handle("callback_query" => callback("wv:#{code}"))
    assert_equal ["ws:#{code}", "wo:#{code}"], data_of(telegram.screens.last[:reply_markup]), "a reopened card knows it is hidden"

    bot.handle("callback_query" => callback("wo:#{code}"))
    assert_empty lab.recommendation_hides(owner: owner(1))
    assert_includes telegram.edits.last[:text], "Знову може з’явитися в рекомендаціях."
    assert_equal ["ws:#{code}", "wx:#{code}"], data_of(telegram.edits.last[:reply_markup])
    assert_empty lab.followed
  end

  def test_a_card_hide_survives_a_lost_acknowledgement
    lab = tracking_lab
    service, telegram = alerts(lab, [user(1)])
    code = code_of(1)
    service.handle_action(callback("wv:#{code}"), "v", code)
    telegram.define_singleton_method(:answer_callback_query) do |callback_query_id:, text: nil|
      raise Bot::TelegramAPI::Error, "Bad Request: query is too old and response timeout expired"
    end

    service.handle_action(callback("wx:#{code}"), "x", code)

    assert_equal [code], lab.recommendation_hides(owner: owner(1)).map { |row| row["unique_code"] }
    assert_equal ["ws:#{code}", "wo:#{code}"], data_of(telegram.edits.last[:reply_markup]), "the card shows the hide that was stored"
    assert_includes telegram.edits.last[:text], "Сховано на 7 днів."
  end

  def test_hiding_from_a_candidate_card_redraws_the_open_discovery_and_hidden_screens
    lab = tracking_lab
    service, telegram = alerts(lab, [user(1)])
    service.show_watch_list(list_message)
    panel = telegram.sent.size + 54
    on = ->(data, message_id) { callback(data).tap { |value| value["message"]["message_id"] = message_id } }
    service.handle_action(on.call("wf", panel), "f", nil)
    code = discovery_codes(telegram.screens[panel - 55]).first
    refute_nil code

    service.handle_action(on.call("wv:#{code}", panel), "v", code)
    card = telegram.sent.size + 54
    refute_equal panel, card, "the candidate card is its own message"
    service.handle_action(on.call("wx:#{code}", card), "x", code)

    shown = telegram.screens[panel - 55]
    refute_includes discovery_codes(shown), code, "the open discovery stops offering the hidden trader"
    assert_equal 3, discovery_codes(shown).size, "the next candidate takes its place"
    assert_equal ["ws:#{code}", "wo:#{code}"], data_of(telegram.screens[card - 55][:reply_markup])
    assert_empty lab.followed

    service.handle_action(on.call("wg", panel), "g", "0")
    assert_equal ["wj:#{code}", "wb"], data_of(telegram.screens[panel - 55][:reply_markup])
    service.handle_action(on.call("wo:#{code}", card), "o", code)
    assert_equal ["wb"], data_of(telegram.screens[panel - 55][:reply_markup]), "the open hidden list drops the restored trader"
    assert_empty lab.followed
  end

  def test_card_hide_and_restore_refresh_the_panel_even_if_the_card_cannot_be_edited
    lab = tracking_lab
    service, telegram = alerts(lab, [user(1)])
    service.show_watch_list(list_message)
    panel = telegram.sent.size + 54
    on = ->(data, id) { callback(data).tap { |value| value["message"]["message_id"] = id } }
    service.handle_action(on.call("wf", panel), "f", nil)
    code = discovery_codes(telegram.screens[panel - 55]).first
    service.handle_action(on.call("wv:#{code}", panel), "v", code)
    card = telegram.sent.size + 54
    telegram.define_singleton_method(:edit_message_text) do |**options|
      raise Bot::TelegramAPI::Error, "message to edit not found" if options[:message_id] == card

      super(**options)
    end

    service.handle_action(on.call("wx:#{code}", card), "x", code)
    assert_equal [code], lab.recommendation_hides(owner: owner(1)).map { |row| row["unique_code"] }
    refute_includes discovery_codes(telegram.screens[panel - 55]), code
    assert_equal 3, discovery_codes(telegram.screens[panel - 55]).size

    service.handle_action(on.call("wg", panel), "g", "0")
    service.handle_action(on.call("wo:#{code}", card), "o", code)
    assert_empty lab.recommendation_hides(owner: owner(1))
    assert_equal ["wb"], data_of(telegram.screens[panel - 55][:reply_markup])
    assert_empty lab.followed
  end

  def test_confirmed_card_hide_and_restore_survive_a_failed_subscription_read
    lab = tracking_lab
    service, telegram = alerts(lab, [user(1)])
    code = code_of(1)
    service.handle_action(callback("wv:#{code}"), "v", code)
    lab.define_singleton_method(:watch_subscriptions) do |owner:|
      raise Bot::TradingLabAPI::Error, "subscriptions unavailable"
    end

    service.handle_action(callback("wx:#{code}"), "x", code)
    assert_equal [code], lab.recommendation_hides(owner: owner(1)).map { |row| row["unique_code"] }
    assert_includes telegram.edits.last[:text], "Сховано на 7 днів."
    assert_equal ["ws:#{code}", "wo:#{code}"], data_of(telegram.edits.last[:reply_markup])

    service.handle_action(callback("wo:#{code}"), "o", code)
    assert_empty lab.recommendation_hides(owner: owner(1))
    assert_equal ["ws:#{code}", "wx:#{code}"], data_of(telegram.edits.last[:reply_markup])
  end

  def test_card_hide_does_not_reopen_discovery_after_subscription_refresh
    [true, false].each do |from_card|
      lab = tracking_lab
      service, telegram = alerts(lab, [user(1)])
      service.show_watch_list(list_message)
      panel = telegram.sent.size + 54
      on = ->(data, id) { callback(data).tap { |value| value["message"]["message_id"] = id } }
      service.handle_action(on.call("wf", panel), "f", nil)
      first, second = discovery_codes(telegram.screens[panel - 55])
      service.handle_action(on.call("wv:#{first}", panel), "v", first)
      first_card = telegram.sent.size + 54
      service.handle_action(on.call("wv:#{second}", panel), "v", second)
      second_card = telegram.sent.size + 54

      follow = on.call("ws:#{first}", first_card)
      follow["message"]["text"] = telegram.screens[first_card - 55][:text] if from_card
      service.handle_action(follow, "s", first)
      before = telegram.screens[panel - 55]
      assert_includes data_of(before[:reply_markup]), "wg"
      assert_empty discovery_codes(before)
      service.handle_action(on.call("wx:#{second}", second_card), "x", second)

      assert_equal before, telegram.screens[panel - 55], "the visible subscription screen stays open"
      assert_equal [first], lab.followed
      assert_equal [second], lab.recommendation_hides(owner: owner(1)).map { |row| row["unique_code"] }
    end
  end

  def test_a_failed_subscription_panel_redraw_keeps_discovery_metadata
    lab = tracking_lab
    service, telegram = alerts(lab, [user(1)])
    service.show_watch_list(list_message)
    panel = telegram.sent.size + 54
    on = ->(data, id) { callback(data).tap { |value| value["message"]["message_id"] = id } }
    service.handle_action(on.call("wf", panel), "f", nil)
    first, second = discovery_codes(telegram.screens[panel - 55])
    service.handle_action(on.call("wv:#{first}", panel), "v", first)
    first_card = telegram.sent.size + 54
    service.handle_action(on.call("wv:#{second}", panel), "v", second)
    second_card = telegram.sent.size + 54
    fail_panel = true
    telegram.define_singleton_method(:edit_message_text) do |**options|
      raise Bot::TelegramAPI::Error, "timeout" if fail_panel && options[:message_id] == panel

      super(**options)
    end
    follow = on.call("ws:#{first}", first_card)
    follow["message"]["text"] = telegram.screens[first_card - 55][:text]
    service.handle_action(follow, "s", first)
    assert_includes discovery_codes(telegram.screens[panel - 55]), first

    fail_panel = false
    service.handle_action(on.call("wx:#{second}", second_card), "x", second)
    shown = discovery_codes(telegram.screens[panel - 55])
    assert_equal 3, shown.size
    refute_includes shown, first
    refute_includes shown, second
  end

  def test_card_hide_write_and_render_are_serialized_with_restore
    lab = tracking_lab
    service, telegram = alerts(lab, [user(1)])
    code = code_of(1)
    service.handle_action(callback("wv:#{code}"), "v", code)
    rendering = Queue.new
    release = Queue.new
    telegram.define_singleton_method(:edit_message_text) do |**options|
      if options[:text].include?("Сховано на 7 днів.")
        rendering << true
        raise "hide render was not released" unless release.pop(timeout: 5)
      end
      super(**options)
    end
    hide = Thread.new { service.handle_action(callback("wx:#{code}"), "x", code) }
    assert rendering.pop(timeout: 5), "hide has written the preference and reached its edit"
    restore = Thread.new { service.handle_action(callback("wo:#{code}"), "o", code) }
    # Restore must be blocked on the same lock until the first card edit completes.
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
    until restore.status == "sleep" || !restore.alive? || Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
      Thread.pass
    end
    assert_equal "sleep", restore.status
    assert_equal [code], lab.recommendation_hides(owner: owner(1)).map { |row| row["unique_code"] }
    release << true
    hide.value
    restore.value
    assert_empty lab.recommendation_hides(owner: owner(1))
    assert_equal ["ws:#{code}", "wx:#{code}"], data_of(telegram.edits.last[:reply_markup])
  ensure
    release << true if release && hide&.alive?
    hide&.join
    restore&.join
  end

  def test_a_lost_discovery_acknowledgement_does_not_lose_the_screen_binding
    lab = tracking_lab
    service, telegram = alerts(lab, [user(1)])
    service.show_watch_list(list_message)
    panel = telegram.sent.size + 54
    on = ->(data, id) { callback(data).tap { |value| value["message"]["message_id"] = id } }
    telegram.define_singleton_method(:answer_callback_query) do |callback_query_id:, text: nil|
      raise Bot::TelegramAPI::Error, "expired" if callback_query_id == "cb-wf"

      super(callback_query_id: callback_query_id, text: text)
    end
    service.handle_action(on.call("wf", panel), "f", nil)
    code = discovery_codes(telegram.screens[panel - 55]).first
    service.handle_action(on.call("wv:#{code}", panel), "v", code)
    card = telegram.sent.size + 54
    service.handle_action(on.call("wx:#{code}", card), "x", code)

    refute_includes discovery_codes(telegram.screens[panel - 55]), code
    assert_equal 3, discovery_codes(telegram.screens[panel - 55]).size
  end

  def test_a_card_still_offers_hide_when_hides_cannot_be_read
    lab = tracking_lab
    lab.recommendation_hides_failure = Bot::TradingLabAPI::Error.new("down")
    service, telegram = alerts(lab, [user(1)])
    service.handle_action(callback("wv:#{code_of(1)}"), "v", code_of(1))
    assert_equal ["ws:#{code_of(1)}", "wx:#{code_of(1)}"], data_of(telegram.screens.last[:reply_markup])
  end

  def test_duplicate_discovery_taps_write_once
    lab = tracking_lab
    service, telegram = alerts(lab, [user(1)])
    service.show_watch_list(list_message)
    service.handle_action(callback("wf"), "f", nil)
    2.times { service.handle_action(callback("wr:#{CODE}"), "r", CODE) }
    assert_equal 1, lab.calls.count { |call| call.first == :subscribe }
    assert_includes telegram.edits.last[:text], "Підписки: 1 з 20"
  end

  def test_discovery_refreshes_capacity_when_another_client_fills_the_last_slot
    lab = tracking_lab(*(1..19).map { |i| code_of(i) })
    lab.define_singleton_method(:watch_subscribe) do |owner:, unique_code:, label:|
      @followed << CODE
      raise Bot::TradingLabAPI::JobError.new(409, "subscription_limit")
    end
    service, telegram = alerts(lab, [user(1)])
    service.show_watch_list(list_message)
    service.handle_action(callback("wr:#{code_of(20)}"), "r", code_of(20))
    assert_includes telegram.edits.last[:text], "Підписки: 20 з 20"
    assert_equal ["wb"], data_of(telegram.edits.last[:reply_markup])
    service.handle_action(callback("wr:#{code_of(20)}"), "r", code_of(20))
    assert_equal 20, lab.followed.size
  end

  def test_discovery_distinguishes_no_candidates_from_a_failed_read
    lab = tracking_lab
    service, telegram = alerts(lab, [user(1)])
    service.show_watch_list(list_message)
    lab.define_singleton_method(:leaders) { |options:| { "traders" => [] } }
    service.handle_action(callback("wf"), "f", nil)
    assert_includes telegram.edits.last[:text], "Немає нових кандидатів"
    lab.define_singleton_method(:leaders) { |options:| raise Bot::TradingLabAPI::Error }
    service.handle_action(callback("wf"), "f", nil)
    assert_includes telegram.edits.last[:text], "Спробуйте ще раз"
    assert_equal %w[wf wb], data_of(telegram.edits.last[:reply_markup])
  end

  def test_three_are_offered_while_any_place_is_free_and_none_once_the_limit_is_reached
    nineteen = (1..19).map { |i| code_of(i) }
    service, telegram = alerts(tracking_lab(*nineteen), [user(1)])
    service.show_watch_list(list_message)
    service.handle_action(callback("wf"), "f", nil)
    offered = discovery_codes(telegram.screens.last)
    assert_equal [code_of(20), code_of(21), code_of(22)], offered, "one place left, still three to choose from"

    # Following any one fills the last place, so the other two disappear.
    service.handle_action(callback("wr:#{offered[1]}"), "r", offered[1])
    after = discovery_codes(telegram.edits.last)
    assert_empty after
    refute_includes telegram.edits.last[:text], "⭐"
    assert_includes telegram.edits.last[:text], "Досягнуто ліміту підписок"

    service, telegram = alerts(tracking_lab(*nineteen, code_of(20)), [user(1)])
    service.show_watch_list(list_message)
    assert_equal nineteen + [code_of(20)], links_of(telegram.screens.last[:text]), "at the limit nobody else is offered"
    refute_includes telegram.screens.last[:text], "⭐"
    assert_includes telegram.screens.last[:text], "Досягнуто ліміту підписок"
  end

  def test_empty_overview_offers_discovery_to_brokers_only
    service, telegram = alerts(tracking_lab, [user(1), user(2, role: "client")])
    service.show_watch_list(list_message)
    assert_includes telegram.screens.last[:text], "Ви ще ні за ким не стежите"
    assert_empty links_of(telegram.screens.last[:text])
    assert_equal %w[wf wg bank:screening], data_of(telegram.screens.last[:reply_markup]), "no one to unfollow all"
    service.show_watch_list(list_message(from: 2))
    assert_equal "Стеження за трейдерами доступне брокерам.", telegram.screens.last[:text]
  end

  NOW = Time.utc(2026, 12, 1, 12, 0, 0)

  def activity(code, position: nil, windows: { "7d" => "-0.0182", "30d" => "0.8255", "90d" => "0.5473" })
    { "unique_code" => code, "last_position" => position,
      "windows" => windows && windows.transform_values { |ratio| { "pnl" => "1", "pnl_ratio" => ratio } }, "unavailable" => {} }
  end

  def position(opened_at, pnl, status: "closed")
    { "instrument" => "BTC-USDT-SWAP", "side" => "long", "status" => status, "opened_at" => opened_at, "closed_at" => nil,
      "pnl_usdt" => pnl, "pnl_ratio" => "0.1" }
  end

  def timed_alerts(lab, users)
    telegram = FakeTelegram.new
    [Bot::LeadWatchAlerts.new(trading_lab_api: lab, market_api: FakeMarket.new(users), telegram_api: telegram,
                              web_app_url: "https://market.example/webapp/", bot_username: BOT, clock: -> { NOW }), telegram]
  end

  def test_each_followed_trader_shows_his_latest_bet_with_its_result_and_his_7_30_and_90_day_return
    lab = tracking_lab(CODE)
    lab.activities = { CODE => activity(CODE, position: position("2026-11-29T12:00:00.000Z", "-12.456")) }
    service, telegram = timed_alerts(lab, [user(1)])
    service.show_watch_list(list_message)

    lines = telegram.screens.first[:text].lines.map(&:chomp)
    assert_includes lines, "   Остання ставка: BTC-USDT-SWAP LONG · 2 дн тому · −12.46 USDT"
    assert_includes lines, "   7 дн −1.82% · 30 дн +82.55% · 90 дн +54.73%"
  end

  def test_an_open_bet_is_shown_with_its_running_result_and_hours_when_it_is_recent
    lab = tracking_lab(CODE)
    lab.activities = { CODE => activity(CODE, position: position("2026-12-01T09:00:00.000Z", "4.2", status: "open")) }
    service, telegram = timed_alerts(lab, [user(1)])
    service.show_watch_list(list_message)

    assert_includes telegram.screens.first[:text], "Остання ставка: BTC-USDT-SWAP LONG · 3 год тому · відкрита, зараз +4.2 USDT"
  end

  def test_followed_traders_are_ranked_by_weekly_return_and_ties_keep_subscription_order
    lab = tracking_lab(CODE, code_of(1), code_of(2))
    lab.activities = {
      CODE => activity(CODE, windows: { "7d" => "0.01" }),
      code_of(1) => activity(code_of(1), windows: { "7d" => "0.30" }),
      code_of(2) => activity(code_of(2), windows: { "7d" => "0.01" })
    }
    service, telegram = timed_alerts(lab, [user(1)])
    service.show_watch_list(list_message)

    assert_equal [code_of(1), CODE, code_of(2)], followed_links_of(telegram.screens.last[:text])
    assert_includes telegram.screens.last[:text], "Рейтинг підписок: дохідність за 7 днів."
  end

  def test_the_daily_refresh_edits_each_list_once_per_utc_day
    Dir.mktmpdir do |directory|
      now = NOW
      lab = tracking_lab(CODE)
      telegram = FakeTelegram.new
      service = Bot::LeadWatchAlerts.new(trading_lab_api: lab, market_api: FakeMarket.new([user(1, chat: "1")]), telegram_api: telegram,
                                         web_app_url: "https://market.example/webapp/", bot_username: BOT,
                                         list_state_dir: directory, clock: -> { now })
      service.show_watch_list(list_message)
      edits = telegram.edits.size

      service.send(:refresh_daily_watch_lists)
      assert_equal edits, telegram.edits.size, "a list drawn today is not redrawn today"

      now += 24 * 3600
      service.send(:refresh_daily_watch_lists)
      assert_equal edits + 1, telegram.edits.size, "the next day the same message is refreshed in place"
      service.send(:refresh_daily_watch_lists)
      assert_equal edits + 1, telegram.edits.size, "and only once"
    end
  end

  def test_offered_traders_show_the_latest_bet_and_cost_one_read_each_without_windows
    lab = tracking_lab(CODE)
    lab.activities = { code_of(1) => activity(code_of(1), position: position("2026-11-30T12:00:00.000Z", "0.5")) }
    service, telegram = timed_alerts(lab, [user(1)])
    service.show_watch_list(list_message)

    service.handle_action(callback("wf"), "f", nil)
    assert_includes telegram.screens.first[:text], "   90 дн +150% · остання ставка 1 дн тому (+0.5 USDT)"
    assert_equal [true], lab.activity_calls.select { |code, _| code == CODE }.map(&:last)
    assert(lab.activity_calls.reject { |code, _| code == CODE }.all? { |_, windows| windows == false })
  end

  def test_a_trader_whose_activity_cannot_be_read_is_still_listed_without_it
    lab = tracking_lab(CODE)
    lab.activity_failure = Bot::TradingLabAPI::Error.new("down")
    service, telegram = timed_alerts(lab, [user(1)])
    service.show_watch_list(list_message)

    text = telegram.screens.first[:text]
    assert_includes visible(text), "1. 🔗 Kelcrypto (mine)"
    refute_includes text, "Остання ставка"
    assert_equal [CODE], followed_links_of(text)
  end

  def test_the_share_of_winning_trades_is_shown_for_followed_and_offered_traders
    lab = tracking_lab(CODE)
    lab.activities = { CODE => activity(CODE).merge("recent_results" => { "closed" => 99, "wins" => 81, "win_rate" => "0.8182" }),
                       code_of(1) => activity(code_of(1), position: position("2026-11-30T12:00:00.000Z", "0.5"))
                                       .merge("recent_results" => { "closed" => 10, "wins" => 6, "win_rate" => "0.6" }) }
    service, telegram = timed_alerts(lab, [user(1)])
    service.show_watch_list(list_message)

    text = telegram.screens.first[:text]
    assert_includes text, "   Вдалих угод: 81.82% (81 з 99)"
    service.handle_action(callback("wf"), "f", nil)
    assert_includes telegram.edits.last[:text], "   90 дн +150% · вдалих угод 60% · остання ставка 1 дн тому (+0.5 USDT)"
  end

  def test_a_trader_without_closed_positions_shows_no_winning_share
    lab = tracking_lab(CODE)
    lab.activities = { CODE => activity(CODE).merge("recent_results" => { "closed" => 0, "wins" => 0, "win_rate" => nil }) }
    service, telegram = timed_alerts(lab, [user(1)])
    service.show_watch_list(list_message)

    refute_includes telegram.screens.first[:text], "Вдалих угод"
  end

  def test_any_failure_reading_a_traders_activity_leaves_the_list_working
    lab = tracking_lab(CODE)
    lab.activity_failure = URI::InvalidComponentError.new("bad component")
    service, telegram = timed_alerts(lab, [user(1)])
    $stderr.stub(:write, nil) { service.show_watch_list(list_message) }

    assert_equal 1, telegram.sent.size, "the command still answers"
    assert_includes visible(telegram.screens.first[:text]), "1. 🔗 Kelcrypto (mine)"
  end

  def test_a_long_list_drops_detail_before_it_would_pass_telegrams_limit
    codes = (1..20).map { |index| code_of(index) }
    lab = tracking_lab(*codes)
    lab.activities = codes.to_h { |code| [code, activity(code, position: position("2026-11-29T12:00:00.000Z", "1"))] }
    service, telegram = timed_alerts(lab, [user(1)])
    service.show_watch_list(list_message)

    text = telegram.screens.first[:text]
    assert_operator visible(text).length, :<=, 4096, "Telegram counts the text without its tags"
    assert_equal 20, text.scan(/^\d+\. /).size, "every trader is still named"
  end

  def test_legacy_unfollow_returns_to_subscriptions
    lab = tracking_lab(CODE, code_of(1))
    service, telegram = alerts(lab, [user(1)])
    service.handle_action(callback("wd:#{CODE}"), "d", CODE)

    assert_equal [:unsubscribe, owner(1), CODE], lab.calls.last
    edit = telegram.edits.last
    assert_includes edit[:text], "🔕 Ви відписалися від Kelcrypto (mine)."
    assert_equal [code_of(1)], followed_links_of(edit[:text])
    assert_equal ["wf", "wg", "bank:screening"], data_of(edit[:reply_markup])
  end

  # --- Trader cards, links and the list under them ---

  def card_head(code) = "/watch #{code} — Трейдер\n\nПереглядайте активність та керуйте підпискою.\n\n"

  def private_message(text, from: 1, type: "private")
    { "message_id" => 10, "text" => text, "chat" => { "id" => from, "type" => type }, "from" => { "id" => from, "language_code" => "uk" } }
  end

  def card_bot(lab = tracking_lab(CODE), users = [user(1), user(2, role: "client")])
    service, telegram = alerts(lab, users)
    [Bot::Bot.new(market_api: FakeMarket.new([]), telegram_api: telegram, lead_watch: service), telegram, lab]
  end

  def test_a_deep_link_opens_the_trader_card_that_loads_first_and_is_then_edited_in_place
    bot, telegram, lab = card_bot
    bot.handle("message" => private_message("/start watch_#{code_of(3)}"))

    assert_equal [card_head(code_of(3)) + "Завантаження картки…"], telegram.sent.map { |message| message[:text] }
    assert_equal [55], telegram.edits.map { |edit| edit[:message_id] }, "the same message gets the card"
    assert_equal [10], telegram.deleted.map { |item| item[:message_id] }, "the deep link command is cleared"
    edit = telegram.edits.last
    assert edit[:text].start_with?(card_head(code_of(3))), "the card keeps its command header"
    assert_includes edit[:text], code_of(3)
    assert_equal ["ws:#{code_of(3)}", "wx:#{code_of(3)}"], data_of(edit[:reply_markup]).compact, "a trader not followed offers Follow and Hide"
    assert_equal [[code_of(3), true]], lab.activity_calls
  end

  def test_follow_from_deep_link_preserves_card_and_shows_subscription_state
    bot, telegram, lab = card_bot
    code = code_of(3)
    bot.handle("message" => private_message("/start watch_#{code}"))
    assert_includes telegram.edits.last[:text], "Ви не підписані"
    press = callback("ws:#{code}")
    press["message"]["text"] = telegram.edits.last[:text]
    bot.handle("callback_query" => press)

    assert_equal 1, telegram.sent.size
    assert_equal [55, 55, 55], telegram.edits.map { |edit| edit[:message_id] }
    assert_equal card_head(code) + "Підписуємось…", telegram.edits[-2][:text]
    assert_includes telegram.edits.last[:text], "✅ Ви підписані"
    assert_equal ["wu:#{code}", "rp:pick:#{code}"], data_of(telegram.edits.last[:reply_markup]).compact
    assert_includes lab.followed, code
  end

  def test_refused_subscription_shows_the_reason_in_the_card
    lab = FakeLab.new
    bot, telegram, = card_bot(lab)
    code = code_of(3)
    bot.handle("message" => private_message("/start watch_#{code}"))
    press = callback("ws:#{code}")
    press["message"]["text"] = telegram.edits.last[:text]
    lab.failure = Bot::TradingLabAPI::JobError.new(409, "subscription_limit")
    bot.handle("callback_query" => press)

    assert_equal 1, telegram.sent.size
    assert_includes telegram.edits.last[:text], "Досягнуто ліміту підписок (20)."
    assert_includes telegram.edits.last[:text], "Ви не підписані"
    assert_equal ["ws:#{code}", "wx:#{code}"], data_of(telegram.edits.last[:reply_markup]).compact
  end

  def test_successful_subscription_keeps_unfollow_when_activity_is_unavailable
    bot, telegram, lab = card_bot
    code = code_of(3)
    bot.handle("message" => private_message("/start watch_#{code}"))
    press = callback("ws:#{code}")
    press["message"]["text"] = telegram.edits.last[:text]
    lab.activity_failure = Bot::TradingLabAPI::Error.new("down")
    bot.handle("callback_query" => press)

    assert_equal 1, telegram.sent.size
    assert_includes lab.followed, code
    assert_includes telegram.edits.last[:text], "✅ Ви підписані"
    assert_includes telegram.edits.last[:text], "Trading Lab тимчасово недоступний"
    assert_equal ["wu:#{code}", "rp:pick:#{code}"], data_of(telegram.edits.last[:reply_markup]).compact
    assert_equal ["Підписано"], telegram.answers
  end

  def test_refused_subscription_keeps_follow_when_activity_is_unavailable
    lab = FakeLab.new
    bot, telegram, = card_bot(lab)
    code = code_of(3)
    bot.handle("message" => private_message("/start watch_#{code}"))
    press = callback("ws:#{code}")
    press["message"]["text"] = telegram.edits.last[:text]
    lab.failure = Bot::TradingLabAPI::JobError.new(409, "subscription_limit")
    lab.activity_failure = Bot::TradingLabAPI::Error.new("down")
    bot.handle("callback_query" => press)

    assert_includes telegram.edits.last[:text], "Ви не підписані"
    assert_includes telegram.edits.last[:text], "Досягнуто ліміту підписок (20)."
    assert_equal ["ws:#{code}", "wx:#{code}"], data_of(telegram.edits.last[:reply_markup]).compact
  end

  def test_subscription_result_retries_a_failed_telegram_edit_without_repeating_the_write
    bot, telegram, lab = card_bot
    code = code_of(3)
    bot.handle("message" => private_message("/start watch_#{code}"))
    press = callback("ws:#{code}")
    press["message"]["text"] = telegram.edits.last[:text]
    edits = 0
    original = telegram.method(:edit_message_text)
    telegram.define_singleton_method(:edit_message_text) do |**options|
      edits += 1
      raise Bot::TelegramAPI::Error.new("temporary failure", status: 503) if edits == 2

      original.call(**options)
    end
    bot.handle("callback_query" => press)

    assert_equal 1, lab.calls.count { |call| call.first == :subscribe }
    assert_equal 1, telegram.sent.size
    assert_includes telegram.edits.last[:text], "✅ Ви підписані"
    assert_equal ["wu:#{code}", "rp:pick:#{code}"], data_of(telegram.edits.last[:reply_markup]).compact
    assert_equal ["Підписано"], telegram.answers
  end

  def test_the_card_of_a_followed_trader_offers_unfollow_and_the_watch_command_deletes_itself
    bot, telegram, = card_bot
    bot.handle("message" => private_message("/watch #{CODE}"))

    edit = telegram.edits.last
    assert_includes edit[:text], "Kelcrypto (mine)"
    assert_equal ["wu:#{CODE}", "rp:pick:#{CODE}"], data_of(edit[:reply_markup]).compact
    assert_equal [10], telegram.deleted.map { |item| item[:message_id] }, "a typed command is cleared like the other watch commands"
  end

  def test_a_card_is_for_a_broker_in_a_private_chat_and_needs_a_real_code
    bot, telegram, lab = card_bot
    bot.handle("message" => private_message("/watch #{CODE}", from: 2))
    assert_equal ["Стеження за трейдерами доступне брокерам."], telegram.sent.map { |message| message[:text] }

    bot.handle("message" => private_message("/watch #{CODE}", type: "group"))
    assert_equal 1, telegram.sent.size, "nothing is answered outside a private chat"

    bot.handle("message" => private_message("/watch ../x"))
    assert_includes telegram.sent.last[:text], "Вкажіть код трейдера"
    assert_empty lab.activity_calls, "a malformed code never reaches Trading Lab"
  end

  def test_a_card_that_cannot_be_read_turns_its_loading_message_into_the_error
    lab = tracking_lab(CODE)
    lab.activity_failure = Bot::TradingLabAPI::Error.new("down")
    bot, telegram, = card_bot(lab)
    bot.handle("message" => private_message("/start watch_#{CODE}"))

    assert_equal 1, telegram.sent.size, "the error replaces the loading message, not a second one"
    assert_equal card_head(CODE) + "Trading Lab тимчасово недоступний. Спробуйте за хвилину.", telegram.edits.last[:text]
    assert_equal({ inline_keyboard: [] }, telegram.edits.last[:reply_markup], "no button that could be wrong")
  end

  def test_names_are_escaped_before_they_become_links
    lab = tracking_lab(CODE)
    lab.define_singleton_method(:watch_subscriptions) { |owner:| { "subscriptions" => [{ "unique_code" => CODE, "label" => %(<b>A&B "x") }] } }
    service, telegram = alerts(lab, [user(1)])
    service.show_watch_list(list_message)

    text = telegram.screens.last[:text]
    assert_includes text, %(1. 🔗 <a href="https://t.me/#{BOT}?start=watch_#{CODE}">&lt;b&gt;A&amp;B &quot;x&quot;</a>)
    refute_includes text, "<b>", "a name can never open a tag of its own"
    assert_includes visible(text), %(1. 🔗 <b>A&B "x"), "Telegram shows the name as written"
  end

  def test_without_a_bot_username_names_stay_plain_and_a_bad_username_is_refused
    service = Bot::LeadWatchAlerts.new(trading_lab_api: tracking_lab(CODE), market_api: FakeMarket.new([user(1)]),
                                       telegram_api: (telegram = BudgetTelegram.new))
    service.show_watch_list(list_message)
    refute_includes telegram.screens.last[:text], "<a ", "no link is built for a bot that is not known"
    assert_includes telegram.screens.last[:text], "1. Kelcrypto (mine)"

    assert_raises(ArgumentError) do
      Bot::LeadWatchAlerts.new(trading_lab_api: FakeLab.new, market_api: FakeMarket.new([]), telegram_api: telegram,
                               bot_username: "not a username")
    end
  end

  def test_the_list_button_still_shows_the_new_list_when_the_old_one_is_already_gone
    service, telegram = alerts(tracking_lab(CODE), [user(1)])
    bot = Bot::Bot.new(market_api: FakeMarket.new([user(1)]), telegram_api: telegram, lead_watch: service)
    bot.handle("message" => bank_message.merge("text" => "/bank"))
    bot.handle("callback_query" => callback("wl"))
    telegram.delete_failure = Bot::TelegramAPI::Error.new("Bad Request: message to delete not found", status: 400)
    assert_output(nil, /Telegram message cleanup failed/) { bot.handle("callback_query" => callback("wl")) }
    assert_equal 3, telegram.sent.size, "the new list is on screen"

    telegram.delete_failure = nil
    bot.handle("callback_query" => callback("wl"))
    assert_equal [57], telegram.deleted.map { |item| item[:message_id] }, "the next press replaces the list that was kept, not the lost one"
  end

  def test_the_divider_does_nothing_and_a_missing_ranking_leaves_the_list_working
    service, telegram = alerts(tracking_lab(CODE, ranking: false), [user(1)])
    service.handle_action(callback("wn"), "n", nil)
    assert_equal [nil], telegram.answers

    lab = tracking_lab(CODE, ranking: false)
    lab.define_singleton_method(:leaders) { |options:| raise Bot::TradingLabAPI::Error, "down" }
    service, telegram = alerts(lab, [user(1)])
    service.show_watch_list(list_message)
    assert_equal [CODE], links_of(telegram.screens.last[:text])
    assert_equal ["wf", "wg", "bank:screening"], data_of(telegram.screens.last[:reply_markup])
  end

  def revision_of(*codes) = Digest::SHA256.hexdigest(codes.sort.join(","))[0, 16]

  def test_unfollow_all_asks_first_and_only_the_confirmation_deletes
    lab = tracking_lab(CODE, OTHER)
    service, telegram = alerts(lab, [user(1)])
    service.show_watch_list(list_message)
    assert_includes data_of(telegram.screens.last[:reply_markup]), "wc:#{revision_of(CODE, OTHER)}"

    service.handle_action(callback("wc:#{revision_of(CODE, OTHER)}"), "c", revision_of(CODE, OTHER))
    assert_empty lab.calls.select { |call| call.first == :unsubscribe }, "asking deletes nothing"
    assert_includes telegram.edits.last[:text], "Відписатися від усіх 2 трейдерів?"
    assert_equal ["wy:#{revision_of(CODE, OTHER)}", "wb"], data_of(telegram.edits.last[:reply_markup])

    service.handle_action(callback("wy:#{revision_of(CODE, OTHER)}"), "y", revision_of(CODE, OTHER))
    assert_equal [CODE, OTHER], lab.calls.select { |call| call.first == :unsubscribe }.map(&:last)
    assert_includes telegram.edits.last[:text], "Усі підписки видалено"
    assert_includes data_of(telegram.edits.last[:reply_markup]), "wf"
  end

  def test_an_older_list_cannot_clear_subscriptions_added_after_it_was_drawn
    lab = tracking_lab(CODE, OTHER, code_of(7))
    service, telegram = alerts(lab, [user(1)])
    stale = revision_of(CODE, OTHER)

    service.handle_action(callback("wc:#{stale}"), "c", stale)
    assert_includes telegram.edits.last[:text], "Список підписок змінився"
    assert_includes followed_links_of(telegram.edits.last[:text]), code_of(7)
    service.handle_action(callback("wy:#{stale}"), "y", stale)

    assert_empty lab.calls.select { |call| call.first == :unsubscribe }
    assert_equal [CODE, OTHER, code_of(7)], lab.followed
  end

  def test_a_bulk_unfollow_that_stops_half_way_shows_what_is_left
    lab = tracking_lab(CODE, OTHER)
    lab.define_singleton_method(:watch_unsubscribe) do |owner:, unique_code:|
      raise Bot::TradingLabAPI::Error, "timeout" if unique_code == OTHER
      @followed -= [unique_code]
      {}
    end
    service, telegram = alerts(lab, [user(1)])
    service.handle_action(callback("wy:#{revision_of(CODE, OTHER)}"), "y", revision_of(CODE, OTHER))

    edit = telegram.edits.last
    assert_includes edit[:text], "Підписки: 1 з 20"
    assert_includes edit[:text], "Не всі підписки вдалося видалити"
    assert_includes followed_links_of(edit[:text]), OTHER
    assert_equal ["Trading Lab тимчасово недоступний. Спробуйте за хвилину."], telegram.answers
  end

  def test_when_the_list_cannot_be_read_after_a_failed_bulk_unfollow_it_says_so
    lab = tracking_lab(CODE, OTHER)
    reads = 0
    lab.define_singleton_method(:watch_subscriptions) do |owner:|
      raise Bot::TradingLabAPI::Error, "down" if (reads += 1) > 1
      { "subscriptions" => [CODE, OTHER].map { |code| { "unique_code" => code, "label" => code } } }
    end
    lab.define_singleton_method(:watch_unsubscribe) { |owner:, unique_code:| raise Bot::TradingLabAPI::Error, "down" }
    service, telegram = alerts(lab, [user(1)])
    service.handle_action(callback("wy:#{revision_of(CODE, OTHER)}"), "y", revision_of(CODE, OTHER))

    assert_includes telegram.edits.last[:text], "могли видалитися лише частково"
    assert_equal({ inline_keyboard: [] }, telegram.edits.last[:reply_markup])
  end

  def test_cancelling_the_confirmation_returns_to_the_list
    service, telegram = alerts(tracking_lab(CODE, OTHER), [user(1)])
    service.handle_action(callback("wb"), "b", nil)

    assert_includes telegram.edits.last[:text], "Підписки: 2 з 20"
  end

  def test_the_menu_says_unavailable_when_the_subscriptions_cannot_be_read
    lab = FakeLab.new
    lab.define_singleton_method(:leaders) { |options:| { "traders" => [{ "unique_code" => CODE, "nickname" => "Kelcrypto" }] } }
    lab.define_singleton_method(:watch_subscriptions) { |owner:| raise Bot::TradingLabAPI::Error, "down" }
    service, telegram = alerts(lab, [user(1)])
    service.show_watch_menu({ "chat" => { "id" => 1, "type" => "private" }, "from" => { "id" => 1, "language_code" => "uk" } })

    assert_equal "Trading Lab тимчасово недоступний. Спробуйте за хвилину.", telegram.screens.last[:text]
    assert_nil telegram.screens.last[:reply_markup], "no Follow buttons that could be wrong about who is followed"
  end

  def test_watch_list_turns_its_loading_message_into_the_error_when_subscriptions_cannot_be_read
    lab = tracking_lab(CODE)
    lab.define_singleton_method(:watch_subscriptions) { |owner:| raise Bot::TradingLabAPI::Error, "down" }
    service, telegram = alerts(lab, [user(1)])
    service.show_watch_list(list_message)

    assert_equal 1, telegram.sent.size, "the error replaces the loading message, not a second one"
    assert_equal "#{LIST_HEAD}Trading Lab тимчасово недоступний. Спробуйте за хвилину.", telegram.screens.last[:text]
    assert_equal({ inline_keyboard: [] }, telegram.screens.last[:reply_markup], "no buttons that could be wrong")
  end

  # --- Unfollow from a card: a moment to undo, then the card becomes the list ---

  def test_unfollowing_from_a_card_shows_an_undo_and_then_the_card_becomes_the_list
    lab = tracking_lab(CODE, code_of(1))
    service, telegram = alerts(lab, [user(1)], undo_seconds: 0)
    service.handle_action(callback("wu:#{CODE}"), "u", CODE)
    service.await_transitions

    assert_equal [:unsubscribe, owner(1), CODE], lab.calls.last
    edits = telegram.edits.select { |edit| edit[:message_id] == 55 }
    assert_equal [card_head(CODE) + "Відписуємось…", card_head(CODE) + "Ви відписалися"], edits.first(2).map { |edit| edit[:text] }
    assert_equal ["wz:#{CODE}"], data_of(edits[1][:reply_markup]), "the undo button is on the card"
    assert_equal "📋 Підписки: 1 з 20", list_title(edits.last[:text]), "the same message ends as the list"
    assert_equal [code_of(1)], followed_links_of(edits.last[:text])
    refute_includes links_of(edits.last[:text]), CODE, "the trader just unfollowed is not offered straight back"
    assert_equal [nil], telegram.answers
  end

  def test_undo_within_the_window_follows_again_and_shows_the_card
    now = Time.utc(2026, 12, 12, 10, 0, 0)
    lab = tracking_lab(CODE)
    service, telegram = alerts(lab, [user(1)], undo_seconds: 60, clock: -> { now })
    service.handle_action(callback("wu:#{CODE}"), "u", CODE)
    now += 2
    service.handle_action(callback("wz:#{CODE}"), "z", CODE)

    assert_equal [[:unsubscribe, owner(1), CODE], [:subscribe, owner(1), CODE, "Kelcrypto (mine)"]], lab.calls.map { |call| call.take(4).compact }
    assert_equal ["wu:#{CODE}", "rp:pick:#{CODE}"], data_of(telegram.edits.last[:reply_markup]).compact, "the card is back, followed"
    assert_equal [CODE], lab.followed
  end

  def test_undo_after_the_window_says_so_and_leaves_no_dead_button
    now = Time.utc(2026, 12, 12, 10, 0, 0)
    lab = tracking_lab(CODE)
    service, telegram = alerts(lab, [user(1)], undo_seconds: 60, clock: -> { now })
    service.handle_action(callback("wu:#{CODE}"), "u", CODE)
    now += 61
    service.handle_action(callback("wz:#{CODE}"), "z", CODE)

    assert_equal [nil, "Скасувати вже не можна."], telegram.answers
    assert_empty lab.calls.select { |call| call.first == :subscribe }
    assert_equal ["ws:#{CODE}", "wx:#{CODE}"], data_of(telegram.edits.last[:reply_markup]).compact, "the card shows the real state: not followed"

    restarted, telegram = alerts(lab, [user(1)])
    restarted.handle_action(callback("wz:#{CODE}"), "z", CODE)
    assert_equal ["Скасувати вже не можна."], telegram.answers, "an undo button from before a restart is answered too"
  end

  def test_a_second_press_inside_the_window_unfollows_once
    lab = tracking_lab(CODE)
    service, telegram = alerts(lab, [user(1)], undo_seconds: 60)
    2.times { service.handle_action(callback("wu:#{CODE}"), "u", CODE) }

    assert_equal 1, lab.calls.count { |call| call.first == :unsubscribe }
    assert_equal [nil, nil], telegram.answers
  end

  def test_a_failed_unfollow_puts_the_card_back
    lab = FakeLab.new
    lab.failure = Bot::TradingLabAPI::Error.new("down")
    service, telegram = alerts(lab, [user(1)], undo_seconds: 0)
    service.handle_action(callback("wu:#{CODE}"), "u", CODE)
    service.await_transitions

    assert_equal [card_head(CODE) + "Відписуємось…"], telegram.edits.first(1).map { |edit| edit[:text] }
    assert_equal ["wu:#{CODE}", "rp:pick:#{CODE}"], data_of(telegram.edits.last[:reply_markup]).compact, "still followed, the card is back"
    assert_equal 2, telegram.edits.size, "no undo and no list: nothing changed"
  end

  def test_the_card_becomes_the_list_and_the_older_list_goes_once_the_window_ends
    lab = tracking_lab(CODE, code_of(1))
    service, telegram = alerts(lab, [user(1)], undo_seconds: 0)
    service.show_watch_list(list_message)
    press = callback("wu:#{CODE}")
    press["message"]["message_id"] = 60
    service.handle_action(press, "u", CODE)
    service.await_transitions

    assert_equal [55], telegram.deleted.map { |item| item[:message_id] }, "the list that was far up is replaced"
    assert_equal "📋 Підписки: 1 з 20", list_title(telegram.edits.select { |edit| edit[:message_id] == 60 }.last[:text])
    service.show_watch_list(list_message)
    assert_includes telegram.deleted.map { |item| item[:message_id] }, 60, "the next /watch_list replaces the list the card became"
  end

  def test_undo_refreshes_the_older_list_that_is_still_on_screen
    now = Time.utc(2026, 12, 12, 10, 0, 0)
    lab = tracking_lab(CODE, code_of(1))
    service, telegram = alerts(lab, [user(1)], undo_seconds: 60, clock: -> { now })
    service.show_watch_list(list_message)
    press = callback("wu:#{CODE}")
    press["message"]["message_id"] = 60
    service.handle_action(press, "u", CODE)
    service.handle_action(callback("wz:#{CODE}").tap { |item| item["message"]["message_id"] = 60 }, "z", CODE)

    assert_empty telegram.deleted, "the older list stays"
    assert_equal [CODE, code_of(1)].sort, followed_links_of(telegram.edits.select { |edit| edit[:message_id] == 55 }.last[:text]).sort
  end

  def test_the_undo_callback_reaches_alerts_through_the_bot
    calls = []
    watch = Object.new
    watch.define_singleton_method(:handle_action) { |callback, action, code| calls << [callback["data"], action, code] }
    bot = Bot::Bot.new(market_api: FakeMarket.new([]), telegram_api: FakeTelegram.new, lead_watch: watch)
    bot.handle("callback_query" => callback("wz:#{CODE}"))
    assert_equal [["wz:#{CODE}", "z", CODE]], calls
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

  def test_bank_opens_the_budget_and_its_button_offers_a_first_subscription_in_private
    lab = FakeLab.new
    lab.followed = []
    lab.define_singleton_method(:leaders) { |options:| { "traders" => [{ "unique_code" => CODE, "nickname" => "Kelcrypto" }] } }
    service, telegram = alerts(lab, [user(1), user(2, role: "client")])
    bot = Bot::Bot.new(market_api: FakeMarket.new([]), telegram_api: telegram, lead_watch: service)
    message = { "text" => "/bank", "from" => { "id" => 1, "language_code" => "uk" }, "chat" => { "id" => 1, "type" => "private" } }
    bot.handle("message" => message)
    assert_equal "💼 Паперовий банк Trading Lab", telegram.screens.last[:text].lines.first.chomp
    bot.handle("callback_query" => callback("wl"))
    assert_equal "📋 Підписки: 0 з 20", list_title(telegram.screens.last[:text])
    bot.handle("callback_query" => callback("wf").tap { _1["message"]["message_id"] = 56 })
    assert_equal [CODE], discovery_codes(telegram.screens.last)
    assert_includes telegram.screens.last[:text], "90 дн —"
    bot.handle("callback_query" => callback("wb").tap { _1["message"]["message_id"] = 56 })
    assert_empty links_of(telegram.screens.last[:text])
    bot.handle("message" => message.merge("chat" => { "id" => -100, "type" => "group" }))
    assert_equal 2, telegram.sent.size
    bot.handle("message" => message.merge("from" => { "id" => 2 }, "chat" => { "id" => 2, "type" => "private" }))
    assert_nil telegram.screens.last[:reply_markup]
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
  class FakeHub
    attr_reader :acts
    attr_accessor :failure

    def initialize
      @acts = []
    end

    def act_record(**document)
      @acts << document
      raise @failure if @failure

      {}
    end
  end

  def offer_alerts(lab, hub, users = [user(1)])
    telegram = FakeTelegram.new
    [Bot::LeadWatchAlerts.new(trading_lab_api: lab, market_api: FakeMarket.new(users), telegram_api: telegram,
                              web_app_url: "https://market.example/webapp/", hub: hub), telegram]
  end

  def focusing_lab
    lab = FakeLab.new
    lab.define_singleton_method(:focus_opening) do |owner:, id:|
      calls << [:focus, owner, id]
      { "instrument" => "ETH-USDT-SWAP", "market" => nil, "channel_signal" => nil }
    end
    lab
  end

  def test_pressing_the_offer_is_recorded_in_prism_by_the_hub_and_then_the_position_is_followed
    lab = focusing_lab
    hub = FakeHub.new
    service, telegram = offer_alerts(lab, hub)

    service.take_offer(callback("o:follow:42"), "follow", "42")

    assert_equal [{ kind: "market.position-opening", subject: "opening-42", offer: "follow", actor: owner(1) }], hub.acts
    assert_equal [[:focus, owner(1), "42"]], lab.calls
    assert_includes telegram.screens.last[:text], "ETH-USDT-SWAP"
    assert_equal [nil], telegram.answers
  end

  def test_pressing_again_only_shows_the_same_result_and_a_closed_offer_stops_there
    lab = focusing_lab
    hub = FakeHub.new
    hub.failure = Bot::PrismHubClient::Rejected.new("x", code: "hub.records.already_acted")
    service, telegram = offer_alerts(lab, hub)
    service.take_offer(callback("o:follow:42"), "follow", "42")
    assert_equal [[:focus, owner(1), "42"]], lab.calls

    lab2 = focusing_lab
    hub2 = FakeHub.new
    hub2.failure = Bot::PrismHubClient::Rejected.new("x", code: "hub.records.offer_closed")
    service2, telegram2 = offer_alerts(lab2, hub2)
    service2.take_offer(callback("o:follow:42"), "follow", "42")
    assert_empty lab2.calls, "a closed offer follows nothing"
    assert_equal ["Ця пропозиція вже неактуальна."], telegram2.answers
    assert_empty telegram.sent.last(0)
  end

  def test_an_unreachable_hub_asks_to_try_again_and_follows_nothing
    lab = focusing_lab
    hub = FakeHub.new
    hub.failure = Bot::PrismHubClient::Unavailable.new("down")
    service, telegram = offer_alerts(lab, hub)
    service.take_offer(callback("o:follow:42"), "follow", "42")
    assert_empty lab.calls
    assert_equal ["Prism тимчасово недоступний. Спробуйте за хвилину."], telegram.answers
  end

  def test_only_a_brokers_private_press_of_a_known_offer_counts
    lab = focusing_lab
    hub = FakeHub.new
    service, telegram = offer_alerts(lab, hub, [user(1), user(2, role: "customer")])
    service.take_offer(callback("o:follow:42", from: 2), "follow", "42")
    assert_empty hub.acts
    group = callback("o:follow:42").merge("message" => { "message_id" => 55, "chat" => { "id" => -100, "type" => "group" } })
    service.take_offer(group, "follow", "42")
    service.take_offer(callback("o:other:42"), "other", "42")
    assert_empty hub.acts
    assert_empty lab.calls
    without_hub, = offer_alerts(lab, nil)
    without_hub.take_offer(callback("o:follow:42"), "follow", "42")
    assert_empty lab.calls
    assert_equal 3, telegram.answers.size, "each ignored press is answered, none acted on"
  end

  def test_the_bot_routes_an_offer_press_to_alerts_and_ignores_it_without
    calls = []
    watch = Object.new
    watch.define_singleton_method(:take_offer) { |callback, offer, ref| calls << [callback["data"], offer, ref] }
    telegram = FakeTelegram.new
    Bot::Bot.new(market_api: FakeMarket.new([]), telegram_api: telegram, lead_watch: watch).handle("callback_query" => callback("o:follow:42"))
    assert_equal [["o:follow:42", "follow", "42"]], calls
    Bot::Bot.new(market_api: FakeMarket.new([]), telegram_api: telegram).handle("callback_query" => callback("o:follow:42"))
    assert_equal [nil], telegram.answers
    Bot::Bot.new(market_api: FakeMarket.new([]), telegram_api: telegram, lead_watch: watch).handle("callback_query" => callback("o:follow:../x"))
    assert_equal 1, calls.size
  end
  PLAN_GO = { "verdict" => "go", "reason" => nil, "side" => "long", "leverage" => "5.0", "entry_trader" => "1674.7", "price" => "1675.0",
              "drift" => "0.0002", "budget" => "1000.0", "margin" => "75.47", "notional" => "377.35", "quantity" => "0.225284",
              "stop" => "1591.25", "planned_loss" => "20.0" }.freeze

  def focus_with(plan)
    lab = FakeLab.new
    lab.define_singleton_method(:focus_opening) do |owner:, id:|
      calls << [owner, id]
      { "instrument" => "ETH-USDT-SWAP", "market" => nil, "channel_signal" => nil, "plan" => plan }
    end
    service, telegram = alerts(lab, [user(1)])
    service.focus_opening(bank_message, "42")
    telegram.screens.last[:text]
  end

  def test_focus_shows_the_plan_sized_from_the_persons_budget
    text = focus_with(PLAN_GO)
    assert_includes text, "🧭 План на ваш бюджет 1000.0 USDT"
    assert_includes text, "LONG ETH-USDT-SWAP · плече 5.0×"
    assert_includes text, "Маржа 75.47 USDT · обсяг 377.35 USDT (≈ 0.225284)"
    assert_includes text, "Вхід: зараз 1675.0 · у трейдера 1674.7 (+0.02%)"
    assert_includes text, "Стоп: 1591.25 · найгірший збиток 20.0 USDT разом з комісіями"
    assert_includes text, "ордер ви ставите самі на OKX"
  end

  def test_a_reduced_late_blocked_or_unsized_plan_says_why_and_never_invents_numbers
    reduced = focus_with(PLAN_GO.merge("verdict" => "reduced", "reason" => "same_direction"))
    assert_includes reduced, "Маржу зменшено: в цьому контракті й напрямку вже є ставки до ліміту."
    assert_includes focus_with({ "verdict" => "late", "reason" => "price_ran_past_entry", "drift" => "0.015" }), "Ціна вже пішла за входом трейдера (+1.5%)"
    blocked = focus_with({ "verdict" => "blocked", "reason" => "total_exposure" })
    assert_includes blocked, "усі відкриті ставки вже займають ліміт вашого бюджету"
    refute_includes blocked, "Маржа"
    assert_includes focus_with({ "verdict" => "blocked", "reason" => "leverage_too_high", "leverage" => "100.0", "max_leverage" => 20 }),
                    "Ставку не раджу: плече трейдера 100× вище за 20×"
    assert_includes focus_with({ "verdict" => "blocked", "reason" => "thin_record", "trades_measured" => 7, "min_trades" => 20 }),
                    "про трейдера виміряно 7 угод із потрібних 20"
    assert_includes focus_with({ "verdict" => "no_budget" }), "/budget 300"
    assert_includes focus_with({ "verdict" => "no_price" }), "Свіжої ціни поки немає"
    refute_includes focus_with(nil), "🧭"
    refute_includes focus_with({ "verdict" => "something_new" }), "🧭"
  end

  def budget_lab(current: nil)
    lab = FakeLab.new
    lab.define_singleton_method(:watch_budget) { |owner:| current }
    lab.define_singleton_method(:set_watch_budget) do |owner:, amount:|
      calls << [:budget, owner, amount]
      raise ArgumentError, "refused" if amount == "5000000"
      current = amount.include?(".") ? amount : "#{amount}.00"
    end
    lab.define_singleton_method(:watch_budget_snapshot) do |owner:|
      { "budget" => current, "active_positions" => [] }
    end
    lab
  end

  def test_budget_shows_sets_and_refuses_what_is_not_an_amount
    lab = budget_lab(current: "300.00")
    service, telegram = alerts(lab, [user(1)])
    service.show_budget(bank_message, nil)
    assert_includes telegram.screens.last[:text], "Бюджет особистих паперових позицій: 300.00 USDT"
    service.show_budget(bank_message, "450")
    assert_equal [[:budget, owner(1), "450"]], lab.calls
    assert_includes telegram.edits.last[:text], "Бюджет особистих паперових позицій: 450.00 USDT"
    assert_equal [55], telegram.edits.map { |edit| edit[:message_id] }
    assert_equal 1, telegram.sent.size
    ["abc", "-5", "10,5", "1e3", "10.123"].each do |bad|
      service.show_budget(bank_message, bad)
      assert_equal "Вкажіть суму від 10 до 1000000 USDT, наприклад: /budget 300", telegram.screens.last[:text], bad
    end
    service.show_budget(bank_message, "5000000")
    assert_equal "Вкажіть суму від 10 до 1000000 USDT, наприклад: /budget 300", telegram.screens.last[:text], "Trading Lab's own refusal"
    assert_equal 2, lab.calls.size, "only well-formed amounts reached Trading Lab"
    none, telegram2 = alerts(budget_lab, [user(1)])
    none.show_budget(bank_message, "")
    assert_includes telegram2.sent.last[:text], "Бюджет не задано"
  end

  def test_budget_is_for_brokers_in_private_chat_and_the_bot_routes_the_command
    service, telegram = alerts(budget_lab, [user(1), user(2, role: "customer")])
    service.show_budget(bank_message(from: 2), "300")
    assert_includes telegram.screens.last[:text], "доступне брокерам"
    sent = telegram.sent.size
    service.show_budget({ "chat" => { "id" => -100, "type" => "group" }, "from" => { "id" => 1 } }, "300")
    assert_equal sent, telegram.sent.size

    seen = []
    watch = Object.new
    watch.define_singleton_method(:show_budget) { |message, argument| seen << argument }
    watch.define_singleton_method(:clear_command) { |_message| }
    Bot::Bot.new(market_api: FakeMarket.new([]), telegram_api: FakeTelegram.new, lead_watch: watch)
            .handle("message" => bank_message.merge("text" => "/budget 300"))
    assert_equal ["300"], seen
  end
  CARD_PLAN = { "verdict" => "go", "side" => "long", "leverage" => "5.0", "price" => "100.0", "margin" => "75.47",
                "stop" => "95.0", "planned_loss" => "20.0", "budget" => "1000.0" }.freeze

  def card_lab(status)
    lab = FakeLab.new
    lab.define_singleton_method(:focus_opening) do |owner:, id:|
      calls << [:focus, owner, id]
      { "unique_code" => CODE, "sub_position_id" => "123", "instrument" => "ETH-USDT-SWAP", "market" => nil, "channel_signal" => nil, "plan" => CARD_PLAN }
    end
    lab.define_singleton_method(:accept_opening) do |owner:, id:|
      focus_opening(owner: owner, id: id).then { |preview| preview.merge("accepted" => %w[go reduced].include?(preview.dig("plan", "verdict"))) }
    end
    current = status
    lab.define_singleton_method(:opening_status) { |owner:, id:| current.call }
    lab
  end

  def card_status(**overrides)
    { "unique_code" => CODE, "sub_position_id" => "123", "instrument" => "ETH-USDT-SWAP",
      "side" => "long", "open_price" => "100.0", "mark_price" => "102.0", "status" => "open",
      "last_seen_at" => "2026-12-03T12:31:05.000Z", "close_price" => nil, "plan" => CARD_PLAN }.merge(overrides.transform_keys(&:to_s))
  end

  def card_service(lab, cards, bot_username: nil, pace: Bot::ChatPace.new(sleeper: ->(_) {}))
    telegram = FakeTelegram.new
    hub = FakeHub.new
    [Bot::LeadWatchAlerts.new(trading_lab_api: lab, market_api: FakeMarket.new([user(1)]), telegram_api: telegram,
                              web_app_url: "https://market.example/webapp/", hub: hub, cards: cards, bot_username: bot_username, pace: pace), telegram]
  end

  # A chat with `count` open cards nobody acted on, whose price moves with every reading.
  def chat_full_of_cards(count, pace:)
    cards = Bot::PositionCards.new
    (1..count).each do |ref|
      cards.remember(chat_id: 1, ref: ref.to_s, message_id: 100 + ref)
      cards.annotate(1, ref.to_s, owner: owner(1), opening_text: "opening #{ref}", locale: "uk")
    end
    price = 100
    lab = card_lab(-> { card_status(quote: { "status" => "fresh", "last" => (price += 1).to_s, "exchange_updated_at" => "2026-12-03T12:31:07Z" }) })
    [cards, *card_service(lab, cards, pace: pace)]
  end

  def test_a_chat_full_of_open_cards_gets_its_live_numbers_in_turns
    _, service, telegram = chat_full_of_cards(20, pace: Bot::ChatPace.new(sleeper: ->(_) {}))

    service.refresh_cards
    assert_equal (101..115).to_a, telegram.edits.map { |edit| edit[:message_id] }
    telegram.edits.clear
    service.refresh_cards
    assert_equal (116..120).to_a + (101..110).to_a, telegram.edits.map { |edit| edit[:message_id] }
  end

  def test_a_close_and_a_persons_own_press_never_wait_for_a_turn
    status = card_status(plan: nil)
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 1, ref: "42", message_id: 55)
    spent = Bot::ChatPace.new(sleeper: ->(_) {})
    spent.define_singleton_method(:turn?) { |_chat_id, _ref| false }
    service, telegram = card_service(card_lab(-> { status }), cards, pace: spent)

    service.take_offer(callback("o:watch:42"), "watch", "42")
    assert_equal 1, telegram.edits.size
    status = card_status(plan: nil, mark_price: "104", timeline: [{ "kind" => "opened", "at" => "2026-12-03T12:30:00Z", "observed_at" => "2026-12-03T12:30:00Z" }])
    service.refresh_cards
    assert_equal 1, telegram.edits.size, "a live number waits"
    status = card_status(plan: nil, status: "closed", close_price: "104", exchange_closed_at: "2026-12-03T12:40:00Z")
    service.refresh_cards
    assert_equal 2, telegram.edits.size
    assert_equal "done", cards.find(chat_id: 1, ref: "42")[:state]
  end

  def test_telegrams_request_to_wait_stops_every_refresh_of_that_chat_until_it_is_over
    time = 0
    cards, service, telegram = chat_full_of_cards(5, pace: Bot::ChatPace.new(clock: -> { time }, sleeper: ->(_) {}))
    tries = 0
    refusal = Bot::TelegramAPI::Error.new("Too Many Requests: retry after 90", status: 429, retry_after: 90)
    telegram.define_singleton_method(:edit_message_text) { |**_| tries += 1; raise refusal }

    _, log = capture_io { service.refresh_cards }
    assert_equal 1, tries, "the first refusal ends the pass for this chat"
    assert_match(/Position card 1 not refreshed \(\S+TelegramAPI::Error http_429\)/, log)
    time = 89
    assert_equal ["", ""], capture_io { service.refresh_cards }
    assert_equal 1, tries
    time = 90
    capture_io { service.refresh_cards }
    assert_equal 2, tries
    assert_equal %w[offered] * 5, (1..5).map { |ref| cards.find(chat_id: 1, ref: ref.to_s)[:state] }
  end

  def test_closed_card_text_puts_the_rendered_close_above_a_timeline_newest_first
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 1, ref: "17", message_id: 77)
    cards.annotate(1, "17", owner: owner(1), opening_text: "ETH", locale: "uk")
    timeline = [{ "kind" => "opened", "at" => "2026-12-03T12:31:00Z" },
                { "kind" => "closed", "at" => "2026-12-03T12:40:00Z", "close_price" => "104.0" }]
    status = card_status(status: "closed", close_price: "104.0", timeline: timeline)
    service, = card_service(card_lab(-> { status }), cards)
    text = service.closed_card_text(1, "17", "⏹ LONG ETH · трейдер закрив")
    assert text.start_with?("⏹ LONG ETH · трейдер закрив\n\nХронологія (UTC):\n12:40 · ")
    assert_operator text.index("12:40 · "), :<, text.index("12:31 · ")

    open_status = card_status(timeline: timeline.take(1))
    open_service, = card_service(card_lab(-> { open_status }), cards)
    assert_equal "close", open_service.closed_card_text(1, "17", "close"), "a position not yet closed keeps the rendered text"
    failing, = card_service(card_lab(-> { raise Bot::TradingLabAPI::Error, "down" }), cards)
    assert_equal "close", failing.closed_card_text(1, "17", "close")
    assert_equal "close", service.closed_card_text(1, "99", "close"), "an unknown card"
  end

  # A stand-in for TraderTrades that records what the command asked of it.
  class RecordingTrades
    attr_reader :calls
    attr_accessor :failure

    def initialize = @calls = []

    def show(chat_id, query, locale:)
      raise failure if failure

      @calls << [:show, chat_id, query.to_a, locale]
    end

    def press(chat_id, message_id, offer, ref, locale:)
      raise failure if failure

      @calls << [:press, chat_id, message_id, offer, ref, locale]
    end
  end

  def trades_service(users = [user(1)])
    trades = RecordingTrades.new
    telegram = FakeTelegram.new
    service = Bot::LeadWatchAlerts.new(trading_lab_api: FakeLab.new, market_api: FakeMarket.new(users), telegram_api: telegram,
                                       trader_trades: trades)
    [service, telegram, trades]
  end

  def test_private_btc_reply_keeps_one_widget_and_separate_price_anchors
    require "zlib"
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 1, ref: "17", message_id: 77)
    cards.annotate(1, "17", owner: owner(1), opening_text: "BTC", locale: "uk")
    quote = { "status" => "fresh", "last" => "102", "exchange_updated_at" => "2026-12-19T10:00:00Z" }
    status = card_status(instrument: "BTC-USDT-SWAP", quote: quote, timeline: [{ "kind" => "opened", "signal_price" => "101",
                                                                              "at" => "2026-12-19T09:55:00Z" }])
    service, telegram = card_service(card_lab(-> { status }), cards)
    widgets = []
    telegram.define_singleton_method(:send_btc_widget) { |*args| widgets << args; { "message_id" => 88 } }
    telegram.define_singleton_method(:update_btc_widget) { |*args| widgets << args }
    reply = trades_message.merge("reply_to_message" => { "message_id" => 77 })
    service.show_btc(reply.merge("chat" => { "id" => 1, "type" => "group" }))
    assert_empty widgets
    service.show_btc(reply)
    assert_equal 1, widgets.size
    assert_operator Zlib::Deflate.deflate(widgets[0][1], 9).bytesize, :<=, 4096
    assert_includes widgets[0].last, "Вхід трейдера · 100.0"
    assert_includes widgets[0].last, "Ціна на момент сигналу · 101"
    assert_includes widgets[0].last, "10:00:00 UTC"
    quote.merge!("last" => "103", "exchange_updated_at" => "2026-12-19T10:01:00Z")
    service.refresh_cards
    assert_equal 88, widgets.last[1]
    assert_equal %w[102 103], JSON.parse(widgets.last[2]).fetch("p").map(&:last)
    assert_equal 77, cards.find(chat_id: 1, ref: "17")[:message_id]
  end

  def test_btc_without_signal_or_with_unsupported_widget_keeps_text
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 1, ref: "17", message_id: 77)
    cards.annotate(1, "17", owner: owner(1))
    status = card_status(instrument: "BTC-USDT-SWAP", quote: { "last" => "102", "status" => "fresh", "fetched_at" => "2026-12-19T10:00:00Z" })
    service, telegram = card_service(card_lab(-> { status }), cards)
    reply = trades_message.merge("reply_to_message" => { "message_id" => 77 })
    service.show_btc(reply)
    assert_includes telegram.sent.last[:text], "Ціна на момент сигналу · —"
    status["timeline"] = [{ "kind" => "opened", "signal_price" => "101" }]
    telegram.define_singleton_method(:send_btc_widget) { |*| raise Bot::TelegramAPI::Error.new("unsupported", status: 400) }
    service.show_btc(reply)
    assert_includes telegram.sent.last[:text], "Ціна на момент сигналу · 101"
    assert_nil cards.find(chat_id: 1, ref: "17")[:btc_preview]
  end

  def trades_message(from: 1, type: "private")
    { "text" => "/trades", "from" => { "id" => from, "language_code" => "uk" }, "chat" => { "id" => from, "type" => type } }
  end

  def test_trades_shows_a_brokers_filtered_page_and_explains_itself_otherwise
    service, telegram, trades = trades_service([user(1), user(2, role: "client")])
    service.show_trades(trades_message, "#{CODE} mu 30d")
    assert_equal [[:show, 1, [CODE, "MU", nil, "30d"], "uk"]], trades.calls

    service.show_trades(trades_message, "#{CODE} mu btc")
    assert_includes telegram.sent.last[:text], "/trades <код> [MU] [long|short] [7d|30d|90d]"
    service.show_trades(trades_message(from: 2), CODE)
    assert_equal "Стеження за трейдерами доступне брокерам.", telegram.sent.last[:text]
    before = telegram.sent.size
    service.show_trades(trades_message(type: "group"), CODE)
    assert_equal [before, 1], [telegram.sent.size, trades.calls.size], "nothing in a group"

    trades.failure = Bot::PrismHubClient::Unavailable.new("down")
    service.show_trades(trades_message, CODE)
    assert_equal "Угоди трейдера зараз недоступні. Спробуйте трохи пізніше.", telegram.sent.last[:text]
  end

  def test_a_press_on_a_trades_page_reaches_trader_trades_and_a_stale_one_says_so
    service, telegram, trades = trades_service
    service.take_offer(callback("o:trades_more:123"), "trades_more", "123")
    assert_equal [[:press, 1, 55, "trades_more", "123", "uk"]], trades.calls
    assert_equal [nil], telegram.answers

    trades.failure = Bot::TraderTrades::Gone.new("gone")
    service.take_offer(callback("o:trades_refresh:123"), "trades_refresh", "123")
    assert_equal "Ця сторінка вже не оновлюється. Надішліть /trades ще раз.", telegram.answers.last
  end

  def test_watching_one_position_pins_and_refreshes_only_until_unsubscribe
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 1, ref: "42", message_id: 55)
    status = card_status(leverage: "100", plan: nil)
    reads = 0
    lab = card_lab(-> { reads += 1; status })
    lab.define_singleton_method(:remove_position_watch) do |owner:, unique_code:, position:|
      calls << [:remove, owner, unique_code, position]
    end
    service, telegram = card_service(lab, cards)
    service.take_offer(callback("o:watch:42"), "watch", "42")
    assert_equal [[:add, owner(1), CODE, "123"]], lab.calls
    assert_equal [[:pin, 1, 55]], telegram.pins
    assert_equal "o:unwatch:42", telegram.edits.last.dig(:reply_markup, :inline_keyboard, 0, 0, :callback_data)
    status["mark_price"] = "104"
    service.refresh_cards
    assert_includes telegram.edits.last.fetch(:text), "104"
    service.take_offer(callback("o:unwatch:42"), "unwatch", "42")
    assert_equal [:remove, owner(1), CODE, "123"], lab.calls.last
    assert_equal [:unpin, 1, 55], telegram.pins.last
    assert_equal "done", cards.find(chat_id: 1, ref: "42")[:state]
    before = [reads, telegram.edits.size]
    service.refresh_cards
    assert service.close_living_card(1, "42")
    assert_equal before, [reads, telegram.edits.size]
  end

  def test_a_watched_position_shows_the_live_ticker_on_top_its_timeline_newest_first_and_replies_with_each_new_status
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 1, ref: "42", message_id: 55)
    opened = { "kind" => "opened", "at" => "2026-12-03T12:30:00.000Z", "observed_at" => "2026-12-03T12:30:20.000Z", "signal_price" => "100.5" }
    quote = { "source" => "okx.market.tickers", "status" => "fresh", "last" => "102.0", "exchange_updated_at" => "2026-12-03T12:31:07.250Z" }
    status = card_status(plan: nil, mark_price: "999.0", quote: quote, timeline: [opened])
    lab = card_lab(-> { status })
    service, telegram = card_service(lab, cards)

    service.take_offer(callback("o:watch:42"), "watch", "42")
    card = telegram.edits.last.fetch(:text)
    assert_equal <<~TEXT.chomp, card
      📌 Стежу · LONG ETH
      Ціна 102
      Рух для позиції: +2% від входу трейдера · +1.49% від сигналу
      оновлено 12:31:07 UTC

      Хронологія (UTC):
      12:30 · трейдер відкрив позицію · ціна 100
      Сигнал через 20 с · ціна 100.5
    TEXT
    refute_includes card, "999", "the price is the public ticker, not the trader's mark"
    assert_empty telegram.sent, "what the card already shows is not repeated as a reply"

    resized = { "kind" => "updated", "at" => "2026-12-03T12:40:00.000Z", "observed_at" => "2026-12-03T12:40:00.000Z", "size" => "2.5", "previous_size" => "1" }
    status = status.merge("quote" => quote.merge("last" => "103.0"), "timeline" => [opened, resized])
    service.refresh_cards
    service.refresh_cards
    assert_equal ["Хронологія (UTC):", "12:40 · розмір 1 → 2.5", "12:30 · трейдер відкрив позицію · ціна 100", "Сигнал через 20 с · ціна 100.5"],
                 telegram.edits.last.fetch(:text).split("\n\n").last.lines(chomp: true)
    assert_equal [{ chat_id: 1, text: "LONG ETH · 12:40 · розмір 1 → 2.5", reply_to: 55, reply_markup: nil }], telegram.sent,
                 "a new status is told once, as a reply to the card"

    closed = { "kind" => "closed", "at" => "2026-12-03T13:42:00.000Z", "observed_at" => "2026-12-03T13:42:30.000Z", "close_price" => "103" }
    status = status.merge("status" => "closed", "close_price" => "103", "quote" => nil, "timeline" => [opened, resized, closed])
    assert service.close_living_card(1, "42")
    assert_equal <<~TEXT.chomp, telegram.edits.last.fetch(:text)
      🔀 Трейдер закрив · LONG ETH · вхід 100 → вихід 103 (+3%) · ✅
      Комісії трейдера: даних немає
      Тривала 1 год 12 хв

      Хронологія (UTC):
      13:42 · ставка закрита · вихід 103
      12:40 · розмір 1 → 2.5
      12:30 · трейдер відкрив позицію · ціна 100
      Сигнал через 20 с · ціна 100.5
    TEXT
    assert_equal "LONG ETH · 13:42 · ставка закрита · вихід 103", telegram.sent.last[:text]
    assert_equal 2, telegram.sent.size
    assert_equal [:unpin, 1, 55], telegram.pins.last
  end

  def offered_card(cards, **extra)
    cards.remember(chat_id: 1, ref: "42", message_id: 55)
    cards.annotate(1, "42", owner: owner(1), opening_text: "🟢 LONG ETH · 20×\nВхід 100", **extra)
  end

  def test_refreshing_an_opening_card_keeps_the_okx_demo_button_in_the_pilot_chat
    cards = Bot::PositionCards.new
    offered_card(cards)
    status = card_status(plan: nil, quote: nil, timeline: [])
    service, telegram = card_service(card_lab(-> { status }), cards)

    Bot::OkxDemo.stub(:allowed?, ->(chat_id) { chat_id.to_s == "1" }) { service.refresh_cards }

    rows = telegram.edits.last.fetch(:reply_markup).fetch(:inline_keyboard)
    assert_equal Bot::PositionCardLabels.opening_keyboard("uk", "42")[:inline_keyboard], rows[0...-1]
    assert_equal ["od:choose:42"], rows.last.map { |button| button[:callback_data] }
  end

  def test_an_unaccepted_opening_card_shows_price_and_timeline_above_the_original_text_and_keeps_its_buttons
    cards = Bot::PositionCards.new
    preview = { url: "https://example.com/eth", prefer_small_media: true }
    offered_card(cards, opening_preview: preview)
    opened = { "kind" => "opened", "at" => "2026-12-03T12:30:00.000Z", "observed_at" => "2026-12-03T12:30:20.000Z", "signal_price" => "100.5" }
    resized = { "kind" => "updated", "at" => "2026-12-03T12:40:00.000Z", "size" => "2.5", "previous_size" => "1" }
    quote = { "source" => "okx.market.tickers", "status" => "fresh", "last" => "102.0", "exchange_updated_at" => "2026-12-03T12:41:07.250Z" }
    status = card_status(plan: nil, quote: quote, timeline: [opened, resized])
    service, telegram = card_service(card_lab(-> { status }), cards)

    service.refresh_cards
    edit = telegram.edits.last
    parts = edit.fetch(:text).split("\n\n")
    assert_includes parts.first, "Ціна 102"
    assert_includes parts.first, "оновлено 12:41:07 UTC"
    assert_equal ["Хронологія (UTC):", "12:40 · розмір 1 → 2.5", "12:30 · трейдер відкрив позицію · ціна 100", "Сигнал через 20 с · ціна 100.5"],
                 parts[1].lines(chomp: true)
    assert_equal "🟢 LONG ETH · 20×\nВхід 100", parts.last
    assert_equal Bot::PositionCardLabels.opening_keyboard("uk", "42"), edit.fetch(:reply_markup)
    assert_equal preview, edit.fetch(:link_preview_options)
    assert_empty telegram.sent, "a card nobody follows is refreshed quietly"
    assert_equal "offered", cards.find(chat_id: 1, ref: "42")[:state]

    service.refresh_cards
    assert_equal 1, telegram.edits.size, "an unchanged card is not edited again"
  end

  def test_short_card_separates_price_from_position_move_and_signal_from_trader_entry
    cards = Bot::PositionCards.new
    offered_card(cards)
    opened = { "kind" => "opened", "at" => "2026-12-03T08:53:00Z",
               "observed_at" => "2026-12-03T08:58:09Z", "signal_price" => "47001" }
    quote = { "status" => "fresh", "last" => "47124.2", "exchange_updated_at" => "2026-12-03T11:08:28Z" }
    status = card_status(open_price: "47000", quote: quote, timeline: [opened]).merge("side" => "short")
    service, telegram = card_service(card_lab(-> { status }), cards)

    service.refresh_cards
    body = telegram.edits.last.fetch(:text)
    assert_equal ["Ціна 47124.2", "Рух для позиції: −0.26% від входу трейдера · −0.26% від сигналу",
                  "оновлено 11:08:28 UTC"], body.lines(chomp: true).first(3)
    assert_includes body, "08:53 · трейдер відкрив позицію · ціна 47000\nСигнал через 5 хв 9 с · ціна 47001"

    status = status.merge("timeline" => [opened.merge("observed_at" => nil)])
    service.refresh_cards
    assert_includes telegram.edits.last.fetch(:text), "08:53 · трейдер відкрив позицію · ціна 47000\nСигнал · ціна 47001"
  end

  def test_an_opening_card_without_its_owner_is_left_as_sent
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 1, ref: "42", message_id: 55)
    cards.annotate(1, "42", opening_text: "🟢 LONG ETH")
    reads = 0
    service, telegram = card_service(card_lab(-> { reads += 1; card_status }), cards)
    service.refresh_cards
    assert_equal [0, []], [reads, telegram.edits]
  end

  def test_a_closed_opening_card_is_left_for_the_close_and_forgotten_after_the_grace
    cards = Bot::PositionCards.new
    offered_card(cards)
    closed_at = (Time.now.utc - 30).iso8601
    status = card_status(status: "closed", close_price: "103", exchange_closed_at: closed_at)
    reads = 0
    service, telegram = card_service(card_lab(-> { reads += 1; status }), cards)
    service.refresh_cards
    assert_empty telegram.edits
    refute_equal false, cards.find(chat_id: 1, ref: "42")[:live], "the relay may still replace it with the close"

    status = status.merge("exchange_closed_at" => (Time.now.utc - (21 * 60)).iso8601)
    service.refresh_cards
    assert_equal false, cards.find(chat_id: 1, ref: "42")[:live]
    service.refresh_cards
    assert_equal [2, []], [reads, telegram.edits]
  end

  def test_an_offered_card_shows_a_fresh_quote_when_the_trader_entry_is_hidden
    cards = Bot::PositionCards.new
    offered_card(cards)
    status = card_status(open_price: nil, quote: { "status" => "fresh", "last" => "102",
                                                   "fetched_at" => "2026-12-03T12:41:07Z" })
    service, telegram = card_service(card_lab(-> { status }), cards)

    service.refresh_cards

    assert_equal ["Ціна 102", "оновлено 12:41:07 UTC"], telegram.edits.last.fetch(:text).lines(chomp: true).first(2)
  end

  def test_a_long_timeline_keeps_the_newest_events_on_top_and_the_opening_at_the_bottom
    cards = Bot::PositionCards.new
    offered_card(cards)
    opened = { "kind" => "opened", "at" => "2026-12-03T12:30:00Z" }
    updates = 250.times.map do |i|
      { "kind" => "updated", "at" => "2026-12-03T12:40:00Z", "size" => (1001 + i).to_s, "previous_size" => (1000 + i).to_s }
    end
    quote = { "status" => "fresh", "last" => "102", "fetched_at" => "2026-12-03T12:41:07Z" }
    status = card_status(timeline: [opened, *updates], quote: quote)
    service, telegram = card_service(card_lab(-> { status }), cards)

    service.refresh_cards

    body = telegram.edits.last.fetch(:text)
    assert_operator body.length, :<=, Bot::TelegramAPI::MAX_TEXT_CHARS
    price, history, original = body.split("\n\n")
    assert_includes price, "Ціна 102"
    assert_equal ["12:40 · розмір 1249 → 1250", "12:40 · розмір 1248 → 1249"], history.lines(chomp: true).drop(1).first(2)
    assert_equal ["…", "12:30 · трейдер відкрив позицію · ціна 100"], history.lines(chomp: true).last(2)
    assert_equal "🟢 LONG ETH · 20×\nВхід 100", original
  end

  def test_first_timeline_seen_on_close_still_announces_the_close
    status = card_status
    service, telegram, cards = followed(-> { status })
    closed = { "kind" => "closed", "at" => "2026-12-03T13:42:00Z", "close_price" => "103" }
    status = card_status(status: "closed", close_price: "103", timeline: [closed])

    assert service.close_living_card(1, "42")
    assert service.close_living_card(1, "42")
    assert_equal ["🔔 LONG ETH · час закрити паперову копію. OKX підтвердила закриття трейдера. Ціна виходу трейдера: 103.\nГіпотетично, якби ви вийшли разом із трейдером: ≈ +11.32 USDT до врахування витрат"],
                 telegram.sent.map { |message| message[:text] }
    assert_equal :sent, cards.find(chat_id: 1, ref: "42")[:close_notice]
  end

  def test_watching_reports_the_position_error_from_trading_lab
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 1, ref: "42", message_id: 55)
    status = card_status
    lab = card_lab(-> { status })
    service, telegram = card_service(lab, cards)

    { "position_watch_limit" => "Досягнуто ліміту підписок на позиції.",
      "position_unavailable" => "Ця позиція вже недоступна для підписки." }.each do |code, message|
      lab.define_singleton_method(:add_position_watch) do |**|
        raise Bot::TradingLabAPI::JobError.new(409, code)
      end
      service.take_offer(callback("o:watch:42"), "watch", "42")
      assert_equal message, telegram.answers.last
    end
    assert_empty telegram.pins
    assert_equal "offered", cards.find(chat_id: 1, ref: "42")[:state]
  end

  def test_hiding_an_opening_suppresses_repeated_delivery_and_close
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 1, ref: "42", message_id: 55)
    service, telegram = card_service(card_lab(-> { flunk "hidden opening was polled" }), cards)
    2.times { service.take_offer(callback("o:hide:42"), "hide", "42") }
    assert_equal [{ chat_id: 1, message_id: 55 }], telegram.deleted
    assert_equal "done", cards.remember(chat_id: 1, ref: "42", message_id: 99)[:state]
    assert service.close_living_card(1, "42")
    service.refresh_cards
    assert_empty telegram.edits
  end

  def test_a_card_too_old_to_delete_is_emptied_instead_of_retried_forever
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 1, ref: "42", message_id: 55)
    service, telegram = card_service(card_lab(-> { flunk "hidden opening was polled" }), cards)
    telegram.delete_failure = Bot::TelegramAPI::Error.new("Bad Request: message can't be deleted")
    service.take_offer(callback("o:hide:42", language: "en"), "hide", "42")
    assert_equal "done", cards.find(chat_id: 1, ref: "42")[:state]
    assert_equal ["Position hidden.", { inline_keyboard: [] }], telegram.edits.last.values_at(:text, :reply_markup)
    other = Bot::TelegramAPI::Error.new("Too Many Requests")
    cards.remember(chat_id: 1, ref: "43", message_id: 56)
    telegram.delete_failure = other
    service.take_offer(callback("o:hide:43").merge("message" => { "message_id" => 56, "chat" => { "id" => 1, "type" => "private" } }), "hide", "43")
    assert_equal "stopping", cards.find(chat_id: 1, ref: "43")[:state], "any other failure is retried"
  end

  def test_the_unfollow_text_follows_the_cards_language
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 1, ref: "42", message_id: 55)
    lab = card_lab(-> { card_status })
    lab.define_singleton_method(:remove_position_watch) { |owner:, unique_code:, position:| calls << [:remove, owner, unique_code, position] }
    service, telegram = card_service(lab, cards)
    service.take_offer(callback("o:watch:42", language: "en"), "watch", "42")
    service.take_offer(callback("o:unwatch:42", language: "en"), "unwatch", "42")
    assert_equal "Position unfollowed.", telegram.edits.last.fetch(:text)
  end

  def test_accept_and_cancel_change_only_the_card_and_remove_the_separate_prompt
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 1, ref: "42", message_id: 55)
    cards.annotate(1, "42", decision_message_id: 56)
    status = card_status
    lab = card_lab(-> { status })
    calls = []
    lab.define_singleton_method(:accept_opening) do |owner:, id:|
      calls << [:accept, owner, id]
      { "accepted" => true, "instrument" => "ETH-USDT-SWAP", "plan" => CARD_PLAN }
    end
    lab.define_singleton_method(:cancel_accepted_opening) do |owner:, id:|
      calls << [:cancel, owner, id]
      { "cancelled" => true }
    end
    service, telegram = card_service(lab, cards)
    accept = callback("o:paper_accept:42")
    service.take_offer(accept, "paper_accept", "42")
    assert_empty calls, "the card itself is not the decision prompt"
    accept.fetch("message")["message_id"] = 56
    service.take_offer(accept, "paper_accept", "42")
    service.take_offer(accept, "paper_accept", "42")

    assert_equal [[:accept, owner(1), "42"]], calls
    assert_equal [{ chat_id: 1, message_id: 56 }], telegram.deleted
    assert_equal 55, telegram.edits.last[:message_id]
    assert_equal "o:paper_cancel:42", telegram.edits.last[:reply_markup][:inline_keyboard].first.first[:callback_data]
    assert_equal [[:pin, 1, 55]], telegram.pins
    status = card_status(mark_price: "104.0")
    service.refresh_cards
    assert_equal "o:paper_cancel:42", telegram.edits.last[:reply_markup][:inline_keyboard].first.first[:callback_data]

    cancel = callback("o:paper_cancel:42")
    service.take_offer(cancel, "paper_cancel", "42")
    assert_equal [:cancel, owner(1), "42"], calls.last
    assert_equal [[:pin, 1, 55], [:unpin, 1, 55]], telegram.pins
    assert_equal 55, telegram.edits.last[:message_id]
    assert_includes telegram.edits.last[:text], "Паперову підписку скасовано"
    assert_empty telegram.sent, "no new position card or result message"
  end

  def test_paper_entry_on_the_original_card_accepts_and_pins_once
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 1, ref: "42", message_id: 55)
    calls = []
    lab = card_lab(-> { card_status })
    lab.define_singleton_method(:accept_opening) do |owner:, id:|
      calls << [owner, id]
      { "accepted" => true, "instrument" => "ETH-USDT-SWAP", "plan" => CARD_PLAN }
    end
    service, telegram = card_service(lab, cards)
    entry = callback("o:paper_entry:42")
    entry.fetch("message")["message_id"] = 56
    service.take_offer(entry, "paper_entry", "42")
    assert_empty calls

    entry.fetch("message")["message_id"] = 55
    2.times { service.take_offer(entry, "paper_entry", "42") }

    assert_equal [[owner(1), "42"]], calls
    assert_equal [55], telegram.edits.map { |edit| edit[:message_id] }
    assert_equal [[:pin, 1, 55]], telegram.pins
    assert_empty telegram.sent
  end

  def test_skip_removes_only_the_prompt_and_makes_stale_accept_inert
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 1, ref: "42", message_id: 55)
    cards.annotate(1, "42", decision_message_id: 56)
    service, telegram = card_service(card_lab(-> { card_status }), cards)
    pressed = callback("o:paper_skip:42")
    pressed.fetch("message")["message_id"] = 56
    service.take_offer(pressed, "paper_skip", "42")
    service.take_offer(pressed, "paper_accept", "42")

    assert_equal [{ chat_id: 1, message_id: 56 }], telegram.deleted
    assert_equal "skipped", cards.find(chat_id: 1, ref: "42")[:decision]
    assert_empty telegram.pins
    assert_empty telegram.edits
    assert_empty telegram.sent
  end

  def test_saying_yes_turns_the_opening_message_into_the_card_of_the_copy
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 1, ref: "42", message_id: 55)
    service, telegram = card_service(card_lab(-> { card_status }), cards)

    service.take_offer(callback("o:follow:42"), "follow", "42")

    edit = telegram.edits.last
    assert_equal [1, 55], [edit[:chat_id], edit[:message_id]]
    assert_equal <<~TEXT.chomp, edit[:text]
      📌 Копіюю · LONG ETH ×5
      Маржа 75.47 USDT · стоп 95.0 · ризик ≤ 20.0 USDT
      Трейдер: 102 (+2% від входу 100) · 12:31 UTC
    TEXT
    assert_equal "o:paper_cancel:42", edit[:reply_markup][:inline_keyboard].first.first[:callback_data]
    assert_equal [[:pin, 1, 55]], telegram.pins
    assert_empty telegram.sent, "nothing new is sent"
    assert_equal "following", cards.find(chat_id: 1, ref: "42")[:state]
  end

  def followed(status_proc, plan: CARD_PLAN, cards: Bot::PositionCards.new, bot_username: nil)
    cards.remember(chat_id: 1, ref: "42", message_id: 55)
    lab = card_lab(status_proc)
    lab.define_singleton_method(:focus_opening) { |owner:, id:| { "instrument" => "ETH-USDT-SWAP", "plan" => plan } }
    service, telegram = card_service(lab, cards, bot_username: bot_username)
    service.take_offer(callback("o:follow:42"), "follow", "42")
    [service, telegram, cards]
  end

  def test_a_followed_card_is_kept_current_and_its_close_edits_that_same_message
    status = card_status
    service, telegram, cards = followed(-> { status }, bot_username: BOT)
    edits = telegram.edits.size

    service.refresh_cards
    assert_equal edits, telegram.edits.size, "an unchanged card is not edited again"
    status = card_status(mark_price: "104.0", last_seen_at: "2026-12-03T12:32:05.000Z")
    service.refresh_cards
    assert_includes telegram.edits.last[:text], "Трейдер: 104 (+4% від входу 100) · 12:32 UTC"

    status = card_status(status: "closed", close_price: "103.0", exchange_closed_at: Time.now.utc.iso8601)
    service.refresh_cards
    closed = telegram.edits.last
    assert_equal <<~TEXT.chomp, closed[:text]
      🔀 Трейдер закрив · закрийте копію
      LONG ETH · вхід 100 → вихід 103 (+3%) · ✅
      Комісії трейдера: даних немає
      Гіпотетично, якби ви вийшли разом із трейдером: ≈ +11.32 USDT до врахування витрат
    TEXT
    assert_equal [{ text: "✅ Я закрив", callback_data: "k:42" }], closed[:reply_markup][:inline_keyboard].first
    assert_equal "https://t.me/#{BOT}?start=legend_fees", closed.dig(:reply_markup, :inline_keyboard, 1, 1, :url)
    assert_equal 55, closed[:message_id]
    assert_equal "closed", cards.find(chat_id: 1, ref: "42")[:state]
    assert service.close_living_card(1, "42"), "a card that shows its close says so"
    service.refresh_cards
    assert_equal 1, telegram.sent.size
    assert_equal 55, telegram.sent.first[:reply_to]
    assert_equal "🔔 LONG ETH · час закрити паперову копію. OKX підтвердила закриття трейдера. Ціна виходу трейдера: 103.\nГіпотетично, якби ви вийшли разом із трейдером: ≈ +11.32 USDT до врахування витрат",
                 telegram.sent.first[:text]
  end

  def test_paper_entry_reports_the_followers_short_once_using_both_notionals
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 1, ref: "42", message_id: 55)
    plan = CARD_PLAN.merge("side" => "short", "margin" => "20", "fee_bps_per_side" => 5, "slippage_bps_per_side" => 10)
    status = card_status(side: "short", open_price: "99", plan: plan)
    lab = card_lab(-> { status })
    lab.define_singleton_method(:accept_opening) do |owner:, id:|
      { "accepted" => true, "instrument" => "ETH-USDT-SWAP", "plan" => plan }
    end
    service, telegram = card_service(lab, cards)
    service.take_offer(callback("o:paper_entry:42"), "paper_entry", "42")
    status = status.merge("status" => "closed", "timeline" => [{ "kind" => "closed", "close_price" => "90", "at" => Time.now.utc.iso8601 }])
    2.times { service.refresh_cards }

    report = <<~TEXT.chomp
      Паперова копія ≈ +9.72 USDT (+48.58% на маржу)
      Вхід 100 → вихід трейдера 90 · маржа 20 USDT · 5×
      Комісії ≈ 0.095 USDT · прослизання ≈ 0.19 USDT · без фандингу
    TEXT
    assert_equal 1, telegram.sent.size
    assert_includes telegram.sent.first[:text], report
    assert_includes telegram.edits.last[:text], report
    assert_includes cards.find(chat_id: 1, ref: "42")[:summary], report
  end

  def test_flat_paper_trade_loses_costs_and_missing_rates_do_not_mean_zero
    service, = card_service(card_lab(-> { card_status }), Bot::PositionCards.new)
    plan = CARD_PLAN.merge("verdict" => "reduced", "margin" => "20", "fee_bps_per_side" => 5, "slippage_bps_per_side" => 10)
    status = card_status(status: "closed", close_price: "100", plan: plan)
    assert_includes service.send(:result_line, "en", status), "Paper copy ≈ -0.30 USDT (−1.5% on margin)"
    plan.delete("fee_bps_per_side")
    assert_includes service.send(:result_line, "en", status), "before costs"
  end

  def test_a_refused_pin_at_close_still_sends_the_exit_reminder_once
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 1, ref: "42", message_id: 55)
    status = card_status
    lab = card_lab(-> { status })
    lab.define_singleton_method(:accept_opening) do |owner:, id:|
      { "accepted" => true, "instrument" => "ETH-USDT-SWAP", "plan" => CARD_PLAN }
    end
    service, telegram = card_service(lab, cards)
    status = card_status(status: "closed", close_price: "103.0", exchange_closed_at: Time.now.utc.iso8601)
    service.take_offer(callback("o:paper_entry:42"), "paper_entry", "42")
    assert cards.find(chat_id: 1, ref: "42")[:pin_pending], "a position that closed before the click was not pinned yet"

    telegram.instance_variable_set(:@pin_failure, Bot::TelegramAPI::Error.new("Bad Request: not enough rights to pin a message"))
    2.times { service.refresh_cards }

    assert_includes telegram.edits.last[:text], "🔀 Трейдер закрив · закрийте копію"
    assert_equal ["🔔 LONG ETH · час закрити паперову копію. OKX підтвердила закриття трейдера. Ціна виходу трейдера: 103.\nГіпотетично, якби ви вийшли разом із трейдером: ≈ +11.32 USDT до врахування витрат"],
                 telegram.sent.map { |message| message[:text] }
    assert_equal "closed", cards.find(chat_id: 1, ref: "42")[:state]
  end

  def test_a_close_without_exit_price_does_not_use_the_last_mark_as_exit
    status = card_status
    service, telegram, = followed(-> { status })
    status = card_status(status: "closed", close_price: nil, mark_price: "107")

    service.refresh_cards

    assert_includes telegram.edits.last[:text], "вихід —"
    refute_includes telegram.edits.last[:text], "107"
    assert_equal ["🔔 LONG ETH · час закрити паперову копію. OKX підтвердила закриття трейдера.\nПаперова копія: бракує даних для розрахунку."],
                 telegram.sent.map { |message| message[:text] }
  end

  def test_a_stale_open_snapshot_never_overwrites_a_confirmed_close
    refresh_started = Queue.new
    release_refresh = Queue.new
    status = card_status
    status_reader = lambda do
      if Thread.current[:position_refresh]
        refresh_started << true
        release_refresh.pop(timeout: 5) || raise("refresh was not released")
        card_status(mark_price: "111.0")
      else
        status
      end
    end
    service, telegram, cards = followed(status_reader)
    refresh = Thread.new do
      Thread.current[:position_refresh] = true
      service.refresh_cards
    end
    assert refresh_started.pop(timeout: 5), "refresh has read the prior card state"

    status = card_status(status: "closed", close_price: "103.0")
    assert service.close_living_card(1, "42")
    closed_edit = telegram.edits.last
    release_refresh << true
    refresh.value

    assert_equal closed_edit, telegram.edits.last
    assert_equal "k:42", telegram.edits.last.dig(:reply_markup, :inline_keyboard, 0, 0, :callback_data)
    assert_equal "closed", cards.find(chat_id: 1, ref: "42")[:state]
  ensure
    release_refresh << true if refresh&.alive?
    refresh&.join
  end

  def test_two_openings_for_the_same_instrument_keep_separate_cards
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 1, ref: "42", message_id: 55)
    cards.remember(chat_id: 1, ref: "43", message_id: 56)
    status = card_status
    service, telegram = card_service(card_lab(-> { status }), cards)

    service.take_offer(callback("o:follow:42"), "follow", "42")
    second = callback("o:follow:43").tap { |value| value["message"]["message_id"] = 56 }
    service.take_offer(second, "follow", "43")

    assert_equal [55, 56], telegram.edits.map { |edit| edit[:message_id] }
    assert_empty telegram.sent
    status = card_status(status: "closed", close_price: "103.0")
    assert service.close_living_card(1, "42")
    assert_equal 55, telegram.edits.last[:message_id]
    assert_equal "following", cards.find(chat_id: 1, ref: "43")[:state]
  end

  def test_refresh_ignores_a_close_owned_by_the_unaccepted_offer_relay
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 1, ref: "42", message_id: 55)
    cards.advance(1, "42", from: "offered", to: "closing", replacing: true)
    service, telegram = card_service(card_lab(-> { flunk "the relay owns this close" }), cards)

    service.refresh_cards

    assert_empty telegram.edits
    assert_empty telegram.sent
  end

  def test_a_close_the_relay_never_showed_is_shown_after_its_window
    status = card_status(status: "closed", close_price: "103.0", exchange_closed_at: (Time.now.utc - 21 * 60).iso8601)
    service, telegram, cards = followed(-> { status })
    service.refresh_cards
    assert_equal "closed", cards.find(chat_id: 1, ref: "42")[:state]
    assert_equal [55], telegram.sent.map { |message| message[:reply_to] }
  end

  def test_someone_who_only_watched_gets_what_happened_not_a_request_to_close_a_copy
    status = card_status(plan: nil)
    service, telegram, cards = followed(-> { status }, plan: { "verdict" => "no_budget" }, bot_username: BOT)
    assert_includes telegram.edits.last[:text], "📌 Стежу · LONG ETH"
    status = card_status(status: "closed", close_price: "103.0", plan: nil)

    assert service.close_living_card(1, "42")

    assert_equal "🔀 Трейдер закрив · LONG ETH · вхід 100 → вихід 103 (+3%) · ✅\nКомісії трейдера: даних немає", telegram.edits.last[:text]
    assert_equal %w[legend_pnl legend_fees], telegram.edits.last.dig(:reply_markup, :inline_keyboard).flatten.map { |button| button.fetch(:url).split("=").last }, "help only, no copy action"
    assert_equal [55], telegram.sent.map { |message| message[:reply_to] }
    assert_empty telegram.pins
    assert_equal "done", cards.find(chat_id: 1, ref: "42")[:state]
  end

  def test_a_definitively_missing_card_is_terminal_and_not_refreshed
    status_reads = 0
    status = card_status
    service, telegram, cards = followed(-> { status_reads += 1; status })
    status = card_status(status: "closed", close_price: "103.0")
    telegram.edit_failure = Bot::TelegramAPI::Error.new("Bad Request: message to edit not found")

    refute service.close_living_card(1, "42"), "the caller may send the close since this message is gone"
    assert_empty telegram.sent
    card = cards.find(chat_id: 1, ref: "42")
    assert_equal "unavailable", card[:state]
    assert_equal :missing, card[:delivery]
    reads = status_reads
    service.refresh_cards
    refute service.close_living_card(1, "42")
    assert_equal reads, status_reads
  end

  def test_a_blocked_chat_marks_the_card_undeliverable_and_stops_refresh
    status_reads = 0
    status = card_status
    service, telegram, cards = followed(-> { status_reads += 1; status })
    status = card_status(status: "closed", close_price: "103.0")
    telegram.edit_failure = Bot::TelegramAPI::Error.new("Forbidden: bot was blocked", status: 403)

    assert_equal :undeliverable, service.close_living_card(1, "42")
    assert_empty telegram.sent
    assert_equal "unavailable", cards.find(chat_id: 1, ref: "42")[:state]
    reads = status_reads
    service.refresh_cards
    assert_equal :undeliverable, service.close_living_card(1, "42")
    assert_equal reads, status_reads
  end

  def test_an_ambiguous_close_edit_error_keeps_the_same_message_pending
    status = card_status
    service, telegram, cards = followed(-> { status })
    status = card_status(status: "closed", close_price: "103.0")
    telegram.edit_failure = Bot::TelegramAPI::Error.new("Telegram API request timed out")

    assert_raises(Bot::PrismHubClient::Unavailable) { service.close_living_card(1, "42") }
    assert_empty telegram.sent
    assert_equal "closing", cards.find(chat_id: 1, ref: "42")[:state]

    telegram.edit_failure = nil
    assert service.close_living_card(1, "42")
    assert_equal 55, telegram.edits.last[:message_id]
    assert_equal [55], telegram.sent.map { |message| message[:reply_to] }
  end

  def test_two_closers_at_once_edit_once
    status = card_status
    service, telegram, = followed(-> { status })
    status = card_status(status: "closed", close_price: "103.0")
    edits = telegram.edits.size
    4.times.map { Thread.new { service.close_living_card(1, "42") } }.each(&:value)
    assert_equal edits + 1, telegram.edits.size
    assert_equal [55], telegram.sent.map { |message| message[:reply_to] }
  end

  def test_a_restart_never_repeats_the_close_edit
    Dir.mktmpdir do |dir|
      status = card_status
      service, telegram, = followed(-> { status }, cards: Bot::PositionCards.new(state_dir: dir))
      status = card_status(status: "closed", close_price: "103.0")
      assert service.close_living_card(1, "42")

      restarted, telegram2 = card_service(card_lab(-> { status }), Bot::PositionCards.new(state_dir: dir))
      assert restarted.close_living_card(1, "42")
      restarted.refresh_cards
      assert_equal [55], telegram.sent.map { |message| message[:reply_to] }
      assert_empty telegram2.sent
      assert_empty telegram2.edits
    end
  end

  def test_i_closed_it_leaves_a_summary_in_the_same_message
    status = card_status
    service, telegram, cards = followed(-> { status })
    status = card_status(status: "closed", close_price: "103.0")
    service.close_living_card(1, "42")

    service.copy_closed(callback("k:42"), "42")

    assert_equal "✅ Копію закрито · LONG ETH · вхід 100 → вихід 103 (+3%)\nГіпотетично, якби ви вийшли разом із трейдером: ≈ +11.32 USDT до врахування витрат",
                 telegram.edits.last[:text]
    assert_equal [[:pin, 1, 55], [:unpin, 1, 55]], telegram.pins
    assert_empty telegram.deleted
    assert_equal "done", cards.find(chat_id: 1, ref: "42")[:state]
    edits = telegram.edits.size
    service.copy_closed(callback("k:42"), "42")
    assert_equal edits, telegram.edits.size, "pressing again changes nothing"
  end

  def test_retrying_an_accepted_card_does_not_take_the_plan_twice
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 1, ref: "42", message_id: 55)
    lab = card_lab(-> { card_status })
    service, telegram = card_service(lab, cards)
    telegram.edit_failure = Bot::TelegramAPI::Error.new("temporary edit unavailable")

    service.take_offer(callback("o:follow:42"), "follow", "42")
    assert_equal "following", cards.find(chat_id: 1, ref: "42")[:state]
    assert_empty telegram.edits
    telegram.edit_failure = nil
    telegram.pin_failure = Bot::TelegramAPI::Error.new("temporary pin unavailable")
    service.take_offer(callback("o:follow:42"), "follow", "42")
    assert_equal [55], telegram.edits.map { |edit| edit[:message_id] }
    assert_empty telegram.pins
    assert cards.find(chat_id: 1, ref: "42")[:pin_pending]

    telegram.pin_failure = nil
    service.refresh_cards
    service.refresh_cards
    assert_equal [55], telegram.edits.map { |edit| edit[:message_id] }
    assert_equal [[:pin, 1, 55]], telegram.pins
    assert_equal 1, lab.calls.count { |call| call.first == :focus }
    assert_empty telegram.sent
  end

  def test_a_stale_or_unbound_offer_never_calls_the_lab
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 1, ref: "42", message_id: 55)
    lab = card_lab(-> { flunk "the offer is not bound to the card" })
    service, telegram = card_service(lab, cards)
    wrong_message = callback("o:follow:42").tap { |value| value["message"]["message_id"] = 56 }

    service.take_offer(wrong_message, "follow", "42")
    service.take_offer(callback("o:follow:43"), "follow", "43")

    assert_empty lab.calls
    assert_empty telegram.edits
    assert_equal "offered", cards.find(chat_id: 1, ref: "42")[:state]
  end

  def test_saying_yes_after_the_close_took_the_card_changes_nothing
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 1, ref: "42", message_id: 55)
    cards.advance(1, "42", from: "offered", to: "done")
    service, telegram = card_service(card_lab(-> { card_status }), cards)
    service.take_offer(callback("o:follow:42"), "follow", "42")
    assert_empty telegram.edits
    assert_empty telegram.pins
  end

  def test_the_bot_routes_i_closed_it_to_alerts
    seen = []
    watch = Object.new
    watch.define_singleton_method(:copy_closed) { |callback, ref| seen << [callback["data"], ref] }
    Bot::Bot.new(market_api: FakeMarket.new([]), telegram_api: FakeTelegram.new, lead_watch: watch).handle("callback_query" => callback("k:42"))
    Bot::Bot.new(market_api: FakeMarket.new([]), telegram_api: FakeTelegram.new, lead_watch: watch).handle("callback_query" => callback("k:x"))
    assert_equal [["k:42", "42"]], seen
  end
end
