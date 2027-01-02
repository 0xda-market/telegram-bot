# frozen_string_literal: true
# © 2027 aiaiaiai · aiaiaiai.org

require "minitest/autorun"
require "zero_x_da/trading_game/news"
require "zero_x_da/trading_game/panel"

class TradingGameTest < Minitest::Test
  Game = ZeroXDA::TradingGame
  LANGUAGES = %w[uk ru en].freeze
  NOW = Time.utc(2027, 1, 7, 11)
  CHOICES = { "leverage" => [1, 2, 3], "stake" => { "0.02" => { "least_cash" => 267 }, "0.05" => { "least_cash" => 107 }, "0.1" => { "least_cash" => 100 } },
              "most_cash" => 1_000_000, "brakes" => { "half" => "0.07", "quarter" => "0.12", "pause" => "0.18", "stop" => "0.25" } }.freeze
  BANK = { "start" => "1000.0", "equity" => "1004.27", "result" => "4.27", "peak" => "1004.27", "drawdown" => "0.0", "brake" => nil, "next_brake" => "0.07",
           "open" => 0, "priced" => true }.freeze
  # OKX lets people call themselves anything.
  KEL = { "code" => "FE701D3CB0AC0E8F", "name" => "Kel & <Co>", "entry_price" => "188.9", "leverage" => "10" }.freeze
  NOBODY = { "code" => "585D2CBB1B3E2A79", "name" => nil, "entry_price" => nil, "leverage" => "10" }.freeze
  POSITION = { "instrument" => "SOL-USDT-SWAP", "side" => "long", "stake" => "20.0", "cut" => nil, "entry_price" => "189.42", "entered_at" => "2027-01-04T12:00:00Z" }.freeze
  RECORD = { "closed" => 7, "wins" => 4, "result" => "4.27", "average_win" => "2.0", "average_loss" => "-1.2", "in_a_row" => 1 }.freeze

  def opened(**changes)
    { "kind" => "opened", "position" => "1", "facts" => { "leverage" => "3.0", "bank" => BANK, "position" => POSITION, "trader" => KEL, "entry_gap" => "0.00275" }.merge(changes.transform_keys(&:to_s)) }
  end

  # `parts` in dollars, the heaviest one in the direction of the result being its cause.
  def closed(parts, cause: nil, moved: "0.072", trader_return: "0.0754", position: {}, record: {}, outcome: {}, **changes)
    parts = parts.transform_keys(&:to_s)
    result = parts.values.sum { |value| BigDecimal(value) }
    cause ||= parts.public_send(result.positive? ? :max_by : :min_by) { |_, value| BigDecimal(value) }.first
    facts = { "leverage" => "3.0", "bank" => BANK, "position" => POSITION.merge("exit_price" => "203.1", "held_seconds" => 18_720).merge(position.transform_keys(&:to_s)), "trader" => KEL,
              "left_by" => "trader", "funding_known" => true, "trader_exit_price" => "203.15", "new_high" => false,
              "outcome" => { "result" => result.to_s("F"), "on_stake" => (result / 20).to_s("F"), "cause" => cause, "liquidated" => cause == "stake", "moved" => moved, "parts" => parts,
                             "trader_return" => trader_return, "entry_gap" => "0.03", "exit_gap" => "0.04" }.merge(outcome.transform_keys(&:to_s)),
              "record" => RECORD.merge("trader" => RECORD).merge(record.transform_keys(&:to_s)) }
    { "kind" => "closed", "position" => "2", "facts" => facts.merge(changes.transform_keys(&:to_s)) }
  end

  def brake(level, was: nil, **bank)
    { "kind" => "brake", "facts" => { "leverage" => "3.0", "was" => was, "until" => ("2027-01-11T12:00:00Z" if level == "pause"),
                                      "bank" => BANK.merge("brake" => level, "peak" => "1000.0", "drawdown" => "0.0721").merge(bank.transform_keys(&:to_s)) } }
  end

  def summary(kind, **changes)
    bet = ->(coin, result, trader) { { "instrument" => "#{coin}-USDT-SWAP", "side" => "long", "result" => result, "trader" => trader.slice("code", "name") } }
    { "kind" => kind, "facts" => { "leverage" => "3.0", "bank" => BANK, "record" => RECORD, "span" => { "closed" => 5, "wins" => 4, "result" => "14.15" },
                                   "best" => bet.("ETH", "9.59", KEL), "worst" => bet.("BTC", "-1.87", NOBODY) }.merge(changes.transform_keys(&:to_s)) }
  end

  def finished(by: "player", traders: nil, **changes)
    traders ||= [KEL.slice("code", "name").merge("closed" => 3, "wins" => 3, "result" => "16.02"), NOBODY.slice("code", "name").merge("closed" => 2, "wins" => 1, "result" => "-1.87")]
    summary("finished", by: by, days: 9, deepest: "0.0019", traders: traders, **changes)
  end

  def news(language, *items) = Game::News.new(Game::Copy.new(language)).text(items)
  def words(text) = CGI.unescapeHTML(text.gsub(/<[^>]+>/, ""))

  # What Telegram would refuse, and what a person must never see.
  def assert_markup(text)
    open = []
    text.scan(%r{<(/?)([a-z-]+)[^<>]*>}) { |close, tag| close.empty? ? open.push(tag) : assert_equal(open.pop, tag, text) }
    assert_empty open, text
    refute_match(/%\{|%%|&(?!(?:amp|lt|gt|quot|#39);)|  |\n\n\n| [.,]|\A\s|\s\z/, text.gsub(/<[^>]+>/, ""), text)
  end

  # Every phrase with its path: "why.trader_win.0" => "...".
  def phrases(words, path = nil)
    case words
    when Hash then words.flat_map { |name, inner| phrases(inner, [path, name].compact.join(".")) }
    when Array then words.each_with_index.flat_map { |inner, index| phrases(inner, "#{path}.#{index}") }
    else [[path, words]]
    end
  end

  def test_every_language_says_the_same_things_with_the_same_facts
    assert_equal LANGUAGES.sort, Game::Copy::CATALOGUES.keys.sort
    plural = { "uk" => %w[one few many], "ru" => %w[one few many], "en" => %w[one other] }
    shapes = LANGUAGES.to_h do |language|
      catalogue = Game::Copy::CATALOGUES.fetch(language)
      catalogue.fetch("count").each { |name, forms| assert_equal plural.fetch(language), forms.keys, "#{language} #{name}" }
      phrases(catalogue).each { |path, phrase| refute_empty phrase.strip, "#{language} #{path}" unless path == "number.thousands" }
      [language, phrases(catalogue.except("count")).to_h.transform_values { |phrase| phrase.scan(/%\{\w+\}/).uniq.sort }]
    end
    assert_equal shapes["en"], shapes["uk"]
    assert_equal shapes["en"], shapes["ru"]
    assert_equal shapes["en"].keys.size, shapes["en"].keys.uniq.size
  end

  # Some phones draw such a sign as plain text without the selector after it.
  def test_every_sign_is_an_emoji_on_every_phone
    Game::Copy::CATALOGUES.each_value do |catalogue|
      phrases(catalogue).each { |path, phrase| refute_match(/(?!\p{ASCII}|\p{Emoji_Presentation})\p{Emoji}(?!\u{FE0F})/, phrase, path) }
    end
  end

  def test_a_language_is_taken_from_what_telegram_says_and_is_english_otherwise
    assert_equal %w[uk ru en en en en], ["uk", "ru-RU", "en-GB", "de", "", nil].map { |code| Game::Copy.new(code).language }
  end

  def test_an_answer_to_a_button_fits_telegrams_limit
    LANGUAGES.product(%w[error.unavailable error.access]).each { |language, key| assert_operator Game::Copy.new(language).text(key).size, :<=, 200 }
  end

  def test_numbers_are_written_the_way_each_language_writes_them
    told = lambda do |language|
      copy = Game::Copy.new(language)
      [copy.money("1004.12"), copy.money("-3.4", sign: true), copy.money("20", sign: true), copy.money("-0.004", sign: true), copy.percent("0.3251"), copy.percent("-0.0714", sign: true), copy.percent("0.00044"),
       copy.price("96420.5"), copy.price("0.00001234567"), copy.price("188.9"), copy.price("3120"), copy.duration(18_720), copy.duration(86_400 * 2 + 3600), copy.duration(59)].map { |text| text.tr("\u00a0", " ") }
    end
    assert_equal ["1 004,12 $", "−3,40 $", "+20 $", "0 $", "33 %", "−7,1 %", "0,04 %", "96 420,50 $", "0,0000123457 $", "188,90 $", "3 120 $", "5 год 12 хв", "2 дн 1 год", "менш ніж хвилину"], told.("uk")
    assert_equal ["1 004,12 $", "−3,40 $", "+20 $", "0 $", "33 %", "−7,1 %", "0,04 %", "96 420,50 $", "0,0000123457 $", "188,90 $", "3 120 $", "5 ч 12 мин", "2 дн 1 ч", "меньше минуты"], told.("ru")
    assert_equal ["$1,004.12", "−$3.40", "+$20", "$0", "33%", "−7.1%", "0.04%", "$96,420.50", "$0.0000123457", "$188.90", "$3,120", "5 h 12 min", "2 d 1 h", "less than a minute"], told.("en")
  end

  def test_counts_agree_with_their_nouns
    bets = ->(language, *numbers) { numbers.map { |number| Game::Copy.new(language).count("bets", number).tr("\u00a0", " ") } }
    assert_equal ["1 ставка", "2 ставки", "5 ставок", "11 ставок", "14 ставок", "21 ставка", "22 ставки", "112 ставок", "1 001 ставка"], bets.("uk", 1, 2, 5, 11, 14, 21, 22, 112, 1001)
    assert_equal ["1 ставка", "3 ставки", "0 ставок", "12 ставок", "101 ставка"], bets.("ru", 1, 3, 0, 12, 101)
    assert_equal ["1 bet", "0 bets", "21 bets"], bets.("en", 1, 0, 21)
  end

  # Every cause in every direction it can have, and words only that one has.
  CAUSES = {
    "трейдер Kel & <Co> вгадав" => [{ trader: "4.53", entry: "-0.18", exit: "-0.02", fees: "-0.06" }, { id: "1" }],
    "забрав прибуток, а ми вийшли слідом" => [{ trader: "4.53", entry: "-0.18", exit: "-0.02", fees: "-0.06" }, {}],
    "трейдер Kel & <Co> не вгадав" => [{ trader: "-3.02", entry: "-0.16", fees: "-0.06" }, { moved: "-0.05", trader_return: "-0.05", id: "1" }],
    "закрив угоду в мінус, і ми вийшли разом" => [{ trader: "-3.02", entry: "-0.16", fees: "-0.06" }, { moved: "-0.05", trader_return: "-0.05" }],
    "цього разу простота виграла" => [{ trader: "2.07", added: "2.78", fees: "-0.06" }, {}],
    "вийшов у плюс, +1,2 % без плеча, а ми ні: дорогою трейдер наростив ставку" => [{ trader: "0.7", added: "-3.64", fees: "-0.06" }, { moved: "-0.05", trader_return: "0.0117" }],
    "теж у мінусі, але меншому" => [{ trader: "-1.1", added: "-2.45", fees: "-0.06" }, { moved: "-0.06", trader_return: "-0.018" }],
    "нам пощастило з входом: поки ми заходили, ціна відступила, і вийшло на 3 % вигідніше" => [{ trader: "0.3", entry: "1.54", fees: "-0.06" }, {}],
    "ціна втекла, і ми зайшли на 3 % гірше" => [{ trader: "1.2", entry: "-1.78", fees: "-0.06" }, { moved: "-0.01", trader_return: "0.02" }],
    "нам найбільше зашкодив вхід" => [{ trader: "-0.3", entry: "-1.17", fees: "-0.06" }, { moved: "-0.02", trader_return: "-0.005" }],
    "ціна пройшла ще 4 % на нашу користь" => [{ trader: "0.12", exit: "1.08", fees: "-0.06" }, {}],
    "встиг вийти в плюс, +1 % без плеча, а ми ні" => [{ trader: "0.6", exit: "-2.4", fees: "-0.06" }, { moved: "-0.03", trader_return: "0.01" }],
    "нам найбільше зашкодив вихід" => [{ trader: "-0.3", exit: "-1.5", fees: "-0.06" }, { moved: "-0.03", trader_return: "-0.005" }],
    "біржа не сказала, але нам цього руху вистачило" => [{ price: "3.0", fees: "-0.06" }, { trader_return: nil, trader_exit_price: nil }],
    "біржа не сказала, тож рахую лише наші ціни" => [{ price: "-3.0", fees: "-0.06" }, { moved: "-0.05", trader_return: nil, trader_exit_price: nil }],
    "комісія за вхід і вихід, 0,06 $" => [{ trader: "0.024", exit: "-0.006", fees: "-0.06" }, { moved: "0.0003", trader_return: "0.0004" }],
    "цього разу платили нам: 0,24 $" => [{ fees: "-0.06", funding: "0.24" }, { moved: "0.0", trader_return: "0.0" }],
    "цього разу платили ми: 0,36 $" => [{ trader: "0.06", fees: "-0.06", funding: "-0.36" }, { moved: "0.001", trader_return: "0.001" }],
    "це ліквідація. згоріла вся ставка, 20 $, але більше за неї втратити не можна" => [{ stake: "-20.0", fees: "-0.03" }, { moved: "-0.33", trader_return: nil, trader_exit_price: nil }]
  }.freeze

  def test_every_result_says_why_in_every_language
    reasons = Game::Copy::CATALOGUES.fetch("uk").fetch("why").values.flatten.size
    assert_equal reasons, CAUSES.size
    CAUSES.each do |words, (parts, changes)|
      item = closed(parts, **changes.except(:id)).merge("position" => changes.fetch(:id, "2"))
      assert_includes words(news("uk", item)).tr("\u00a0", " "), words
      LANGUAGES.each { |language| assert_markup news(language, item) }
    end
  end

  def test_the_parts_of_a_result_add_up_to_it_in_cents
    item = closed({ funding: "-0.0055", fees: "-0.0585", exit: "-0.0153", entry: "-0.1644", trader: "-3.0233" }, trader_return: "-0.05")
    lines = words(news("en", item)).lines.map(&:strip)
    cents = lines.filter_map { |line| (line[/: (−|\+)\$([\d.]+)\z/] && BigDecimal("#{Regexp.last_match(1).tr('−', '-')}#{Regexp.last_match(2)}")) unless line.start_with?("❌") }
    assert_equal [BigDecimal("-3.27"), 5], [cents.pop, cents.size]
    assert_equal BigDecimal("-3.27"), cents.sum
    assert_equal ["the price as the trader had it", "difference at the entry", "difference at the exit", "fees", "funding", "in total"], lines.grep(/: −\$/).drop(1).map { |line| line.split(": ").first }
    assert_includes lines, "our prices: $189.42 → $203.10"
    assert_includes lines, "the trader's prices: $188.90 → $203.15"
    assert(lines.any? { |line| line.tr("\u00a0", " ") == "held for 5 h 12 min, closed 4 Jan 17:12 UTC" })
  end

  def test_what_the_exchange_has_not_said_is_said_to_be_missing
    item = closed({ price: "-3.0", fees: "-0.06" }, trader_return: nil, trader: NOBODY, trader_exit_price: nil, funding_known: false)
    text = words(news("uk", item))
    assert_includes text, "фандинг: біржа ще не сказала"
    assert_includes text, "трейдер 585D2C"
    refute_includes text, "ціни трейдера"
  end

  def test_a_result_teaches_one_step_at_a_time_and_says_two_things_at_most
    win, loss = { trader: "2.0", fees: "-0.06" }, { trader: "-2.0", fees: "-0.06" }
    notes = lambda do |parts, **changes|
      words(news("uk", closed(parts, trader_return: nil, **changes))).split("\n\n")[1].then { |text| text.start_with?("банк:") ? [] : text.lines.map { |line| line.strip.tr("\u00a0", " ") } }
    end
    assert_empty notes.(win)
    assert_match(/\Aперший плюс/, notes.(win, record: { closed: 1, wins: 1 }).first)
    assert_match(/\Aперший мінус, і це лише 0,21 % банку/, notes.(loss, record: { closed: 3, wins: 2, in_a_row: -1 }).first)
    assert_match(/\Aперший мінус, і він забрав 2,1 % банку/, notes.({ trader: "-20.5", fees: "-0.3" }, record: { closed: 3, wins: 2, in_a_row: -1 }).first)
    assert_match(/\Aп’ять результатів/, notes.(win, record: { closed: 5, wins: 3 }).first)
    assert_match(/\Aдесять результатів/, notes.(loss, record: { closed: 10, wins: 3 }).first)
    assert_equal ["банк на новій найвищій позначці.", "це вже 3 плюси поспіль. приємно, але серія нічого не обіцяє."], notes.(win, record: { in_a_row: 3, trader: RECORD.merge("closed" => 10) }, new_high: true)
    assert_empty notes.(win, record: { in_a_row: 4 })
    assert_equal ["гальмо вже зменшило цю ставку, тож і мінус вийшов меншим.", "до наступного гальма банку лишилося 1,5 %."], notes.(loss, position: { cut: "0.5" }, bank: BANK.merge("next_brake" => "0.015"))
    assert_equal ["трейдер Kel & <Co> у твоїй грі: 10 ставок, у плюс 4, разом +4,27 $."], notes.(win, record: { trader: RECORD.merge("closed" => 10) })
  end

  def test_openings_tell_the_price_next_to_the_traders_and_several_are_one_list
    assert_equal "🟢 SOL: 20 $ на зростання, ×3\nзайшли слідом за трейдером Kel & <Co> по 189,42 $. це на 0,28 % гірша ціна, ніж у трейдера.", words(news("uk", opened)).tr("\u00a0", " ")
    short = opened(position: POSITION.merge("side" => "short", "cut" => "0.5"), trader: NOBODY, entry_gap: nil, leverage: "1.0")
    assert_equal "🔴 SOL: $20 on a fall\ngot in behind 585D2C at $189.42. a smaller stake than usual: the brake is on.", words(news("en", short)).tr("\u00a0", " ")
    assert_equal "новые ставки: 2\n🟢 SOL · 20 $ · Kel & <Co>\n🔴 SOL · 20 $ · 585D2C", words(news("ru", opened, short)).tr("\u00a0", " ")
  end

  def test_brakes_say_what_changes_and_that_nothing_has_to_be_done
    { [nil, "half"] => "ставки вдвічі менші", %w[half quarter] => "ставки вчетверо менші", %w[quarter pause] => "пауза на тиждень", %w[quarter stop] => "гальмо спиняє гру", %w[quarter half] => "гальмо слабше",
      ["half", nil] => "гальмо відпущено", %w[pause quarter] => "ставки поки вчетверо менші", %w[pause half] => "ставки поки вдвічі менші", ["pause", nil] => "граємо далі на повні ставки" }.each do |(was, level), words|
      LANGUAGES.each { |language| assert_markup news(language, brake(level, was: was)) }
      assert_includes news("uk", brake(level, was: was)), words
    end
    assert_includes news("uk", brake("pause", was: "quarter")), '<tg-time unix="1799668800" format="dt">11.01 12:00 UTC</tg-time>'
  end

  def test_summaries_of_a_week_and_of_a_game
    quiet = { span: { "closed" => 0, "wins" => 0, "result" => "0.0" }, best: nil, worst: nil }
    items = [summary("week", week: 1, change: "14.15"), summary("week", week: 2, change: "-2.1"), summary("week", week: 3, change: "0.0", **quiet), finished, finished(by: "brakes"), finished(traders: [], **quiet)]
    items.product(LANGUAGES).each { |item, language| assert_markup news(language, item) }
    up, down, none, game, braked, empty = items.map { |item| words(news("uk", item)).tr("\u00a0", " ") }
    assert_includes up, "📅 тиждень 1: +14,15 $\nзакрито 5 ставок: 4 у плюс, 1 у мінус, разом +14,15 $.\nнайкраща: ETH, +9,59 $, трейдер Kel & <Co>\nнайгірша: BTC, −1,87 $, трейдер 585D2C\nтиждень у плюс"
    assert_includes down, "тиждень у мінус"
    assert_includes none, "цього тижня не закрилася жодна ставка"
    assert_includes game, "🏁 гру закінчено: +4,27 $\nза 9 днів банк пройшов шлях 1 000 $ → 1 004,27 $, це +0,43 %. найглибше він просідав на 0,19 %."
    assert_includes game, "заробили для тебе: Kel & <Co> +16,02 $.\nзабрали: 585D2C −1,87 $."
    assert_includes braked, "гру спинило гальмо"
    assert_includes empty, "жодна ставка не встигла закритися"
    refute_includes empty, "за тими, хто заробляв"
  end

  def test_the_buttons_of_news_lead_to_the_trader_and_back_to_the_game
    buttons = ->(item) { Game::News.new(Game::Copy.new("uk")).keyboard([item]) { |code| "wv:#{code}" }&.fetch(:inline_keyboard) }
    assert_nil buttons.(opened)
    game = { text: "🎮 моя гра", callback_data: "g:o" }
    trader = { text: "👤 Kel & <Co>", callback_data: "wv:FE701D3CB0AC0E8F" }
    assert_equal [[trader, game]], buttons.(closed({ trader: "2.0" }))
    assert_equal [[game]], buttons.(brake("half"))
    again = { text: "▶️ зіграти ще", callback_data: "g:o", style: "primary" }
    assert_equal [[trader, again]], buttons.(finished)
    assert_equal [[again]], buttons.(finished(traders: []))
  end

  def test_unknown_news_has_no_words
    assert_raises(ArgumentError) { news("uk", { "kind" => "rebalanced", "facts" => {} }) }
  end

  def view(**changes)
    { "id" => "1", "started_at" => "2027-01-05T10:00:00Z", "ended_at" => nil, "stopping" => false, "rules" => { "cash" => "1000.0", "leverage" => "3.0", "stake" => "0.02", "max_trader_leverage" => "20.0", "chosen" => 10 },
      "bank" => BANK, "paused_until" => nil, "deepest" => "0.0", "record" => { "closed" => 0, "wins" => 0, "result" => "0.0", "average_win" => nil, "average_loss" => nil, "in_a_row" => 0 },
      "traders" => [], "skipped" => {}, "open" => [] }.merge(changes.transform_keys(&:to_s))
  end

  def panel(language, game) = Game::Panel.new(Game::Copy.new(language), { "game" => game, "choices" => CHOICES }, now: NOW)
  def labels(keyboard) = keyboard.fetch(:inline_keyboard).map { |row| row.map { |button| button.fetch(:text).tr("\u00a0", " ") } }

  def test_the_offer_says_what_is_chosen_and_every_button_carries_all_of_it
    screen = panel("uk", nil)
    LANGUAGES.each { |language| assert_markup panel(language, nil).text }
    text = words(screen.text).tr("\u00a0", " ")
    assert_includes text, "банк 1 000 $, на одну угоду 2 %, тобто 20 $, плече ×3."
    assert_includes text, "проти ставки приблизно на 33 %"
    assert_includes text, "просяде на 7 % від найвищої позначки — ставки стануть удвічі менші, на 12 % — учетверо, на 18 % — пауза на тиждень, на 25 % — кінець гри"
    assert_equal [["300 $", "✓ 1 000 $", "5 000 $"], ["✓ 2 %", "5 %", "10 %"], ["×1", "×2", "✓ ×3"], ["▶️ почати гру"]], labels(screen.keyboard)
    *choices, start = screen.keyboard.fetch(:inline_keyboard).flatten.map { |button| button.fetch(:callback_data) }
    assert_equal ["s", Game::Panel::DEFAULT], Game::Panel.press(start)
    labels(screen.keyboard).flatten.zip(choices) do |label, data|
      next unless data

      assert_operator data.bytesize, :<=, 64
      action, choice = Game::Panel.press(data)
      assert_equal ["c", 3], [action, labels(screen.keyboard(choice)).flatten.count { |one| one.start_with?("✓ ") }]
      assert_includes labels(screen.keyboard(choice)).flatten, "✓ #{label.delete_prefix('✓ ')}"
    end
    assert_includes words(screen.text(Game::Panel::Choice.new(750, 1, "0.1"))).tr("\u00a0", " "), "банк 750 $, на одну угоду 10 %, тобто 75 $, плече ×1.\nбез плеча"
  end

  def test_a_bank_too_small_for_its_stake_cannot_start
    choice = Game::Panel::Choice.new(150, 3, "0.02")
    assert_includes words(panel("uk", nil).text(choice)).tr("\u00a0", " "), "для такої ставки банк може бути від 267 $ до 1 000 000 $."
    assert_equal [["✓ 150 $", "300 $", "1 000 $", "5 000 $"], ["✓ 2 %", "5 %", "10 %"], ["×1", "×2", "✓ ×3"]], labels(panel("uk", nil).keyboard(choice))
    assert_equal 4, panel("uk", nil).keyboard(choice.with(stake: "0.05")).fetch(:inline_keyboard).size
  end

  def test_rules_the_lab_does_not_have_are_not_offered
    assert_equal labels(panel("uk", nil).keyboard), labels(panel("uk", nil).keyboard(Game::Panel::Choice.new(1_000, 9, "0.9")))
  end

  def test_a_game_that_ended_is_named_and_its_rules_are_chosen_again
    ended = panel("uk", view(ended_at: "2027-01-07T10:00:00Z", rules: { "cash" => "750.0", "leverage" => "2.0", "stake" => "0.05" }))
    refute ended.running?
    assert_includes words(ended.text).tr("\u00a0", " "), "минула гра: +4,27 $ за 2 дні."
    assert_equal [["300 $", "✓ 750 $", "1 000 $", "5 000 $"], ["2 %", "✓ 5 %", "10 %"], ["×1", "✓ ×2", "×3"], ["▶️ почати гру"]], labels(ended.keyboard)
  end

  def test_the_screen_of_a_running_game
    bet = ->(coin, side, result) { { "position" => POSITION.merge("instrument" => "#{coin}-USDT-SWAP", "side" => side), "trader" => KEL, "mark_price" => "190", "result" => result } }
    busy = view(bank: BANK.merge("open" => 12, "equity" => "1014.66", "result" => "14.66"), record: { "closed" => 5, "wins" => 4, "result" => "14.15", "average_win" => "4.0", "average_loss" => "-1.87", "in_a_row" => 1 },
                open: [bet.("SOL", "long", "0.86"), bet.("BTC", "short", nil), *Array.new(10) { bet.("ETH", "long", "-0.1") }],
                traders: [KEL.slice("code", "name").merge("closed" => 1, "wins" => 1, "result" => "15.47")], skipped: { "coin_taken" => 5, "leverage_above_max" => 4, "missed" => 2, "no_cash" => 1, "brand_new" => 9 })
    LANGUAGES.each { |language| assert_markup panel(language, busy).text }
    text = words(panel("uk", busy).text).tr("\u00a0", " ")
    ["твоя гра · день 3", "банк 1 014,66 $, +1,5 % від старту", "закрито 5 ставок: 4 у плюс, 1 у мінус, разом +14,15 $", "у середньому плюс +4 $, а мінус −1,87 $", "🟢 SOL · 20 $ · +0,86 $ · Kel & <Co>\n🔴 BTC · 20 $ · Kel & <Co>", "і ще 2\n\nтрейдери\nKel & <Co>: +15,47 $ · 1 ставка",
     "не повторено\nна цей актив уже є ставка: 5\nплече трейдера понад ×20: 4\nгра не встигла на сигнал: 2\nінші причини: 10\n", "на кожну угоду 2 % банку, плече ×3"].each { |words| assert_includes text, words }
    assert_equal [["🔄 оновити", "⏹️ закінчити гру"]], labels(panel("uk", busy).keyboard)
    assert_includes words(panel("uk", busy).confirm_text).tr("\u00a0", " "), "12 відкритих ставок закрию за поточною ціною"
    assert_includes words(panel("uk", view(bank: BANK.merge("priced" => false))).text).tr("\u00a0", " "), "банк ≈ 1 004,27 $"
  end

  def test_the_screen_says_what_the_game_is_doing
    { view => "ставок ще немає", view(stopping: true) => "закриваю відкриті ставки", view(bank: BANK.merge("brake" => "half")) => "🟡 діє гальмо: ставки вдвічі менші", view(bank: BANK.merge("brake" => "quarter")) => "🟠",
      view(bank: BANK.merge("brake" => "pause"), paused_until: "2027-01-11T12:00:00Z") => "⏸️ пауза до 11.01 12:00 UTC", view(bank: BANK.merge("brake" => "stop", "next_brake" => nil)) => "⏹️ гальмо спинило гру" }.each do |game, said|
      LANGUAGES.each { |language| assert_markup panel(language, game).text }
      assert_includes words(panel("uk", game).text), said
    end
    assert_equal [["🔄 оновити"]], labels(panel("uk", view(stopping: true)).keyboard)
  end

  def test_only_buttons_of_the_game_are_understood
    assert_equal [["p", nil], ["s", Game::Panel::Choice.new(1_000, 3, "0.02")]], %w[g:p g:s:1000:3:0.02].map { |data| Game::Panel.press(data) }
    %w[g: g:z g:s g:p:1000:3:0.02 g:c:10000000:3:0.02 g:c:1000:3:2 wg x:g:p].each { |data| assert_nil Game::Panel.press(data), data }
  end
end
