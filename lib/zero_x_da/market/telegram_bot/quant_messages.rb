# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require_relative "namespace"
require_relative "quant_reading"

module ZeroXDA::Market::TelegramBot
  # What the bot says in the chat about the BTC paper experiment: three messages and two lines of /bank,
  # each in Telegram's HTML. The words of the Mini App's screen are in webapp/adapter/quant-board-copy.js.
  module QuantMessages
    COPY = {
      "uk" => {
        title: "BTC · 5 хвилин", thousands: "\u00A0",
        windows: %w[вікно вікна вікон], trades: %w[угода угоди угод], weeks: %w[тиждень тижні тижнів],
        silent: "запис мовчить", resumed: "запис відновився", week: "тиждень записано", later_week: "тиждень %<week>d записано",
        lost: "Пропущено %<windows>s поспіль, з %<since>s. %<reason>s.",
        reasons: {
          link: "Немає зв’язку з біржею OKX", feed: "Бракує свіжих цін BTC з OKX",
          format: "Біржа OKX відповідає не так, як чекає збирач", late: "Ціни ринку запізнюються",
          market: "Polymarket не відповідає як слід", absent: "Збирач не залишив про них жодного запису",
          other: "Записи не проходять перевірку"
        },
        wait: "Збирач пробує знову щоп’ять хвилин. Вам нічого робити не треба: напишу, коли відновиться.",
        advice: {
          format: "Саме не мине, потрібне виправлення в коді. Напишу, коли відновиться.",
          absent: "Схоже, він зупинився: перевірте його на сервері. Напишу, коли відновиться.",
          other: "Збирач пробує знову щоп’ять хвилин. Напишу, коли відновиться."
        },
        missed: "Пропущено %<windows>s із 2\u00A0016, рахунку це не змінює.",
        result: "%<net>s USDT зі %<start>s", over_weeks: " за %<weeks>s",
        kinds: {
          early: "Ще рано судити", within: "У межах везіння", over: "Поки вище за везіння", under: "Поки нижче за везіння",
          above: "Вище за везіння", below: "Нижче за везіння"
        },
        verdicts: {
          early: "набралося замало угод для висновку. Запис триває, рахунок не обнуляється.",
          within: "модель не відрізнилася від угадування. Запис триває, рахунок не обнуляється.",
          above: "удачею це вже важко пояснити. Тепер тиждень %d має повторити результат, і лише тоді є сенс говорити про справжні гроші.",
          below: "удачею такий мінус не пояснити, модель програє ринку. Запис триває, рахунок не обнуляється."
        },
        day: "день %<day>d із 7", later_day: "тиждень %<week>d, день %<day>d із 7", counting: "дораховуємо запис",
        open: "Подивитися підсумок"
      },
      "en" => {
        title: "BTC · 5 minutes", thousands: ",",
        windows: %w[window windows windows], trades: %w[trade trades trades], weeks: %w[week weeks weeks],
        silent: "the recording is silent", resumed: "the recording is back", week: "the week is recorded", later_week: "week %<week>d is recorded",
        lost: "%<windows>s missed in a row, since %<since>s. %<reason>s.",
        reasons: {
          link: "No connection to the OKX exchange", feed: "Too few fresh BTC prices from OKX",
          format: "OKX answers in a way the recorder does not expect", late: "Market prices arrive too late",
          market: "Polymarket does not answer properly", absent: "The recorder left no trace of them",
          other: "The records fail a check"
        },
        wait: "The recorder tries again every five minutes. There is nothing for you to do: I will write when it is back.",
        advice: {
          format: "This will not pass by itself, the code needs a fix. I will write when it is back.",
          absent: "It seems to have stopped: check it on the server. I will write when it is back.",
          other: "The recorder tries again every five minutes. I will write when it is back."
        },
        missed: "%<windows>s of 2,016 missed, which does not change the balance.",
        result: "%<net>s USDT on %<start>s", over_weeks: " over %<weeks>s",
        kinds: {
          early: "Too early to judge", within: "Within luck", over: "Beyond luck for now", under: "Worse than luck for now",
          above: "Beyond luck", below: "Worse than luck"
        },
        verdicts: {
          early: "there were too few trades for a verdict. Recording continues on the same balance.",
          within: "the model did no better than guessing. Recording continues on the same balance.",
          above: "luck hardly explains this. Now week %d has to repeat it. Only then does it make sense to talk about real money.",
          below: "luck does not explain such a loss, the model loses to the market. Recording continues on the same balance."
        },
        day: "day %<day>d of 7", later_day: "week %<week>d, day %<day>d of 7", counting: "still scoring",
        open: "See the result"
      }
    }.freeze

    module_function

    def locale_of(language_code) = language_code.to_s.downcase.start_with?("uk") ? "uk" : "en"

    def silent(reading, locale, now: Time.now)
      copy = COPY.fetch(locale)
      message(locale, copy[:silent],
              format(copy[:lost], windows: count(locale, :windows, reading.lost_in_a_row), since: moment(reading.silent_since, now),
                                  reason: copy[:reasons].fetch(reading.reason)),
              copy[:advice].fetch(reading.reason, copy[:wait]))
    end

    def resumed(missed, locale)
      message(locale, COPY.fetch(locale)[:resumed], format(COPY.fetch(locale)[:missed], windows: count(locale, :windows, missed)))
    end

    def week(reading, locale)
      copy = COPY.fetch(locale)
      last = reading.finished
      first_week = last.week == 1
      message(locale, first_week ? copy[:week] : format(copy[:later_week], week: last.week),
              "#{result(reading, last, locale)}#{format(copy[:over_weeks], weeks: count(locale, :weeks, last.week)) unless first_week}, #{count(locale, :trades, last.trades)}.",
              "#{kind(last, locale)}: #{copy[:verdicts].fetch(last.kind).sub('%d', (last.week + 1).to_s)}")
    end

    # Two lines of /bank, or none before the first window is recorded.
    def bank(reading, locale)
      return [] unless reading.recorded?

      copy = COPY.fetch(locale)
      shown = reading.shown
      stage = if !reading.complete? then copy[:counting]
              elsif reading.silent? then copy[:silent]
              elsif shown.week then format(copy[:later_week], week: shown.week)
              else format(copy[reading.week == 1 ? :day : :later_day], week: reading.week, day: reading.day)
              end
      # The screen names no verdict while windows are still being scored.
      verdict = reading.complete? ? "#{kind(shown, locale)}, #{stage}" : stage.sub(/\A./, &:upcase)
      ["<b>#{copy[:title]}: #{result(reading, shown, locale)}</b>", verdict]
    end

    # A button that opens the experiment's own screen in the Mini App.
    def button(web_app_url, locale, label)
      { text: COPY.fetch(locale).fetch(label), web_app: { url: "#{web_app_url}?screen=quant" }, style: "primary" }
    end

    def message(locale, news, *lines)
      ["<b>#{COPY.fetch(locale)[:title]}: #{news}</b>", *lines].join("\n")
    end

    def result(reading, shown, locale)
      net = format("%.2f", shown.net.abs)
      sign = if net.match?(/[1-9]/) then shown.net.positive? ? "+" : "−" end
      format(COPY.fetch(locale)[:result], net: "#{sign}#{net}", start: whole(locale, reading.start_balance))
    end

    # The verdict with the reach of luck it was measured against.
    def kind(shown, locale)
      words = COPY.fetch(locale)[:kinds].fetch(shown.kind)
      shown.kind == :early ? words : "#{words} (±#{whole(locale, shown.luck)})"
    end

    def whole(locale, number)
      number.round.to_s.gsub(/(\d)(?=(\d{3})+\z)/, "\\1#{COPY.fetch(locale)[:thousands]}")
    end

    def count(locale, unit, number)
      one, few, many = COPY.fetch(locale).fetch(unit)
      form = if number == 1 then one
             elsif locale != "uk" || (11..14).cover?(number % 100) then many
             elsif number % 10 == 1 then one
             elsif (2..4).cover?(number % 10) then few
             else many
             end
      "#{whole(locale, number)} #{form}"
    end

    # Telegram shows it in the reader's own time zone. The words inside are for an app that is too old for that.
    def moment(time, now)
      recent = now - time < QuantReading::DAY
      %(<tg-time unix="#{time.to_i}" format="#{recent ? 't' : 'dt'}">#{time.utc.strftime(recent ? '%H:%M UTC' : '%d.%m %H:%M UTC')}</tg-time>)
    end
  end
end
