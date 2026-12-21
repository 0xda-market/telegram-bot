# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require_relative "namespace"

module ZeroXDA::Market::TelegramBot
  module TradingLegend
    UK = <<~TEXT.chomp.freeze
      Trading Lab · Позначки й терміни

      Позиція
      🟢 LONG — позиція на зростання. 🔴 SHORT — позиція на падіння.
      🔀 Трейдер закрив позицію. 🔔 Нагадування закрити паперову копію.
      📌 Закріплена картка. «Стежу» означає спостереження, «Копіюю» — прийнятий паперовий план.
      ✅ Вдала угода до комісій або підтверджена дія. ❌ Невдала угода до комісій. 🔗 Посилання. ℹ️ Пояснення терміна. «Я закрив» підтверджує завершення копії й знімає закріплення. 🔕 Підписку вимкнено.

      Рух ціни й результат
      🔝 Рух на користь позиції. ⬇️ Рух проти позиції. ⏬ Рух проти позиції на 1% або більше. Для SHORT зниження ціни йде на користь.
      ↕️ Ціна змінилася менш ніж на 0,1% між двома показаними цінами.
      📈 Трейдер у плюсі. 📉 Трейдер у мінусі. → Наступна ціна в хронології. — Даних немає.

      Оцінка й позначки інтерфейсу
      🟢 «Рідко промазує» — висока нижня межа частки прибуткових симуляцій. 🟡 «Змішаний» — неоднозначні результати. 🔴 «Не копіюється» — симуляція підписника в мінусі.
      ⏳ Бракує виміряних угод або ціна вже пішла від входу трейдера. ⛔ План входу заблокований. ⚠️ Попередження, зокрема про серію збитків. ℹ️ Службова інформація.
      👀 Спостереження · 📋 Підписки · 🔎 Пошук, огляд або відбір скринером · 🧭 План угоди · 💼 Паперовий банк · 💵 Паперовий бюджет · ⏱ Симуляція. Циферблат 🕛–🕚 позначає кадр симуляції.

      Терміни
      • BTC-USDT-SWAP — безстроковий контракт на BTC з розрахунком у USDT. UTC — часовий пояс у картці.
      • Вхід і вихід — ціни відкриття та закриття. Ціна на сигналі — доступне котирування на момент сигналу. Ціна при доставці — ринкова ціна, коли надійшло сповіщення. Прослизання — наскільки такий вхід гірший або кращий за вхід трейдера.
      • Маржа — застава під позицію. Плече (×) збільшує обсяг позиції відносно маржі. Стоп — запланований рівень виходу при русі проти позиції.
      • PnL — прибуток або збиток. Нереалізований PnL — поточний результат відкритої позиції. «Без плеча» показує результат від зміни ціни з урахуванням напрямку. Результат на маржу враховує плече. Комісії та фінансування можуть змінити підсумок.
      • Фінансування — періодичний платіж між LONG і SHORT у безстроковому контракті. Просадка — падіння капіталу від попереднього піка.
      • Паперовий банк і копія — симуляція угод з умовним капіталом. Прибуткові симуляції — частка виміряних угод, що були б у плюсі для підписника.
      • Підписка на трейдера охоплює його сигнали. Підписка на позицію показує оновлення однієї угоди. Скринер відбирає трейдерів за правилами Trading Lab.
    TEXT

    EN = <<~TEXT.chomp.freeze
      Trading Lab · Symbols and terms

      Position
      🟢 LONG — a position that benefits when price rises. 🔴 SHORT — a position that benefits when price falls.
      🔀 The trader closed the position. 🔔 Reminder to close the paper copy.
      📌 Pinned card. “Watching” tracks updates. “Copying” means you accepted a paper plan.
      ✅ Profitable trade before fees or confirmed action. ❌ Losing trade before fees. 🔗 Link. ℹ️ Term explanation. “I closed it” acknowledges the copy’s close and unpins the card. 🔕 Unfollowed.

      Price movement and results
      🔝 Move in the position’s favor. ⬇️ Move against the position. ⏬ Adverse move of 1% or more. A lower price favors a SHORT.
      ↕️ Less than 0.1% change between the two displayed prices.
      📈 The trader made a profit. 📉 The trader took a loss. → Next price in the sequence. — Data unavailable.

      Ratings and interface
      🟢 “Rarely misses” means a high lower bound on the profitable simulation rate. 🟡 “Mixed” means mixed results. 🔴 “Not copyable” means the simulated follower lost money.
      ⏳ Too few measured trades or price moved past the trader’s entry. ⛔ Entry plan blocked. ⚠️ Warning, including a losing streak. ℹ️ Status information.
      👀 Watch · 📋 Subscriptions · 🔎 Search, overview, or screener results · 🧭 Trade plan · 💼 Paper bank · 💵 Paper budget · ⏱ Replay. The clock face 🕛–🕚 marks a replay frame.

      Terms
      • BTC-USDT-SWAP — a perpetual BTC contract settled in USDT. UTC is the time zone used on the card.
      • Entry and exit are opening and closing prices. Signal price is the quote at the time of the signal. Delivery price is the market price when the notification arrived. Slippage is how much better or worse that entry was than the trader’s.
      • Margin is collateral. Leverage (×) increases position size relative to margin. A stop is the planned exit level when price moves against the position.
      • PnL means profit or loss. Unrealized PnL is the current result of an open position. Unleveraged return shows the price move in the position’s direction. Return on margin includes leverage. Fees and funding can change the result.
      • Funding is a periodic payment between LONG and SHORT holders of a perpetual contract. Drawdown is the decline in equity from a previous peak.
      • Paper bank and paper copy simulate trades with virtual funds. Profitable simulations are the share of measured trades that would have been profitable for a follower.
      • Following a trader covers their signals. Following a position covers updates to one trade. The screener selects traders using Trading Lab’s rules.
    TEXT

    TERMS = {
      "long" => ["LONG", "LONG",
                   "Позиція, яка виграє від зростання ціни.",
                   "A position that benefits when price rises."],
      "short" => ["SHORT", "SHORT",
                   "Позиція, яка виграє від падіння ціни.",
                   "A position that benefits when price falls."],
      "pnl" => ["PnL", "PnL",
                   "Прибуток або збиток. Нереалізований PnL — поточний результат відкритої позиції.",
                   "Profit or loss. Unrealized PnL is the current result of an open position."],
      "margin" => ["Маржа", "Margin",
                   "Застава під позицію; це не весь обсяг позиції.",
                   "Collateral for a position; not the full position size."],
      "leverage" => ["Плече", "Leverage",
                   "Множник обсягу позиції відносно маржі; збільшує як прибуток, так і збиток.",
                   "Position size multiplier relative to margin; amplifies both gains and losses."],
      "stop" => ["Стоп", "Stop",
                   "Запланований рівень виходу при русі ціни проти позиції.",
                   "Planned exit level for an adverse price move."],
      "slippage" => ["Прослизання", "Slippage",
                   "Різниця між ціною входу на сигналі або виконання та ціною входу трейдера.",
                   "Difference between signal or execution entry price and the trader’s entry."],
      "funding" => ["Фінансування", "Funding",
                   "Періодичний платіж між LONG і SHORT у безстроковому контракті.",
                   "Periodic payment between LONG and SHORT holders in a perpetual contract."],
      "fees" => ["Комісії", "Fees",
                   "Торгові витрати. Їх віднімають від валового результату; якщо фактичні витрати невідомі, чистий результат трейдера не визначено.",
                   "Trading costs deducted from gross returns; if actual costs are unknown, the trader’s net return is unknown."],
      "drawdown" => ["Просадка", "Drawdown",
                   "Падіння капіталу від попереднього піка.",
                   "Decline in equity from a previous peak."],
      "winrate" => ["Частка вдалих угод", "Win rate",
                   "Частка прибуткових угод серед виміряних; не гарантує прибутку в майбутньому.",
                   "Share of profitable trades among measured trades; it does not guarantee future profits."],
      "paper" => ["Паперова симуляція", "Paper simulation",
                   "Моделювання угод з умовним капіталом, а не реальні ордери.",
                   "Simulated trades using virtual capital rather than real orders."],
      "entry" => ["Вхід", "Entry",
                   "Ціна відкриття позиції. Ціна сигналу та доставки можуть відрізнятися.",
                   "Position opening price. Signal and delivery prices may differ."],
      "exit" => ["Вихід", "Exit",
                   "Ціна закриття позиції, яка може відрізнятися від ціни виходу підписника.",
                   "Position closing price, which may differ from a follower's exit."],
      "swap" => ["SWAP", "SWAP",
                   "Безстроковий контракт без визначеної дати завершення.",
                   "Perpetual contract with no fixed expiry."]
    }.freeze

    def self.term_key(query)
      word = query.to_s.strip.downcase.tr("_", " ")
      return word if TERMS.key?(word)

      TERMS.find { |_, labels| labels.first(2).any? { |label| label.downcase == word } }&.first
    end

    def self.text(locale, query = nil)
      uk = locale == "uk_UA"
      return uk ? UK : EN if query.to_s.strip.empty?

      term = TERMS[term_key(query)]
      return uk ? "ℹ️ Термін не знайдено. /legend — усі терміни." : "ℹ️ Term not found. /legend — all terms." unless term

      "ℹ️ #{term[uk ? 0 : 1]}\n#{term[uk ? 2 : 3]}"
    end

    def self.keyboard(locale, username, keys: TERMS.keys)
      return unless username

      buttons = keys.map do |key|
        term = TERMS.fetch(key)
        { text: "ℹ️ #{term[%w[uk uk_UA].include?(locale) ? 0 : 1]}", url: "https://t.me/#{username}?start=legend_#{key}" }
      end
      { inline_keyboard: buttons.each_slice(2).to_a }
    end
  end
end
