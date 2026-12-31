# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require_relative "test_helper"
require "tmpdir"
require "zero_x_da/market/telegram_bot/quant_alerts"

class QuantAlertsTest < Minitest::Test
  Bot = ZeroXDA::Market::TelegramBot
  FIRST = Time.utc(2026, 12, 28, 14, 25)

  Lab = Struct.new(:board) do
    def quant_board = board.is_a?(Exception) ? raise(board) : board
  end

  Market = Struct.new(:users, :reads) do
    def active_users
      self.reads = reads.to_i + 1
      users
    end
  end

  class Telegram
    attr_reader :sent, :failures

    def initialize
      @sent = []
      @failures = []
    end

    def send_message(chat_id:, text:, reply_markup: nil, parse_mode: nil)
      failure = @failures.shift
      raise failure if failure

      @sent << { chat_id: chat_id, text: text, reply_markup: reply_markup, parse_mode: parse_mode }
      { "message_id" => @sent.size }
    end

    def news = @sent.map { |message| [message[:chat_id], message[:text][%r{: (.+)</b>}, 1]] }
  end

  # Trading Lab's document once `due` windows are over: `missed` of them are lost, then the last `lost` ones too.
  def board(due: 865, missed: 0, lost: 0, reason: "relay disconnected", first: FIRST, weeks: [], main: {}, **changes)
    week = (due - 1) / 2016 + 1
    { "scan_fresh" => true, "complete" => true, "main" => "kalman_twap", "start_balance" => "100.0", "shares" => 5, "min_trades" => 30,
      "windows" => { "first" => first.iso8601, "last" => (first + (due - lost - 1) * 300).iso8601, "due" => due,
                     "recorded" => due - missed - lost, "lost_in_a_row" => lost },
      "week" => { "number" => week, "ends_at" => (first + week * 7 * 86_400).iso8601 }, "weeks" => weeks,
      "gaps" => lost.zero? ? [] : [{ "from" => "", "windows" => lost, "reason" => reason }],
      "models" => { "kalman_twap" => { "trades" => 101, "wins" => 76, "net_pnl" => "5.24", "luck" => 33.42 }.merge(main) } }.merge(changes.transform_keys(&:to_s))
  end

  def finished(number, verdict = "within luck", **changes)
    { "number" => number, "verdict" => verdict, "trades" => 231, "net_pnl" => "4.47", "luck" => 49.6, **changes.transform_keys(&:to_s) }
  end

  def reading(**changes) = Bot::QuantReading.new(board(**changes))

  def user(id, role: "admin", status: "active", language: "uk")
    { "id" => "user-#{id}", "attributes" => { "role" => role, "status" => status, "telegram_user_id" => id.to_s, "language_code" => language } }
  end

  def refusal(message, status) = Bot::TelegramAPI::Error.new(message, status: status)

  # What the transport raises when no answer came.
  def no_answer(cause)
    raise cause
  rescue StandardError
    begin
      raise Bot::TelegramAPI::Error, "network"
    rescue Bot::TelegramAPI::Error => error
      error
    end
  end

  def setup
    @lab = Lab.new(board(due: 173))
    @market = Market.new([user(1)])
    @telegram = Telegram.new
    @alerts = alerts
  end

  def alerts(directory: nil)
    Bot::QuantAlerts.new(trading_lab_api: @lab, market_api: @market, telegram_api: @telegram, directory: directory,
                         web_app_url: "https://market.example/webapp/", clock: -> { Time.utc(2026, 12, 29, 5, 15) })
  end

  def pass(alerts = @alerts, **changes)
    @lab.board = board(**changes)
    alerts.tick
    @telegram.news
  end

  def test_each_change_is_told_once_and_a_short_return_is_none
    assert_equal true, @alerts.choose(1, true)
    assert_empty pass(due: 173, missed: 2)
    assert_empty pass(due: 175, missed: 2, lost: 2)
    assert_nil @market.reads, "nobody has to be looked up while there is nothing to tell"

    silent = [[1, "запис мовчить"]]
    assert_equal silent, pass(due: 176, missed: 2, lost: 3)
    assert_equal silent, pass(due: 180, missed: 2, lost: 7)
    assert_equal silent, pass(due: 182, missed: 9)
    assert_equal silent, pass(due: 185, missed: 9, lost: 3)
    assert_equal silent, pass(due: 186, missed: 12, complete: false)

    back = [*silent, [1, "запис відновився"]]
    assert_equal back, pass(due: 186, missed: 12)
    assert_equal back, pass(due: 187, missed: 12)
    assert_includes @telegram.sent.last[:text], "Пропущено 10 вікон"

    week = [*back, [1, "тиждень записано"]]
    assert_equal week, pass(due: 2016, missed: 12, weeks: [finished(1)])
    assert_equal week, pass(due: 2030, missed: 12, weeks: [finished(1)])
    assert_equal [*week, [1, "тиждень 2 записано"]], pass(due: 4032, missed: 12, weeks: [finished(1), finished(2)])
    assert_equal ["HTML"], @telegram.sent.map { |message| message[:parse_mode] }.uniq
    assert_equal [nil, nil, "Подивитися підсумок", "Подивитися підсумок"],
                 @telegram.sent.map { |message| message.dig(:reply_markup, :inline_keyboard, 0, 0, :text) }
  end

  def test_what_the_screen_shows_while_turning_on_is_no_news
    @lab.board = board(due: 2100, lost: 4, weeks: [finished(1)])
    @alerts.choose(1, true)
    assert_empty pass(due: 2101, lost: 5, weeks: [finished(1)])
    assert_equal [[1, "запис відновився"]], pass(due: 2104, missed: 5, weeks: [finished(1)])
  end

  def test_a_document_that_proves_nothing_yet_leaves_the_start_to_the_next_pass
    [Bot::TradingLabAPI::Error.new("down"), {}, board(complete: false), { "complete" => true, "windows" => { "recorded" => 0 } }].each_with_index do |document, index|
      @lab.board = document
      capture_io { @alerts.choose(index, true) }
      assert @alerts.enabled?(index)
      capture_io { @alerts.tick }
    end
    @market.users = Array.new(4) { |index| user(index) }
    assert_empty pass(due: 176, lost: 3)
    assert_equal Array.new(4) { |index| [index, "запис відновився"] }, pass(due: 179, missed: 3)
  end

  def test_only_people_who_are_still_administrators_are_told_in_their_language
    @market.users = [user(1), user(2, language: "en"), user(3, role: "broker"), user(4, status: "blocked")]
    (1..5).each { |id| @alerts.choose(id, true) }
    news = [[1, "запис мовчить"], [2, "the recording is silent"]]
    assert_equal news, pass(due: 176, lost: 3)

    # The choice stays, so a role that comes back brings the news back.
    @market.users << user(5)
    assert_equal [*news, [5, "запис мовчить"]], pass(due: 177, lost: 4)
  end

  def test_turning_off_ends_the_messages_and_turning_on_twice_changes_nothing
    @alerts.choose(1, true)
    @lab.board = board(due: 176, lost: 3)
    @alerts.choose(1, true)
    assert_equal [[1, "запис мовчить"]], pass(due: 176, lost: 3)

    assert_equal false, @alerts.choose(1, false)
    refute @alerts.enabled?(1)
    assert_equal 1, pass(due: 180, missed: 3).size
  end

  def test_an_old_or_failed_scorer_cannot_announce_silence
    @alerts.choose(1, true)
    @lab.board = board(lost: 3).reject { |key, _| key == "scan_fresh" }
    @alerts.tick
    assert_empty pass(lost: 3, scan_fresh: false)
    assert_equal [[1, "запис мовчить"]], pass(lost: 3)
  end

  def test_opt_out_during_admin_lookup_invalidates_the_pending_delivery
    service = @alerts
    service.choose(1, true)
    @market.define_singleton_method(:active_users) do
      service.choose(1, false)
      users
    end
    assert_empty pass(lost: 3)
    refute service.enabled?(1)
  end

  def test_reenabling_during_delivery_preserves_the_new_baseline
    service = @alerts
    service.choose(1, true)
    calls = []
    @telegram.define_singleton_method(:send_message) do |**message|
      calls << message
      service.choose(1, false)
      service.choose(1, true)
    end
    2.times { pass(due: 4032, weeks: [finished(1), finished(2)]) }
    assert_equal 1, calls.size
    assert service.enabled?(1)
  end

  def test_catch_up_retries_weeks_in_order_with_their_own_results
    @alerts.choose(1, true)
    weeks = [finished(1), finished(2, net_pnl: "11.25")]
    @telegram.failures << refusal("Too Many Requests", 429)
    capture_io { assert_empty pass(due: 4032, weeks: weeks) }
    2.times { pass(due: 4032, weeks: weeks) }
    assert_equal [[1, "тиждень записано"], [1, "тиждень 2 записано"]], @telegram.news
    assert_includes @telegram.sent.first[:text], "+4.47"
    assert_includes @telegram.sent.last[:text], "+11.25"
  end

  def test_long_outages_have_no_single_week_denominator
    refute_includes Bot::QuantMessages.resumed(2020, "en"), "2,016"
    refute_includes Bot::QuantMessages.resumed(2020, "uk"), "із"
  end

  def test_a_choice_taken_back_during_a_pass_stays_taken_back
    @alerts.choose(1, true)
    service = @alerts
    @telegram.define_singleton_method(:send_message) { |**| service.choose(1, false) }
    pass(due: 176, lost: 3)
    refute @alerts.enabled?(1)
  end

  def test_a_message_that_never_reached_telegram_is_tried_again_and_a_doubtful_one_is_not
    again = [refusal("Too Many Requests", 429), refusal("Bad Gateway", 502), no_answer(Net::OpenTimeout), no_answer(Errno::ECONNREFUSED),
             OpenSSL::SSL::SSLError.new("SSL_connect returned=1 errno=0 state=error: certificate verify failed")]
    never = [refusal("Forbidden: bot was blocked by the user", 403), refusal("Bad Request: chat not found", 400), no_answer(Net::ReadTimeout),
             no_answer(EOFError), OpenSSL::SSL::SSLError.new("SSL_read: unexpected eof while reading")]
    (again + never).each_with_index do |failure, index|
      @telegram.sent.clear
      service = alerts
      @lab.board = board(due: 173)
      service.choose(1, true)
      @telegram.failures << failure
      assert_output(nil, /BTC experiment message failed/) { pass(service, due: 176, lost: 3) }
      pass(service, due: 177, lost: 4)
      assert_equal again.include?(failure) ? 1 : 0, @telegram.sent.size, "#{index}: #{failure.message}"
      assert service.enabled?(1)
    end
  end

  def test_one_person_does_not_stand_in_the_way_of_another
    @market.users = [user(1), user(2)]
    [1, 2].each { |id| @alerts.choose(id, true) }
    @telegram.failures << SocketError.new("no name server")
    assert_output(nil, /BTC experiment alert failed \(SocketError\)/) { assert_equal [[2, "запис мовчить"]], pass(due: 176, lost: 3) }
    assert_equal [[2, "запис мовчить"], [1, "запис мовчить"]], pass(due: 176, lost: 3)
  end

  def test_refused_markup_leaves_the_words
    @alerts.choose(1, true)
    @telegram.failures << refusal("Bad Request: can't parse entities: unsupported start tag \"tg-time\"", 400)
    assert_output(nil, /refused the markup/) { pass(due: 176, lost: 3) }
    message = @telegram.sent.fetch(0)
    assert_nil message[:parse_mode]
    assert_equal "BTC · 5 хвилин: запис мовчить\nПропущено 3 вікна поспіль, з 04:50 UTC. Немає зв’язку з біржею OKX.\n" \
                 "Збирач пробує знову щоп’ять хвилин. Вам нічого робити не треба: напишу, коли відновиться.", message[:text]
  end

  def test_the_choice_and_what_was_told_survive_a_restart
    Dir.mktmpdir do |directory|
      folder = File.join(directory, "state", "quant")
      service = alerts(directory: folder)
      service.choose(1, true)
      assert_equal 1, pass(service, due: 176, lost: 3).size
      assert_equal 0o700, File.stat(folder).mode & 0o777

      restarted = alerts(directory: folder)
      assert restarted.enabled?(1)
      refute restarted.enabled?(2)
      assert_equal 1, pass(restarted, due: 177, lost: 4).size
      assert_equal [1, "запис відновився"], pass(restarted, due: 180, missed: 4).last
    end
  end

  def test_an_experiment_that_starts_over_starts_without_news
    @lab.board = board(due: 2100, weeks: [finished(1)])
    @alerts.choose(1, true)
    again = { first: FIRST + 30 * 86_400 }
    assert_empty pass(due: 10, lost: 3, **again)
    assert_equal [[1, "запис відновився"]], pass(due: 13, missed: 3, **again)
    assert_equal [1, "тиждень записано"], pass(due: 2016, missed: 3, weeks: [finished(1)], **again).last
  end

  def test_messages_have_the_words_of_the_design
    now = Time.utc(2026, 12, 29, 5, 15)
    silent = reading(due: 176, lost: 3)
    time = '<tg-time unix="1798519800" format="t">04:50 UTC</tg-time>'
    assert_equal "<b>BTC · 5 хвилин: запис мовчить</b>\nПропущено 3 вікна поспіль, з #{time}. Немає зв’язку з біржею OKX.\n" \
                 "Збирач пробує знову щоп’ять хвилин. Вам нічого робити не треба: напишу, коли відновиться.", Bot::QuantMessages.silent(silent, "uk", now: now)
    assert_equal "<b>BTC · 5 minutes: the recording is silent</b>\n3 windows missed in a row, since #{time}. No connection to the OKX exchange.\n" \
                 "The recorder tries again every five minutes. There is nothing for you to do: I will write when it is back.", Bot::QuantMessages.silent(silent, "en", now: now)
    # A clock alone would name the wrong day.
    assert_includes Bot::QuantMessages.silent(silent, "uk", now: now + 2 * 86_400), 'format="dt">29.12 04:50 UTC</tg-time>'

    assert_equal "<b>BTC · 5 хвилин: запис відновився</b>\nПропущено 9 вікон, рахунку це не змінює.", Bot::QuantMessages.resumed(9, "uk")
    assert_equal "<b>BTC · 5 minutes: the recording is back</b>\n1 window missed, which does not change the balance.", Bot::QuantMessages.resumed(1, "en")

    week = reading(due: 2016, weeks: [finished(1)])
    assert_equal "<b>BTC · 5 хвилин: тиждень записано</b>\n+4.47 USDT зі 100, 231 угода.\n" \
                 "У межах везіння (±50): модель не відрізнилася від угадування. Запис триває, рахунок не обнуляється.", Bot::QuantMessages.week(week, "uk")
    assert_equal({ text: "Подивитися підсумок", web_app: { url: "https://market.example/webapp/?screen=quant" }, style: "primary" },
                 Bot::QuantMessages.button("https://market.example/webapp/", "uk", :open))
    second = reading(due: 4032, weeks: [finished(1), finished(2, "above zero", net_pnl: "1112.5", trades: 1402)])
    assert_equal "<b>BTC · 5 minutes: week 2 is recorded</b>\n+1112.50 USDT on 100 over 2 weeks, 1,402 trades.\n" \
                 "Beyond luck (±50): luck hardly explains this. Now week 3 has to repeat it. Only then does it make sense to talk about real money.",
                 Bot::QuantMessages.week(second, "en")
  end

  def test_the_bank_says_in_two_lines_where_the_experiment_stands
    lines = {
      { due: 865 } => ["+5.24 USDT зі 100", "У межах везіння (±33), день 4 із 7"],
      { due: 40, main: { "trades" => 11 } } => ["+5.24 USDT зі 100", "Ще рано судити, день 1 із 7"],
      { main: { "net_pnl" => "40.5" } } => ["+40.50 USDT зі 100", "Поки вище за везіння (±33), день 4 із 7"],
      { main: { "net_pnl" => "-40.5" } } => ["−40.50 USDT зі 100", "Поки нижче за везіння (±33), день 4 із 7"],
      # Too little is left for an average trade, yet a cheaper one may still fit: no verdict.
      { main: { "net_pnl" => "-97.5" } } => ["−97.50 USDT зі 100", "Поки нижче за везіння (±33), день 4 із 7"],
      { main: { "net_pnl" => "-0.004" } } => ["0.00 USDT зі 100", "У межах везіння (±33), день 4 із 7"],
      { complete: false, lost: 5 } => ["+5.24 USDT зі 100", "Дораховуємо запис"],
      { lost: 5 } => ["+5.24 USDT зі 100", "У межах везіння (±33), запис мовчить"],
      { due: 2016, weeks: [finished(1)] } => ["+5.24 USDT зі 100", "У межах везіння (±33), день 7 із 7"],
      # A finished week stands until the next trade, however many days that takes.
      { due: 2600, weeks: [finished(1, "below zero")], main: { "trades" => 231 } } => ["+4.47 USDT зі 100", "Нижче за везіння (±50), тиждень 1 записано"],
      { due: 2300, weeks: [finished(1, "below zero")], main: { "trades" => 232 } } => ["+5.24 USDT зі 100", "У межах везіння (±33), тиждень 2, день 1 із 7"],
      { due: 2300, weeks: [finished(1)], complete: false, main: { "trades" => 231 } } => ["+5.24 USDT зі 100", "Дораховуємо запис"]
    }
    lines.each do |changes, (result, stage)|
      assert_equal ["<b>BTC · 5 хвилин: #{result}</b>", stage], Bot::QuantMessages.bank(reading(**changes), "uk"), changes.inspect
    end
    assert_equal ["<b>BTC · 5 minutes: +5.24 USDT on 100</b>", "Within luck (±33), day 4 of 7"], Bot::QuantMessages.bank(reading, "en")
    assert_empty Bot::QuantMessages.bank(Bot::QuantReading.new("complete" => true, "windows" => { "recorded" => 0 }), "uk")
  end

  def test_the_button_asks_for_a_screen_that_the_mini_app_opens
    name, value = URI(Bot::QuantMessages.button("https://market.example/webapp/", "en", :title).dig(:web_app, :url)).query.split("=")
    assert_includes File.read(File.expand_path("../webapp/app.js", __dir__)), %(new URLSearchParams(location.search).get("#{name}") === "#{value}")
  end

  # The chat and the screen of the Mini App name one reason the same way.
  def test_reasons_are_those_of_the_screen
    screen = File.read(File.expand_path("../webapp/adapter/quant-board-copy.js", __dir__))
    patterns = screen.scan(%r{^  \["(\w+)", /\^(.+)/\],?$}).to_h { |key, pattern| [key.to_sym, "\\A#{pattern}"] }
    assert_equal patterns, Bot::QuantReading::REASONS.transform_values(&:source)

    reasons = [*Bot::QuantReading::REASONS.keys, :other, :absent]
    Bot::QuantMessages::COPY.each_value do |copy|
      assert_equal reasons.sort, copy[:reasons].keys.sort
      copy[:reasons].each_value { |text| assert_includes screen, text[1..] }
    end
    { "HTTP N" => "Polymarket не відповідає як слід", "flat minute" => "Записи не проходять перевірку", nil => "Збирач не залишив про них жодного запису" }.each do |reason, text|
      assert_includes Bot::QuantMessages.silent(reading(lost: 3, reason: reason), "uk"), "</tg-time>. #{text}.\n"
    end
  end
end
