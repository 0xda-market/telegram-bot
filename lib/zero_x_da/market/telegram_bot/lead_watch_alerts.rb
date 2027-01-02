# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require "bigdecimal"
require "digest"
require "cgi"
require "fileutils"
require "logger"
require "pstore"
require "time"

require "prism_bot_core"

require_relative "namespace"
require_relative "bank_replay"
require_relative "btc_preview"
require_relative "chat_pace"
require_relative "prism_hub_client"
require_relative "position_offer"
require_relative "position_card_labels"
require_relative "position_cards"
require_relative "position_close_notice"
require_relative "quant_messages"
require_relative "trading_legend"
# Prism Bot lifecycle source: aiaiaiai-org/prism-bot@8872106ee9f936b60500916afcadd9daab9cf3e5.
require_relative "../../../vendor/prism_bot/message_lifecycle"
require_relative "bot_identity"
require_relative "telegram_api"
require_relative "trading_lab_api"
require_relative "trader_trades"

module ZeroXDA::Market::TelegramBot
  class LeadWatchAlerts
    include BankReplay
    include BtcPreview
    HtmlList = Class.new(String)
    # A list of t.me links must not grow a preview card of the first one.
    NO_LINK_PREVIEW = { is_disabled: true }.freeze
    ACTIONS = %w[s u z d r v m g j x o f c y b n l positions traders settings screening details hide].freeze
    LIST_ACTIONS = %w[d r f m g j c y b].freeze
    # Trading Lab refuses more than this many subscriptions per broker (and 50 traders in all).
    SUBSCRIPTION_LIMIT = 20
    # After an unfollow from a card the person may undo it for this long, then the card turns into the list.
    UNDO_SECONDS = 3
    SUGGESTIONS = 3
    HIDDEN_CANDIDATES_PER_PAGE = 8
    # Telegram refuses a text over 4096 characters; the list drops detail before it reaches that.
    TEXT_LIMIT = 3900
    BUDGET_POSITION_ROWS = 15
    BUDGET_DECIMAL = /\A\d{1,16}(?:\.\d{1,32})?\z/
    BUDGET_INSTRUMENT = /\A[A-Z0-9-]{1,40}\z/
    # Trading Lab reads OKX for a trader's activity at the lab's own pace, so the list asks for a few at a
    # time and gives up on the rest after a moment: they show without it and arrive on the next view.
    ACTIVITY_THREADS = 4
    ACTIVITY_BUDGET_SECONDS = 7
    LEADER_PAGE = 20
    LEADER_PAGES = 2
    # The same roles that may use the Mini App's Trading tab (TelegramWebAppService).
    ROLES = %w[broker admin].freeze
    MAX_LABELS = 1_000
    UNAVAILABLE_TRADER_TTL_SECONDS = 30 * 60
    MAX_UNAVAILABLE_TRADERS = 1_000
    # How long a trader's record is reused: it changes only when a trade closes.
    RECORD_TTL_SECONDS = 60
    BUDGET = /\A\d{1,7}(?:\.\d{1,2})?\z/
    VERDICTS = %w[insufficient_data not_copyable mixed rarely_misses].freeze

    COPY = {
      "uk" => {
        focus: "🔎 Стежу за %<instrument>s. Повідомлю, коли OKX підтвердить закриття.",
        focus_pending: "Оновлюю дані OKX. Це посилання відкриє свіжий огляд.",
        focus_market: "OKX · ціна %<price>s · ставка фінансування %<funding>s · дані отримано %<at>s",
        focus_channel: "Останній сигнал за годину · @%<channel>s · %<side>s · %<at>s",
        focus_quiet: "За останню годину в зібраних каналах сигналів для цього контракту немає.",
        position_watch_limit: "Досягнуто ліміту підписок на позиції.",
        position_unavailable: "Ця позиція вже недоступна для підписки.",
        paper_entry_unavailable: "Для цієї позиції зараз немає доступного паперового плану. Можна підписатися на її оновлення.",
        plan_header: "🧭 План на ваш бюджет %<budget>s USDT",
        plan_go: "%<side>s %<instrument>s · плече %<leverage>s×\nМаржа %<margin>s USDT · обсяг %<notional>s USDT (≈ %<quantity>s)\nВхід: зараз %<price>s · у трейдера %<entry>s (%<drift>s)\nСтоп: %<stop>s · найгірший збиток %<loss>s USDT разом з комісіями\nВихід: коли OKX підтвердить закриття трейдера або на стопі.",
        plan_reduced: "Маржу зменшено: %<why>s.",
        plan_late: "⏳ Ціна вже пішла за входом трейдера (%<drift>s). Не доганяйте: чекайте відкату або наступної ставки.",
        plan_blocked: "⛔ Ставку не раджу: %<why>s.",
        plan_no_budget: "Щоб я порахував ставку під вас, задайте бюджет: /budget 300",
        plan_no_price: "Свіжої ціни поки немає. Відкрийте посилання ще раз за хвилину.",
        plan_disclaimer: "Це не фінансова порада: ордер ви ставите самі на OKX.",
        why_total_exposure: "усі відкриті ставки вже займають ліміт вашого бюджету",
        why_same_direction: "в цьому контракті й напрямку вже є ставки до ліміту",
        why_too_small: "бюджет замалий для ставки",
        why_price_ran_past_entry: "ціна вже пішла за входом",
        why_leverage_too_high: "плече трейдера %<leverage>s× вище за %<max>s×: його ліквідує дрібний рух, а сигнал приходить із запізненням",
        why_thin_record: "про трейдера виміряно %<measured>s угод із потрібних %<min>s: замало, щоб довіряти його влучанню",
        budget_current: "Бюджет особистих паперових позицій: %<budget>s USDT",
        budget_none: "Бюджет не задано для особистих паперових позицій.",
        budget_heading: "📌 Trading Lab · Бюджет",
        budget_subscriptions: "Підписки",
        budget_exposure_unavailable: "Дані про твої активні паперові позиції недоступні.",
        budget_exposure: "Зайнята маржа: %<used>s USDT · вільна: %<free>s USDT",
        budget_exposure_over: "Зайнята маржа перевищує бюджет на %<over>s USDT.",
        budget_active: "Активні паперові позиції",
        budget_position: "• %<instrument>s %<side>s · маржа %<margin>s USDT · плановий збиток на стопі: %<loss>s USDT",
        budget_more: "І ще %<count>d",
        budget_unavailable: "Не вдалося прочитати твій бюджет.",
        budget_invalid: "Вкажіть суму від 10 до 1000000 USDT, наприклад: /budget 300",
        card_following: "📌 Копіюю · %<side>s %<asset>s ×%<leverage>s",
        card_watching: "📌 Стежу · %<side>s %<asset>s",
        card_plan: "Маржа %<margin>s USDT · стоп %<stop>s · ризик ≤ %<loss>s USDT",
        card_trader: "Трейдер: %<mark>s (%<move>s від входу %<entry>s) · %<at>s UTC",
        card_close_notice: "🔀 %<side>s %<asset>s · трейдер закрив (%<move>s без плеча)%<outcome>s",
        card_exit_reminder: "🔔 %<side>s %<asset>s · час закрити паперову копію. OKX підтвердила закриття трейдера.",
        card_exit_price: "Ціна виходу трейдера: %<exit>s.",
        card_closed: "🔀 Трейдер закрив · закрийте копію\n%<side>s %<asset>s · вхід %<entry>s → вихід %<exit>s (%<move>s)%<outcome>s\nКомісії трейдера: даних немає",
        card_result: "Гіпотетично, якби ви вийшли разом із трейдером: ≈ %<result>s USDT до врахування витрат",
        paper_estimate: "Паперова копія ≈ %<net>s USDT (%<roi>s на маржу)\nВхід %<entry>s → вихід трейдера %<exit>s · маржа %<margin>s USDT · %<leverage>s×\nКомісії ≈ %<fees>s USDT · прослизання ≈ %<slip>s USDT · без фандингу",
        paper_unknown: "Паперова копія: бракує даних для розрахунку.",
        card_observed: "🔀 Трейдер закрив · %<side>s %<asset>s · вхід %<entry>s → вихід %<exit>s (%<move>s)%<outcome>s\nКомісії трейдера: даних немає",
        card_done: "✅ Копію закрито · %<side>s %<asset>s · вхід %<entry>s → вихід %<exit>s (%<move>s)",
        card_closed_button: "✅ Я закрив",
        card_live: "Ціна %<price>s",
        card_live_move: "Рух для позиції: %<moves>s",
        card_live_entry: "%<move>s від входу трейдера",
        card_live_signal: "%<move>s від сигналу",
        card_live_at: "оновлено %<at>s UTC",
        card_lasted: "Тривала %<duration>s",
        card_timeline: "Хронологія (UTC):",
        event_opened: "трейдер відкрив позицію · ціна %<entry>s",
        event_opened_no_price: "трейдер відкрив позицію",
        event_opened_signal: "Сигнал · ціна %<signal>s",
        event_opened_signal_delay: "Сигнал через %<delay>s · ціна %<signal>s",
        event_updated: "розмір %<before>s → %<after>s",
        event_revealed: "трейдер показав позицію",
        event_disappeared: "позиція зникла · чекаємо підтвердження закриття",
        event_closed: "ставка закрита · вихід %<exit>s",
        offer_closed: "Ця пропозиція вже неактуальна.",
        offer_unavailable: "Prism тимчасово недоступний. Спробуйте за хвилину.",
        watch_menu: "Оберіть трейдера OKX, за яким хочете стежити.",
        no_candidates: "OKX поки не повернув трейдерів. Спробуйте /watch пізніше.",
        subscribed: "✅ Ви підписані на %<label>s",
        subscribed_hint: "Підписку збережено.",
        unsubscribed: "🔕 Ви відписалися від %<label>s",
        unsubscribed_hint: "Підписку видалено.",
        rating: "Рейтинг за 90 днів: дохідність %<ninety>s · PnL %<pnl>s USDT",
        rating_days: "Прибуткових днів %<profit>s з %<total>s · частка прибуткових %<win>s · за останній день %<day>s",
        rating_unavailable: "Рейтинг тимчасово недоступний.",
        record: "Для підписника за сигналами Trading Lab: %<verdict>s",
        verdict_insufficient_data: "⏳ мало даних · %<count>s з %<needed>s угод",
        verdict_not_copyable: "🔴 не копіюється · підписник у мінусі",
        verdict_mixed: "🟡 змішаний",
        verdict_rarely_misses: "🟢 рідко промазує",
        record_numbers: "%<trades>s · влучання не менше %<bound>s · середній %<avg>s на угоду",
        bank_title: "💼 Паперовий банк Trading Lab",
        bank_start: "Старт %<date>s · %<cash>s USDT · %<share>s капіталу на угоду",
        bank_equity: "Капітал: %<equity>s USDT (%<return>s)",
        bank_trades: "Закрито угод: %<closed>s · виграшів %<wins>s · програшів %<losses>s · просадка %<drawdown>s",
        bank_open: "Відкрито копій: %<count>s · нереалізовано %<pnl>s USDT",
        bank_traders: "За трейдерами",
        bank_positions_label: "Відкриті копії",
        bank_settings: "Змінити бюджет",
        bank_screening: "Скринер",
        bank_result: "Від старту: %<pnl>s USDT",
        bank_closed: "Закриті копії (%<count>d): %<pnl>s USDT",
        bank_trader: "• %<code>s: %<pnl>s USDT за %<trades>s",
        bank_empty: "Угод ще не було: банк чекає на нові відкриття відібраних трейдерів.",
        bank_missing: "Паперовий банк ще не запущено.",
        bank_needs_reset: "Не вдалося перевірити, чи дійшла панель банку. Надішліть /bank, щоб отримати нову.",
        screen_title: "🔎 Відбір скринера %<date>s: пройшли %<passed>s з %<candidates>s",
        screen_row: "%<rank>s. %<name>s — підписник %<return>s, просадка %<drawdown>s, %<trades>s",
        screen_row_split: "%<rank>s. %<name>s — раніше %<return>s, просадка %<drawdown>s, %<trades>s · далі %<later>s, %<later_trades>s",
        screen_missing: "Скринер ще не завершив перший відбір.",
        bank_disclaimer: "Паперовий результат за правилами Trading Lab, не порада і не обіцянка прибутку.",
        not_advice: "Лише інформація, не порада. Рішення за вами.",
        list_command: "/watch_list — Підписки на трейдерів",
        list_instructions: "Переглядайте результати симуляцій та керуйте підписками.",
        list_loading: "Завантаження підписок…",
        card_title: "Трейдер",
        card_instructions: "Переглядайте активність та керуйте підпискою.",
        card_loading: "Завантаження картки…",
        card_subscribed: "✅ Ви підписані",
        card_not_subscribed: "Ви не підписані",
        card_subscribing: "Підписуємось…",
        unfollowing: "Відписуємось…",
        unfollowed: "Ви відписалися",
        undo: "Скасувати",
        undo_expired: "Скасувати вже не можна.",
        watch_usage: "Вкажіть код трейдера з /watch_list, наприклад /watch FE701D3CB0AC0E8F, або відкрийте картку за посиланням у списку.",
        trades_usage: "Угоди трейдера, найновіші зверху: /trades <код> [MU] [long|short] [7d|30d|90d], наприклад /trades FE701D3CB0AC0E8F MU 30d.",
        trades_unavailable: "Угоди трейдера зараз недоступні. Спробуйте трохи пізніше.",
        trades_gone: "Ця сторінка вже не оновлюється. Надішліть /trades ще раз.",
        list_title: "📋 Підписки: %<count>d з %<limit>d",
        list_hint: "Натисніть на ім’я трейдера, щоб відкрити картку та керувати підпискою.",
        list_empty: "Ви ще ні за ким не стежите. Відкрийте пошук трейдерів.",
        list_full: "Досягнуто ліміту підписок. Відпишіться від когось, щоб додати нового.",
        discover: "🔎 Знайти трейдерів", list_back: "‹ До підписок",
        list_divider: "Трейдери OKX · показники за даними OKX",
        no_candidates: "Немає нових кандидатів. Спробуйте пізніше.",
        retry_candidates: "Не вдалося оновити список. Спробуйте ще раз.",
        hide_candidate: "Сховати", candidate_hidden: "Сховано на 7 днів.",
        hidden_candidates: "Приховані трейдери", hidden_empty: "Зараз немає прихованих трейдерів.",
        hidden_until: "приховано до %{time} UTC", hidden_help: "Повернення в рекомендації не створює підписку.",
        restore_candidate: "Повернути", candidate_restored: "Знову може з’явитися в рекомендаціях.",
        win_rate: "Вдалих угод: %<rate>s (%<wins>d з %<closed>d)",
        suggestion_wins: " · вдалих угод %<rate>s",
        last_bet: "Остання ставка: %<bet>s",
        last_bet_none: "Остання ставка: немає даних",
        bet_open: "відкрита, зараз %<result>s",
        windows_line: "7 дн %<week>s · 30 дн %<month>s · 90 дн %<quarter>s",
        suggestion_line: "90 дн %<quarter>s · остання ставка %<bet>s",
        ago_now: "щойно", ago_minutes: "%<n>d хв тому", ago_hours: "%<n>d год тому", ago_days: "%<n>d дн тому",
        list_removed: "🔕 Ви відписалися від %<label>s.",
        list_cleared: "🔕 Усі підписки видалено.",
        unsubscribe_all: "Відписатися від усіх",
        list_changed: "ℹ️ Список підписок змінився з часу цього повідомлення. Перевірте його й повторіть.",
        list_replaced: "Відкрийте поточний список через /watch_list.",
        list_partial: "⚠️ Не всі підписки вдалося видалити. Нижче актуальний список.",
        list_cleared_unknown: "⚠️ Підписки могли видалитися лише частково, а актуальний список зараз недоступний. Відкрийте /watch_list за хвилину.",
        confirm_all: "Відписатися від усіх %<count>d трейдерів?",
        confirm_yes: "Так, відписатися від усіх",
        confirm_no: "Скасувати",
        subscribe: "Підписатися", unsubscribe: "Відписатися", following: "Ви слідкуєте", open_app: "Відкрити в Mini App",
        done_subscribed: "Підписано", done_unsubscribed: "Відписано",
        brokers_only: "Стеження за трейдерами доступне брокерам.",
        subscription_limit: "Досягнуто ліміту підписок (20).",
        watch_capacity: "У Trading Lab досягнуто ліміту підписаних трейдерів (50).",
        recommendation_hide_limit: "Приховано вже 200 трейдерів. Поверніть когось, щоб сховати іншого.",
        trader_unobservable: "OKX не віддає позиції цього трейдера.",
        suggestion_unobservable: "OKX не дає стежити за цим трейдером. Список оновлено.",
        unavailable: "Trading Lab тимчасово недоступний. Спробуйте за хвилину."
      },
      "en" => {
        focus: "🔎 Following %<instrument>s. I’ll notify you when OKX confirms the close.",
        focus_pending: "Refreshing OKX data. Reopen the link for the latest reading.",
        focus_market: "OKX · price %<price>s · funding rate %<funding>s · fetched %<at>s",
        focus_channel: "Latest signal this hour · @%<channel>s · %<side>s · %<at>s",
        focus_quiet: "No matching signal was collected from monitored channels in the last hour.",
        position_watch_limit: "Position subscription limit reached.",
        position_unavailable: "This position is no longer available to follow.",
        paper_entry_unavailable: "A paper plan is unavailable for this position. You can follow its updates.",
        plan_header: "🧭 Plan for your budget of %<budget>s USDT",
        plan_go: "%<side>s %<instrument>s · leverage %<leverage>s×\nMargin %<margin>s USDT · size %<notional>s USDT (≈ %<quantity>s)\nEntry: now %<price>s · trader's %<entry>s (%<drift>s)\nStop: %<stop>s · worst loss %<loss>s USDT with costs\nExit: when OKX confirms the trader's close, or at the stop.",
        plan_reduced: "Margin reduced: %<why>s.",
        plan_late: "⏳ The price has already moved past the trader's entry (%<drift>s). Don't chase: wait for a pullback or the next position.",
        plan_blocked: "⛔ I would not take this one: %<why>s.",
        plan_no_budget: "To size a stake for you, set a budget: /budget 300",
        plan_no_price: "No fresh price yet. Open the link again in a minute.",
        plan_disclaimer: "This is not financial advice: you place the order yourself on OKX.",
        why_total_exposure: "your open stakes already fill the limit of your budget",
        why_same_direction: "this contract and direction already holds stakes up to the limit",
        why_too_small: "the budget is too small for a stake",
        why_price_ran_past_entry: "the price has already run past the entry",
        why_leverage_too_high: "the trader's leverage %<leverage>s× is above %<max>s×: a small move liquidates it and the signal arrives late",
        why_thin_record: "only %<measured>s of the %<min>s trades needed have been measured for this trader: too few to trust the hit rate",
        budget_current: "Personal paper position budget: %<budget>s USDT",
        budget_none: "No budget set for personal paper positions.",
        budget_heading: "📌 Trading Lab · Budget",
        budget_subscriptions: "Subscriptions",
        budget_exposure_unavailable: "Your active paper positions are unavailable.",
        budget_exposure: "Margin used: %<used>s USDT · free: %<free>s USDT",
        budget_exposure_over: "Used margin is %<over>s USDT over your budget.",
        budget_active: "Active paper positions",
        budget_position: "• %<instrument>s %<side>s · margin %<margin>s USDT · planned loss at stop: %<loss>s USDT",
        budget_more: "And %<count>d more",
        budget_unavailable: "Your budget could not be read.",
        budget_invalid: "Send an amount from 10 to 1000000 USDT, for example: /budget 300",
        card_following: "📌 Copying · %<side>s %<asset>s ×%<leverage>s",
        card_watching: "📌 Watching · %<side>s %<asset>s",
        card_plan: "Margin %<margin>s USDT · stop %<stop>s · risk ≤ %<loss>s USDT",
        card_trader: "Trader: %<mark>s (%<move>s from entry %<entry>s) · %<at>s UTC",
        card_close_notice: "🔀 %<side>s %<asset>s · trader closed (%<move>s unleveraged)%<outcome>s",
        card_exit_reminder: "🔔 %<side>s %<asset>s · time to close the paper copy. OKX confirmed the trader's close.",
        card_exit_price: "Trader's exit price: %<exit>s.",
        card_closed: "🔀 The trader closed · close your copy\n%<side>s %<asset>s · entry %<entry>s → exit %<exit>s (%<move>s)%<outcome>s\nTrader fees: unknown",
        card_result: "Hypothetically, exiting with the trader: ≈ %<result>s USDT before costs",
        paper_estimate: "Paper copy ≈ %<net>s USDT (%<roi>s on margin)\nEntry %<entry>s → trader exit %<exit>s · margin %<margin>s USDT · %<leverage>s×\nFees ≈ %<fees>s USDT · slippage ≈ %<slip>s USDT · excludes funding",
        paper_unknown: "Paper copy: insufficient data to estimate the result.",
        card_observed: "🔀 The trader closed · %<side>s %<asset>s · entry %<entry>s → exit %<exit>s (%<move>s)%<outcome>s\nTrader fees: unknown",
        card_done: "✅ Copy closed · %<side>s %<asset>s · entry %<entry>s → exit %<exit>s (%<move>s)",
        card_closed_button: "✅ I closed it",
        card_live: "Price %<price>s",
        card_live_move: "Move for this position: %<moves>s",
        card_live_entry: "%<move>s from trader entry",
        card_live_signal: "%<move>s from signal",
        card_live_at: "updated %<at>s UTC",
        card_lasted: "Lasted %<duration>s",
        card_timeline: "Timeline (UTC):",
        event_opened: "trader opened the position · price %<entry>s",
        event_opened_no_price: "trader opened the position",
        event_opened_signal: "Signal · price %<signal>s",
        event_opened_signal_delay: "Signal after %<delay>s · price %<signal>s",
        event_updated: "size %<before>s → %<after>s",
        event_revealed: "the trader revealed the position",
        event_disappeared: "position gone · waiting for the close to be confirmed",
        event_closed: "position closed · exit %<exit>s",
        offer_closed: "This offer is no longer open.",
        offer_unavailable: "Prism is unavailable right now. Try again in a minute.",
        watch_menu: "Choose an OKX trader to follow.",
        no_candidates: "OKX returned no traders. Try /watch again later.",
        subscribed: "✅ You follow %<label>s",
        subscribed_hint: "Subscription saved.",
        unsubscribed: "🔕 You no longer follow %<label>s",
        unsubscribed_hint: "Subscription removed.",
        rating: "90-day record: return %<ninety>s · PnL %<pnl>s USDT",
        rating_days: "Profitable days %<profit>s of %<total>s · win ratio %<win>s · last day %<day>s",
        rating_unavailable: "The record is unavailable right now.",
        record: "For a follower of Trading Lab's signals: %<verdict>s",
        verdict_insufficient_data: "⏳ not enough data · %<count>s of %<needed>s trades",
        verdict_not_copyable: "🔴 not copyable · a follower loses money",
        verdict_mixed: "🟡 mixed",
        verdict_rarely_misses: "🟢 rarely misses",
        record_numbers: "%<trades>s · hit rate at least %<bound>s · average %<avg>s per trade",
        bank_title: "💼 Trading Lab paper bank",
        bank_start: "Started %<date>s · %<cash>s USDT · %<share>s of equity per trade",
        bank_equity: "Equity: %<equity>s USDT (%<return>s)",
        bank_trades: "Closed trades: %<closed>s · won %<wins>s · lost %<losses>s · drawdown %<drawdown>s",
        bank_open: "Open copies: %<count>s · unrealized %<pnl>s USDT",
        bank_traders: "By trader",
        bank_positions_label: "Open copies",
        bank_settings: "Change budget",
        bank_screening: "Screener",
        bank_result: "Since start: %<pnl>s USDT",
        bank_closed: "Closed copies (%<count>d): %<pnl>s USDT",
        bank_trader: "• %<code>s: %<pnl>s USDT over %<trades>s",
        bank_empty: "No trades yet: the bank waits for new openings of the chosen traders.",
        bank_missing: "The paper bank has not started yet.",
        bank_needs_reset: "The bot could not confirm the bank panel was delivered. Send /bank for a new one.",
        screen_title: "🔎 Screener's choice of %<date>s: %<passed>s of %<candidates>s passed",
        screen_row: "%<rank>s. %<name>s — follower %<return>s, drawdown %<drawdown>s, %<trades>s",
        screen_row_split: "%<rank>s. %<name>s — earlier %<return>s, drawdown %<drawdown>s, %<trades>s · later %<later>s, %<later_trades>s",
        screen_missing: "The screener has not finished its first screening yet.",
        bank_disclaimer: "A paper result under Trading Lab's rules, not advice and no promise of profit.",
        not_advice: "Information only, not advice. The decision is yours.",
        list_command: "/watch_list — Trader subscriptions",
        list_instructions: "Review simulation results and manage subscriptions.",
        list_loading: "Loading subscriptions…",
        card_title: "Trader",
        card_instructions: "Review activity and manage your subscription.",
        card_loading: "Loading the card…",
        card_subscribed: "✅ You follow this trader",
        card_not_subscribed: "You do not follow this trader",
        card_subscribing: "Following…",
        unfollowing: "Unfollowing…",
        unfollowed: "You unfollowed",
        undo: "Undo",
        undo_expired: "It is too late to undo.",
        watch_usage: "Give a trader code from /watch_list, for example /watch FE701D3CB0AC0E8F, or open the card from a link in the list.",
        trades_usage: "A trader's trades, newest first: /trades <code> [MU] [long|short] [7d|30d|90d], for example /trades FE701D3CB0AC0E8F MU 30d.",
        trades_unavailable: "The trader's trades are unavailable right now. Try again a little later.",
        trades_gone: "This page no longer updates. Send /trades again.",
        list_title: "📋 Subscriptions: %<count>d of %<limit>d",
        list_hint: "Tap a trader’s name to open their card and manage the subscription.",
        list_empty: "You do not follow anyone yet. Open trader discovery.",
        list_full: "Subscription limit reached. Unfollow someone to add a new trader.",
        discover: "🔎 Find traders", list_back: "‹ Subscriptions",
        list_divider: "OKX traders · metrics from OKX",
        no_candidates: "No new candidates. Try again later.",
        retry_candidates: "Could not refresh the list. Please try again.",
        hide_candidate: "Hide", candidate_hidden: "Hidden for 7 days.",
        hidden_candidates: "Hidden traders", hidden_empty: "No traders are hidden right now.",
        hidden_until: "hidden until %{time} UTC", hidden_help: "Restoring a trader does not subscribe you.",
        restore_candidate: "Restore", candidate_restored: "Eligible for recommendations again.",
        win_rate: "Winning trades: %<rate>s (%<wins>d of %<closed>d)",
        suggestion_wins: " · %<rate>s winning trades",
        last_bet: "Latest bet: %<bet>s",
        last_bet_none: "Latest bet: no data",
        bet_open: "open, now %<result>s",
        windows_line: "7d %<week>s · 30d %<month>s · 90d %<quarter>s",
        suggestion_line: "90d %<quarter>s · latest bet %<bet>s",
        ago_now: "just now", ago_minutes: "%<n>d min ago", ago_hours: "%<n>d h ago", ago_days: "%<n>d d ago",
        list_removed: "🔕 You no longer follow %<label>s.",
        list_cleared: "🔕 All subscriptions removed.",
        unsubscribe_all: "Unfollow all",
        list_changed: "ℹ️ Your subscriptions changed since this message. Check them and try again.",
        list_replaced: "Open the current list with /watch_list.",
        list_partial: "⚠️ Not every subscription could be removed. The current list is below.",
        list_cleared_unknown: "⚠️ Subscriptions may be removed only in part and the current list is unavailable. Open /watch_list in a minute.",
        confirm_all: "Unfollow all %<count>d traders?",
        confirm_yes: "Yes, unfollow all",
        confirm_no: "Cancel",
        subscribe: "Follow", unsubscribe: "Unfollow", following: "Following", open_app: "Open Mini App",
        done_subscribed: "Following", done_unsubscribed: "Unfollowed",
        brokers_only: "Following traders is available to brokers.",
        subscription_limit: "Subscription limit reached (20).",
        watch_capacity: "Trading Lab reached the subscribed-trader limit (50).",
        recommendation_hide_limit: "200 traders are already hidden. Restore one to hide another.",
        trader_unobservable: "OKX does not serve this trader's positions.",
        suggestion_unobservable: "OKX does not serve this trader’s positions. The list has been refreshed.",
        unavailable: "Trading Lab is unavailable right now. Try again in a minute."
      }
    }.freeze

    def initialize(trading_lab_api:, market_api:, telegram_api:, web_app_url: nil, list_state_dir: nil, hub: nil, cards: nil, close_digest: nil, trader_trades: nil, bot_username: nil, undo_seconds: UNDO_SECONDS, clock: -> { Time.now.utc }, pace: ChatPace.new)
      @pace = pace
      @replay_lock = Mutex.new
      @replay_chats = {}
      @clock = clock
      @undo_seconds = undo_seconds
      @transitions = []
      @transitions_lock = Mutex.new
      @hub = hub
      @cards = cards
      @close_digest = close_digest
      @trader_trades = trader_trades
      @lab = trading_lab_api
      @market = market_api
      @telegram = telegram_api
      @messages = PrismBot::Channels::Telegram::MessageLifecycle.new(
        telegram: telegram_api, delivery_error: TelegramAPI::Error, logger: Logger.new($stderr)
      )
      @web_app_url = web_app_url
      # The bot's own username (already configured as TELEGRAM_BOT_USERNAME), so list links open this bot and
      # not another one. Without it names stay plain text.
      @bot_username = bot_username && TelegramBotIdentity.validate!(bot_username)
      @labels = {}
      @labels_lock = Mutex.new
      @unavailable_traders = {}
      @unavailable_traders_lock = Mutex.new
      @records = {}
      @records_lock = Mutex.new
      @list_state_dir = list_state_dir
      FileUtils.mkdir_p(@list_state_dir, mode: 0o700) if @list_state_dir
      @list_messages = {}
      @bank_messages = {}
      @list_locks = Array.new(32) { Mutex.new }
    end

    def legend_keyboard(locale, keys: TradingLegend::TERMS.keys)
      TradingLegend.keyboard(locale, @bot_username, keys: keys)
    end

    # A person pressed the button an opening carried: "yes, let's work". Prism records it first (Hub adds the
    # version only while the offer is open and only once per person), then the position is followed as
    # when its link is opened. Pressing again only shows the same result.
    def take_offer(callback, offer, ref)
      return trades_offer(callback, offer, ref) if TraderTrades::OFFERS.include?(offer)
      return position_action(callback, offer, ref) if %w[watch hide unwatch].include?(offer)
      return cancel_paper_opening(callback, ref) if offer == "paper_cancel"
      return decide_paper_opening(callback, offer, ref) if %w[paper_entry paper_accept paper_skip].include?(offer)

      chat = callback.dig("message", "chat")
      return answer(callback, nil) unless @hub && offer == PositionOffer::FOLLOW && chat && chat["type"] == "private" && chat["id"] == callback.dig("from", "id")

      from = callback.fetch("from")
      locale = locale_of(from["language_code"])
      user = @market.authenticate_telegram(user: from, chat: chat)
      return answer(callback, text(locale, :brokers_only)) unless broker?(user)

      owner = @lab.watch_owner_reference(user.fetch("id"))
      unless @cards
        return unless claim_offer(callback, offer, ref, owner, locale)

        return focus_opening({ "chat" => chat, "from" => from }, ref)
      end

      chat_id = chat.fetch("id")
      message_id = callback.dig("message", "message_id")
      @cards.with_card_lock(chat_id, ref) do
        card = @cards.find(chat_id: chat_id, ref: ref)
        return answer(callback, nil) unless card && card[:message_id] == message_id

        case card[:state]
        when "offered"
          return answer(callback, nil) if card[:decision_message_id] || card[:decision]
          return unless claim_offer(callback, offer, ref, owner, locale)
        when "following"
          return answer(callback, nil) unless card[:owner] == owner && (!card[:digest] || card[:pin_pending])

          answer(callback, nil)
        else
          return answer(callback, nil)
        end
        follow_card(chat_id, message_id, owner, locale, ref)
      end
    end

    def position_action(callback, action, ref)
      chat = callback.dig("message", "chat")
      from = callback.fetch("from")
      return answer(callback, nil) unless @cards && chat && chat["type"] == "private" && chat["id"] == from["id"]

      locale = locale_of(from["language_code"])
      user = @market.authenticate_telegram(user: from, chat: chat)
      return answer(callback, text(locale, :brokers_only)) unless broker?(user)

      owner = @lab.watch_owner_reference(user.fetch("id"))
      chat_id = chat.fetch("id")
      @cards.with_card_lock(chat_id, ref) do
        card = @cards.find(chat_id: chat_id, ref: ref)
        return answer(callback, nil) unless card && card[:message_id] == callback.dig("message", "message_id")
        if action == "watch" && card[:state] == "offered"
          status = @lab.opening_status(owner: owner, id: ref)
          return answer(callback, text(locale, :position_unavailable)) if status.nil? || status["status"] == "closed"

          unique_code = status.fetch("unique_code")
          position = status.fetch("sub_position_id")
          @lab.add_position_watch(owner: owner, unique_code: unique_code, position: position)
          card = @cards.advance(chat_id, ref, from: "offered", to: "following", owner: owner, locale: locale,
                                unique_code: unique_code, position: position,
                                observing: true, copying: false, pin_pending: true)
          remove_decision_prompt(chat_id, ref, card[:decision_message_id]) if card[:decision_message_id]
          render_following_card(chat_id, ref, card, following_text(locale, status.fetch("instrument"), nil, status))
          announce_timeline(chat_id, ref, card, status)
        elsif (action == "hide" && card[:state] == "offered") ||
              (action == "unwatch" && card[:state] == "following" && card[:observing] && card[:owner] == owner)
          stopping = @cards.advance(chat_id, ref, from: card[:state], to: "stopping", locale: locale)
          finish_stopping(chat_id, ref, stopping)
        end
        answer(callback, nil)
      end
    rescue TradingLabAPI::JobError => error
      answer(callback, text(locale, error.code.to_sym))
    rescue TradingLabAPI::Error, TelegramAPI::Error
      answer(callback, text(locale, :offer_unavailable))
    end

    # A stopped card no longer reads market data. Retry clearing the subscription and its Telegram card.
    def finish_stopping(chat_id, ref, card)
      id = card.fetch(:message_id)
      remove_decision_prompt(chat_id, ref, card[:decision_message_id]) if card[:decision_message_id]
      if card[:observing]
        @lab.remove_position_watch(owner: card.fetch(:owner), unique_code: card.fetch(:unique_code), position: card.fetch(:position))
        unpin_observation(chat_id, id)
        edit_message(chat_id, id, PositionCardLabels.text(card[:locale], :unwatched), nil)
      else
        hide_message(chat_id, id, card[:locale])
      end
      @cards.advance(chat_id, ref, from: "stopping", to: "done")
    rescue TelegramAPI::Error => error
      raise unless error.chat_unavailable? || error.message.match?(/message to (delete|edit|unpin) not found/i)

      @cards.advance(chat_id, ref, from: "stopping", to: "done")
    end

    # Telegram deletes nothing older than 48 hours; such a card is emptied and its buttons taken away instead.
    def hide_message(chat_id, id, locale)
      @telegram.delete_message(chat_id: chat_id, message_id: id)
    rescue TelegramAPI::Error => error
      raise unless error.message.match?(/message can't be deleted/i)

      edit_message(chat_id, id, PositionCardLabels.text(locale, :hidden), nil)
    end

    def unpin_observation(chat_id, id)
      @telegram.unpin_chat_message(chat_id: chat_id, message_id: id)
    rescue TelegramAPI::Error => error
      raise unless error.message.match?(/message (is )?not pinned|no pinned message/i)
    end

    def decide_paper_opening(callback, offer, ref)
      chat = callback.dig("message", "chat")
      return answer(callback, nil) unless @cards && chat && chat["type"] == "private" && chat["id"] == callback.dig("from", "id")

      from = callback.fetch("from")
      locale = locale_of(from["language_code"])
      user = @market.authenticate_telegram(user: from, chat: chat)
      return answer(callback, text(locale, :brokers_only)) unless broker?(user)

      chat_id = chat.fetch("id")
      message_id = callback.dig("message", "message_id")
      owner = @lab.watch_owner_reference(user.fetch("id"))
      @cards.with_card_lock(chat_id, ref) do
        card = @cards.find(chat_id: chat_id, ref: ref)
        return answer(callback, nil) unless card && message_id

        prompt_id = card[:decision_message_id]
        expected_message_id = offer == "paper_entry" ? card[:message_id] : prompt_id
        return answer(callback, nil) unless message_id == expected_message_id

        if card[:decision]
          remove_decision_prompt(chat_id, ref, prompt_id) if prompt_id
          return answer(callback, nil)
        end
        return answer(callback, text(locale, :offer_closed)) unless card[:state] == "offered"

        if offer == "paper_skip"
          @cards.annotate(chat_id, ref, decision: "skipped")
        else
          accepted = @lab.accept_opening(owner: owner, id: ref)
          plan = accepted["plan"]
          unless accepted["accepted"] == true && actionable_plan?(plan)
            return answer(callback, text(locale, :paper_entry_unavailable))
          end

          # Persist acceptance before touching Telegram. A delivery failure cannot free a reserved
          # budget or let the same decision reserve it twice. Scheduled refresh repairs the card.
          @cards.advance(chat_id, ref, from: "offered", to: "following",
                         owner: owner, locale: locale, copying: true, pin_pending: true, decision: "accepted")
          begin
            status = @lab.opening_status(owner: owner, id: ref) || {}
            if status["status"] != "closed"
              body = following_text(locale, accepted.fetch("instrument"), plan, status)
              render_following_card(chat_id, ref, @cards.find(chat_id: chat_id, ref: ref), body)
            end
          rescue TradingLabAPI::Error, TelegramAPI::Error => error
            warn "Accepted paper card refresh failed (#{error.class})"
          end
        end
        remove_decision_prompt(chat_id, ref, prompt_id) if prompt_id
        answer(callback, nil)
      end
    rescue TradingLabAPI::JobError
      answer(callback, text(locale, :offer_closed))
    rescue TradingLabAPI::Error
      answer(callback, text(locale, :offer_unavailable))
    end

    def cancel_paper_opening(callback, ref)
      chat = callback.dig("message", "chat")
      return answer(callback, nil) unless @cards && chat && chat["type"] == "private" && chat["id"] == callback.dig("from", "id")

      from = callback.fetch("from")
      locale = locale_of(from["language_code"])
      user = @market.authenticate_telegram(user: from, chat: chat)
      return answer(callback, text(locale, :brokers_only)) unless broker?(user)

      chat_id = chat.fetch("id")
      owner = @lab.watch_owner_reference(user.fetch("id"))
      @cards.with_card_lock(chat_id, ref) do
        card = @cards.find(chat_id: chat_id, ref: ref)
        return answer(callback, nil) unless card && card[:state] == "following" && card[:owner] == owner &&
                                             card[:message_id] == callback.dig("message", "message_id") &&
                                             %w[accepted cancelled].include?(card[:decision])

        unless card[:decision] == "cancelled"
          result = @lab.cancel_accepted_opening(owner: owner, id: ref)
          return answer(callback, text(locale, :offer_unavailable)) unless result.fetch("cancelled", false)

          @cards.annotate(chat_id, ref, decision: "cancelled", copying: false, pin_pending: false, digest: nil)
        end
        # Do not invent an exit price or touch any exchange order. The card may still show the
        # trader's confirmed close, but is no longer pinned or counted as a paper acceptance.
        @telegram.unpin_chat_message(chat_id: chat_id, message_id: card.fetch(:message_id))
        status = @lab.opening_status(owner: owner, id: ref)
        if status && status["status"] != "closed"
          body = cancelled_paper_text(locale, status)
          edit_message(chat_id, card.fetch(:message_id), body, nil)
          @cards.annotate(chat_id, ref, digest: Digest::SHA256.hexdigest(body))
        end
        answer(callback, nil)
      end
    rescue TradingLabAPI::Error, TelegramAPI::Error
      answer(callback, text(locale, :offer_unavailable))
    end

    def cancelled_paper_text(locale, status)
      label = locale == "uk" ? "Паперову підписку скасовано." : "Paper position subscription cancelled."
      instrument = status.fetch("instrument").delete_suffix("-USDT-SWAP")
      [label, "#{status["side"].to_s.upcase} #{instrument}"].join("\n")
    end

    def paper_cancel_markup(locale, ref)
      label = locale == "uk" ? "Скасувати підписку на позицію" : "Cancel position subscription"
      keyboard([[button(label, "o:paper_cancel", ref)]])
    end

    def remove_decision_prompt(chat_id, ref, message_id)
      @telegram.delete_message(chat_id: chat_id, message_id: message_id)
      @cards.annotate(chat_id, ref, decision_message_id: nil)
    rescue TelegramAPI::Error => error
      warn "Paper decision prompt cleanup failed (#{error.class})"
    end

    def claim_offer(callback, offer, ref, owner, locale)
      @hub.act_record(kind: PositionOffer::RECORD_KIND, subject: PositionOffer.subject(ref), offer: offer, actor: owner)
      answer(callback, nil)
      true
    rescue PrismHubClient::Rejected => error
      accepted = error.code == "hub.records.already_acted"
      answer(callback, accepted ? nil : text(locale, :offer_closed))
      accepted
    rescue PrismHubClient::Error
      answer(callback, text(locale, :offer_unavailable))
      false
    end

    # Reuse the known Telegram message. Claim the Lab plan once; retries only
    # redraw or pin that exact card, never change the paper decision again.
    def follow_card(chat_id, message_id, owner, locale, ref)
      @cards.with_card_lock(chat_id, ref) do
        card = @cards.find(chat_id: chat_id, ref: ref)
        return unless card && card[:message_id] == message_id

        case card[:state]
        when "offered"
          result = @lab.accept_opening(owner: owner, id: ref)
          plan = result["plan"]
          copying = result["accepted"] == true && actionable_plan?(plan)
          plan = nil if !copying && actionable_plan?(plan)
          card = @cards.advance(chat_id, ref, from: "offered", to: "following",
                                owner: owner, locale: locale, copying: copying, pin_pending: copying,
                                decision: copying ? "accepted" : nil)
          status = @lab.opening_status(owner: owner, id: ref) || {}
          body = following_text(locale, result.fetch("instrument"), plan, status)
          render_following_card(chat_id, ref, card, body)
          announce_timeline(chat_id, ref, card, status)
        when "following"
          return unless card[:owner] == owner && (!card[:digest] || card[:pin_pending])

          refresh_card(chat_id, ref, card)
        end
      rescue TelegramAPI::Error => error
        mark_card_unavailable(chat_id, ref, error)
        warn "Position card follow edit failed (#{error.class})"
      end
    rescue TradingLabAPI::JobError => error
      @telegram.send_message(chat_id: chat_id, text: text(locale, error.code.to_sym))
    rescue TradingLabAPI::Error
      @telegram.send_message(chat_id: chat_id, text: text(locale, :unavailable))
    end

    # PrismDeliveryEndpoint: the close that replaces an opening nobody acted on keeps the card's timeline
    # (the close on top, the opening below) under the close text Hub rendered. Without the status, or when
    # both no longer fit one message, the rendered close stands alone.
    def closed_card_text(chat_id, ref, close_text)
      card = @cards&.find(chat_id: chat_id, ref: ref)
      return close_text unless card && card[:owner]

      status = @lab.opening_status(owner: card.fetch(:owner), id: ref)
      return close_text unless status && status["status"] == "closed" && !Array(status["timeline"]).empty?

      locale = card[:locale] || @cards.locale_of(chat_id) || PositionCardLabels::DEFAULT
      body = position_card_text(locale, status, header: close_text.strip)
      body.length <= TelegramAPI::MAX_TEXT_CHARS ? body : close_text
    rescue StandardError => error
      warn "Closed card timeline unavailable (#{error.class})"
      close_text
    end

    # The relay's way to show a confirmed close on the card of a followed position. True when the card shows
    # it (now or already); false allows fallback only for an absent/missing card.
    # :undeliverable means Telegram says the chat cannot receive; uncertainty stays pending.
    def close_living_card(chat_id, ref)
      return false unless @cards

      @cards.with_card_lock(chat_id, ref) do
        card = @cards.find(chat_id: chat_id, ref: ref)
        return false unless card
        return card[:delivery] == :undeliverable ? :undeliverable : false if card[:state] == "unavailable"
        return true if %w[closed done].include?(card[:state])
        return false unless %w[following closing].include?(card[:state])

        status = @lab.opening_status(owner: card.fetch(:owner), id: ref)
        raise PrismHubClient::Unavailable, "Confirmed close has no closed position snapshot yet" unless status && status["status"] == "closed"

        @cards.advance(chat_id, ref, from: "following", to: "closing")
        show_close(chat_id, ref, card, status, card.fetch(:locale, "uk"))
      rescue TelegramAPI::Error => error
        case mark_card_unavailable(chat_id, ref, error)
        when :missing then false
        when :undeliverable then :undeliverable
        else raise PrismHubClient::Unavailable, "Position close card update is pending"
        end
      end
    rescue TradingLabAPI::Error
      raise PrismHubClient::Unavailable, "Position close status is pending"
    end

    # Keeps every followed card current without sending a second message. A close and the reply about a new
    # timeline entry go at once; live numbers wait for the card's turn (ChatPace).
    def start_card_refresh(interval: 60)
      Thread.new do
        loop do
          sleep interval
          refresh_cards
        rescue StandardError => error
          warn "Position card refresh failed (#{error.class})"
        end
      end
    end

    def refresh_cards
      return unless @cards

      @pace.due(@cards.each_in("offered", "following", "closing", "stopping")).each do |chat_id, ref, card|
        next if card[:replacing] # The relay owns the close of an unaccepted offer.
        next if @pace.quiet?(chat_id)

        @pace.breathe(chat_id)
        turn = -> { @pace.turn?(chat_id, ref) }
        if card[:state] == "offered"
          refresh_offered_card(chat_id, ref, card, turn: turn)
        elsif card[:state] == "stopping"
          @cards.with_card_lock(chat_id, ref) do
            current = @cards.find(chat_id: chat_id, ref: ref)
            finish_stopping(chat_id, ref, current) if current[:state] == "stopping"
          end
        else
          refresh_card(chat_id, ref, card, turn: turn)
        end
      rescue TradingLabAPI::Error, TelegramAPI::Error, PrismHubClient::Unavailable => error
        @pace.heed(chat_id, error)
        warn "Position card #{ref} not refreshed (#{failure_name(error)})"
      end
    end

    # "I closed it": keep a short summary in the same card and release its pin.
    def copy_closed(callback, ref)
      chat = callback.dig("message", "chat")
      return answer(callback, nil) unless @cards && chat && chat["type"] == "private" && chat["id"] == callback.dig("from", "id")

      chat_id = chat.fetch("id")
      @cards.with_card_lock(chat_id, ref) do
        known = @cards.find(chat_id: chat_id, ref: ref)
        return answer(callback, nil) unless known && known[:message_id] == callback.dig("message", "message_id")

        next unless known[:state] == "closed"

        edit_message(chat_id, known[:message_id], known.fetch(:summary), nil)
        @cards.advance(chat_id, ref, from: "closed", to: "done")
        begin
          @telegram.unpin_chat_message(chat_id: chat_id, message_id: known[:message_id])
        rescue TelegramAPI::Error => error
          warn "Position card unpin failed (#{error.class})"
        end
      end
      answer(callback, nil)
    end

    def focus_opening(message, id)
      chat = message.fetch("chat")
      return unless chat["type"] == "private"
      from = message.fetch("from")
      locale = locale_of(from["language_code"])
      user = @market.authenticate_telegram(user: from, chat: chat)
      return @telegram.send_message(chat_id: chat.fetch("id"), text: text(locale, :brokers_only)) unless broker?(user)

      focus = @lab.focus_opening(owner: @lab.watch_owner_reference(user.fetch("id")), id: id)
      lines = [format(text(locale, :focus), instrument: focus.fetch("instrument"))]
      lines.concat(plan_lines(locale, focus["plan"], focus.fetch("instrument")))
      market = focus["market"]
      if market
        rate = market.dig("funding", "rate")
        lines << format(text(locale, :focus_market), price: market.dig("change_24h", "last") || "—",
                        funding: rate ? "#{(BigDecimal(rate) * 100).to_s('F')}%" : "—", at: market.fetch("fetched_at"))
      else
        lines << text(locale, :focus_pending)
      end
      signal = focus["channel_signal"]
      lines << if signal
                 format(text(locale, :focus_channel), channel: signal.fetch("channel"), side: signal.fetch("side").upcase, at: signal.fetch("published_at"))
               else
                 text(locale, :focus_quiet)
               end
      @telegram.send_message(chat_id: chat.fetch("id"), text: lines.join("\n"))
    rescue TradingLabAPI::JobError => error
      @telegram.send_message(chat_id: chat.fetch("id"), text: text(locale, error.code.to_sym))
    rescue TradingLabAPI::Error
      @telegram.send_message(chat_id: chat.fetch("id"), text: text(locale, :unavailable))
    end

    def show_watch_menu(message)
      chat = message.fetch("chat")
      return unless chat["type"] == "private"

      from = message.fetch("from")
      locale = locale_of(from["language_code"])
      user = @market.authenticate_telegram(user: from, chat: chat)
      return @telegram.send_message(chat_id: chat.fetch("id"), text: text(locale, :brokers_only)) unless broker?(user)

      traders = @lab.leaders(options: { limit: 5 }).fetch("traders")
      followed = followed_codes(user)
      rows = traders.filter_map do |trader|
        code = trader["unique_code"]
        next unless TradingLabAPI::UNIQUE_CODE.match?(code.to_s)

        label = trader["nickname"].to_s.strip[0, 64]
        label = code if label.empty?
        remember(code, label)
        if followed.include?(code)
          [button("✅ #{text(locale, :following)} · #{label} · #{text(locale, :unsubscribe)}", "wu", code)]
        else
          [button("#{text(locale, :subscribe)} · #{label}", "ws", code)]
        end
      end
      owner = @lab.watch_owner_reference(user.fetch("id"))
      replace_watch_panel(owner, chat.fetch("id"), list: false) do
        [text(locale, rows.empty? ? :no_candidates : :watch_menu), rows.empty? ? nil : keyboard(rows)]
      end
    rescue TradingLabAPI::Error
      @telegram.send_message(chat_id: chat.fetch("id"), text: text(locale, :unavailable))
    end

    # The paper bank and the screener's latest choice, in one message for an active broker or admin.
    # Either part that Trading Lab cannot give says so; the other is still shown.
    # `/budget` shows what the person will put at risk; `/budget 300` sets it. The plan for every position
    # they follow is sized from it.
    def show_budget(message, argument)
      chat = message.fetch("chat")
      return unless chat["type"] == "private"

      from = message.fetch("from")
      locale = locale_of(from["language_code"])
      user = @market.authenticate_telegram(user: from, chat: chat)
      return @telegram.send_message(chat_id: chat.fetch("id"), text: text(locale, :brokers_only)) unless broker?(user)

      owner = @lab.watch_owner_reference(user.fetch("id"))
      amount = argument.to_s.strip
      unless amount.empty?
        return @telegram.send_message(chat_id: chat.fetch("id"), text: text(locale, :budget_invalid)) unless BUDGET.match?(amount)

        @lab.set_watch_budget(owner: owner, amount: amount)
      end
      show_bank_panel(chat.fetch("id"), user, locale)
    rescue ArgumentError
      @telegram.send_message(chat_id: chat.fetch("id"), text: text(locale, :budget_invalid))
    rescue TradingLabAPI::Error
      @telegram.send_message(chat_id: chat.fetch("id"), text: text(locale, :unavailable))
    end

    def show_bank(message, replace: false)
      chat = message.fetch("chat")
      return unless chat["type"] == "private"

      from = message.fetch("from")
      locale = locale_of(from["language_code"])
      user = @market.authenticate_telegram(user: from, chat: chat)
      return @telegram.send_message(chat_id: chat.fetch("id"), text: text(locale, :brokers_only)) unless broker?(user)

      show_bank_panel(chat.fetch("id"), user, locale, replace: replace)
    end

    def clear_command(message)
      @messages.clear_command(message)
    end

    def start_bank_refresh(interval: 60)
      Thread.new do
        loop do
          sleep interval
          begin
            refresh_daily_watch_lists
          rescue StandardError => error
            warn "Daily watch list refresh failed (#{error.class})"
          end
          refresh_bank_messages
        rescue StandardError => error
          warn "Paper bank refresh failed (#{error.class})"
        end
      end
    end

    # Background updates edit the stored panel through the shared engine; they never send a new one.
    # Refresh existing watch panels once per UTC day. A command always reads fresh activity.
    def refresh_daily_watch_lists
      day = @clock.call.utc.strftime("%Y-%m-%d")
      return if @watch_digest_day == day

      chat_ids = if @list_state_dir
                   Dir.glob("*.pstore", base: @list_state_dir).filter_map do |filename|
                     Integer(filename.delete_suffix(".pstore"), 10, exception: false)
                   end
                 else
                   @list_messages.keys.map(&:last).uniq
                 end
      unless chat_ids.empty?
        @market.active_users.each do |user|
          next unless broker?(user)
          attributes = user.fetch("attributes")
          chat_id = Integer(attributes["telegram_chat_id"].to_s, 10, exception: false)
          next unless chat_ids.include?(chat_id) && attributes["telegram_user_id"].to_s == chat_id.to_s

          owner = @lab.watch_owner_reference(user.fetch("id"))
          with_watch_panel(owner, chat_id) do |panel|
            next panel unless panel && panel[:list] && !panel[:hidden_view] && panel[:digest_day] != day

            locale = panel[:locale] || locale_of(attributes["language_code"])
            body, markup = list_view(locale, subscriptions(owner))
            edit_message(chat_id, panel.fetch(:message_id), body, markup)
            panel.merge(locale: locale, digest_day: day, mode: "list", page: nil, after: nil)
          end
        rescue TradingLabAPI::Error, TelegramAPI::Error => error
          warn "Daily watch list refresh failed (#{error.class})"
        end
      end
      @watch_digest_day = day
    end

    def refresh_bank_messages
      chat_ids = if @list_state_dir
                   Dir.glob("bank-*.pstore", base: @list_state_dir).filter_map do |filename|
                     Integer(filename.delete_prefix("bank-").delete_suffix(".pstore"), 10, exception: false)
                   end
                 else
                   @bank_messages.keys
                 end
      chat_ids = chat_ids.reject { |chat_id| @pace.quiet?(chat_id) }
      return if chat_ids.empty?

      brokers = nil
      reports = {}
      experiments = {}
      chat_ids.each do |chat_id|
        with_bank_lock(chat_id) do
          binding = read_bank_binding(chat_id)
          slot = bank_slot(binding)
          next unless slot.current || slot.candidate || slot.retired

          brokers ||= @market.active_users.select { |user| broker?(user) }.to_h { |user| [user.fetch("id"), user] }
          broker = brokers[binding[:owner]]
          next unless broker

          attributes = broker.fetch("attributes")
          next unless attributes["telegram_chat_id"].to_s == chat_id.to_s &&
                      attributes["telegram_user_id"].to_s == chat_id.to_s

          locale = binding.fetch(:locale)
          report = reports[locale] ||= bank_report(locale)
          experiment = experiments[[locale, admin?(broker)]] ||= experiment_lines(locale, broker)
          body = bank_text(locale, broker, report: report, experiment: experiment, refresh: true)
          next unless body

          drive_bank_slot(chat_id, binding, PrismBotCore::Request.refresh(Digest::SHA256.hexdigest(body)), body, bank_keyboard(locale, body))
        end
      rescue TelegramAPI::Error => error
        warn "Paper bank message edit failed (#{failure_name(error)})"
      end
    end

    # /trades <code> [instrument] [long|short] [7d|30d|90d]: a page of the trader's closed trades, newest
    # first, for brokers in their private chat.
    def show_trades(message, argument)
      chat = message.fetch("chat")
      from = message.fetch("from")
      return unless chat["type"] == "private" && chat["id"] == from["id"]

      locale = locale_of(from["language_code"])
      chat_id = chat.fetch("id")
      user = @market.authenticate_telegram(user: from, chat: chat)
      return @telegram.send_message(chat_id: chat_id, text: text(locale, :brokers_only)) unless broker?(user)
      return @telegram.send_message(chat_id: chat_id, text: text(locale, :trades_unavailable)) unless @trader_trades

      query = TraderTrades.parse(argument)
      return @telegram.send_message(chat_id: chat_id, text: text(locale, :trades_usage)) unless query

      @trader_trades.show(chat_id, query, locale: locale)
    rescue TradingLabAPI::Error, PrismHubClient::Error, TraderTrades::Gone, ArgumentError => error
      warn "Trader trades failed (#{error.class})"
      @telegram.send_message(chat_id: chat_id, text: text(locale, :trades_unavailable)) if chat_id
    end

    def trades_offer(callback, offer, ref)
      chat = callback.dig("message", "chat")
      from = callback.fetch("from")
      return answer(callback, nil) unless @trader_trades && chat && chat["type"] == "private" && chat["id"] == from["id"]

      locale = locale_of(from["language_code"])
      return answer(callback, text(locale, :brokers_only)) unless broker?(@market.authenticate_telegram(user: from, chat: chat))

      @trader_trades.press(chat.fetch("id"), callback.dig("message", "message_id"), offer, ref, locale: locale)
      answer(callback, nil)
    rescue TraderTrades::Gone
      answer(callback, text(locale, :trades_gone))
    rescue TradingLabAPI::Error, PrismHubClient::Error, ArgumentError => error
      warn "Trader trades page failed (#{error.class})"
      answer(callback, text(locale, :trades_unavailable))
    end

    def show_trader(message, code)
      chat = message.fetch("chat")
      from = message.fetch("from")
      return unless chat["type"] == "private" && chat["id"] == from["id"]

      locale = locale_of(from["language_code"])
      user = @market.authenticate_telegram(user: from, chat: chat)
      chat_id = chat.fetch("id")
      return @telegram.send_message(chat_id: chat_id, text: text(locale, :brokers_only)) unless broker?(user)
      return @telegram.send_message(chat_id: chat_id, text: text(locale, :watch_usage)) unless TradingLabAPI::UNIQUE_CODE.match?(code.to_s)

      owner = @lab.watch_owner_reference(user.fetch("id"))
      send_trader_card(chat_id, locale, owner, code)
    end

    def send_trader_card(chat_id, locale, owner, code)
      id = @telegram.send_tracked_message(chat_id: chat_id, text: trader_header(locale, code) + text(locale, :card_loading)).fetch("message_id")
      render_trader_card(chat_id, id, locale, owner, code)
    end

    def trader_header(locale, code)
      "/watch #{code} — #{text(locale, :card_title)}\n\n#{text(locale, :card_instructions)}\n\n"
    end

    def render_trader_card(chat_id, id, locale, owner, code, notice: nil, known_subscription: nil, known_label: nil, known_hidden: nil)
      subscribed = known_subscription
      hidden = known_hidden
      label = known_label || remembered_label(code)
      if subscribed.nil?
        followed = subscriptions(owner)
        subscribed = followed.any? { |entry| entry.first == code }
        label = followed.to_h[code] || label
      end
      hidden = hidden_recommendation?(owner, code) if hidden.nil? && !subscribed
      data = @lab.trader_activity(code)
      lines = [label, subscribed ? text(locale, :card_subscribed) : text(locale, :card_not_subscribed),
               notice, record_text(locale, code), bet_line(locale, data), win_rate_line(locale, data)]
      lines << windows_line(locale, data) if data["windows"]&.any?
      markup = subscribed ? following_keyboard(locale, code) : card_follow_keyboard(locale, code, hidden)
      edit_message(chat_id, id, trader_header(locale, code) + lines.compact.join("\n"), markup)
    rescue TradingLabAPI::Error
      if known_subscription.nil? && notice.nil?
        edit_message(chat_id, id, trader_header(locale, code) + text(locale, :unavailable), nil)
      else
        state = subscribed.nil? ? nil : text(locale, subscribed ? :card_subscribed : :card_not_subscribed)
        lines = [label, state, notice, text(locale, :unavailable)].compact.uniq
        markup = subscribed ? following_keyboard(locale, code) : card_follow_keyboard(locale, code, hidden)
        edit_message(chat_id, id, trader_header(locale, code) + lines.join("\n"), markup)
      end
    end

    # Whether the trader is hidden from this owner's recommendations. Unknown counts as not hidden:
    # the card then offers Hide, which is idempotent in Trading Lab.
    def hidden_recommendation?(owner, code)
      @lab.recommendation_hides(owner: owner).any? { |entry| entry["unique_code"] == code }
    rescue TradingLabAPI::Error
      false
    end

    # Hide or restore from a trader card: the same account-wide preference as the discovery screen.
    # The card stays a card and shows the result; no subscription is written.
    def hide_from_card(callback, owner, chat_id, locale, code, hide:)
      id = callback.fetch("message").fetch("message_id")
      # Serialize the preference write, card edit and panel reconciliation with
      # the other watch actions; a slower Hide must not redraw after Restore.
      with_watch_panel(owner, chat_id) do |panel|
        if hide
          @lab.hide_recommendation(owner: owner, unique_code: code, label: remembered_label(code))
        else
          @lab.restore_recommendation(owner: owner, unique_code: code)
        end
        notice = text(locale, hide ? :candidate_hidden : :candidate_restored)
        answer_subscription(callback, notice)
        begin
          render_trader_card(chat_id, id, locale, owner, code, notice: notice, known_hidden: hide)
        rescue TelegramAPI::Error => error
          # This mutation already succeeded. A missing card must not prevent
          # refreshing a different, still-editable panel.
          warn "Trader hide or restore result edit failed (#{error.class})"
        end
        refresh_candidate_panel(panel, owner, chat_id, locale, except: id)
      end
    end

    # Called under the watch panel lock. Keep the active screen and page.
    def refresh_candidate_panel(panel, owner, chat_id, locale, except:)
      return panel unless panel && panel[:list] && panel[:message_id] != except && %w[discover hidden].include?(panel[:mode])

      view_locale = panel[:locale] || locale
      view = if panel[:mode] == "discover"
               discovery_view(view_locale, subscriptions(owner), nil, owner)
             else
               hidden_candidates_view(view_locale, owner, page: panel[:page] || 0, after: panel[:after])
             end
      panel.merge(message_id: show_list_message(chat_id, panel.fetch(:message_id), *view))
    rescue TradingLabAPI::Error, TelegramAPI::Error => error
      warn "Watch panel refresh after a card hide failed (#{error.class})"
      panel
    end

    # Which screen of the panel a list action leaves open, so another flow can redraw that same screen.
    def panel_screen(action, unique_code)
      case action
      when "f", "r", "m" then { mode: "discover", page: nil, after: nil }
      when "g" then { mode: "hidden", page: unique_code.to_i, after: nil }
      when "j" then { mode: "hidden", page: nil, after: unique_code }
      else { mode: "list", page: nil, after: nil }
      end
    end

    def show_watch_list(message)
      chat = message.fetch("chat")
      return unless chat["type"] == "private"

      from = message.fetch("from")
      locale = locale_of(from["language_code"])
      user = @market.authenticate_telegram(user: from, chat: chat)
      return @telegram.send_message(chat_id: chat.fetch("id"), text: text(locale, :brokers_only)) unless broker?(user)

      chat_id = chat.fetch("id")
      owner = @lab.watch_owner_reference(user.fetch("id"))
      # A command is an answer to be seen: the list goes to the bottom of the chat. Editing the old
      # message in place would change something far up (or nothing, when the text is the same, which
      # Telegram refuses) and the command would look dead. Presses on the list still edit it in place.
      # The command answers at once with a loading panel, then fills that same message with the list
      # or the error, so a slow Trading Lab never leaves the command unanswered.
      with_watch_panel(owner, chat_id) do |panel|
        message_id = @messages.replace(chat_id: chat_id, previous_id: panel&.fetch(:message_id),
                                       text: watch_list_body(locale, text(locale, :list_loading)), reply_markup: nil)
        begin
          body, markup = list_view(locale, subscriptions(owner))
          message_id = show_list_message(chat_id, message_id, body, markup)
        rescue TradingLabAPI::Error
          message_id = show_list_message(chat_id, message_id, watch_list_body(locale, text(locale, :unavailable)), nil)
        end
        { message_id: message_id, list: true, locale: locale, digest_day: @clock.call.utc.strftime("%Y-%m-%d") }
      end
    rescue TradingLabAPI::Error
      @telegram.send_message(chat_id: chat.fetch("id"), text: text(locale, :unavailable))
    end

    # Follow and unfollow replace the message with the result and the trader's 90-day record.
    def handle_action(callback, action, unique_code)
      raise ArgumentError, "unknown action" unless ACTIONS.include?(action)
      return answer(callback, nil) if action == "n"

      locale = locale_of(callback.fetch("from", {})["language_code"])
      chat = callback.dig("message", "chat")
      return answer(callback, nil) unless chat && chat["type"] == "private" && chat["id"] == callback.dig("from", "id")

      user = @market.authenticate_telegram(user: callback.fetch("from"), chat: chat)
      return answer(callback, text(locale, :brokers_only)) unless broker?(user)

      owner = @lab.watch_owner_reference(user.fetch("id"))
      chat_id = chat.fetch("id")
      if action == "v"
        answer(callback, nil)
        return send_trader_card(chat_id, locale, owner, unique_code)
      end

      if %w[details hide].include?(action)
        @close_digest&.press(chat_id, callback.dig("message", "message_id"), action, unique_code)
        return answer(callback, nil)
      end
      if %w[l positions traders settings].include?(action)
        return bank_action(callback, action, user.fetch("id"), owner, chat_id, locale)
      end
      if action == "screening"
        @telegram.send_message(chat_id: chat_id, text: screen_lines(locale).join("\n"))
        return answer(callback, nil)
      end

      return hide_from_card(callback, owner, chat_id, locale, unique_code, hide: action == "x") if %w[x o].include?(action)

      if LIST_ACTIONS.include?(action)
        return with_watch_panel(owner, chat_id) do |panel|
          message_id = callback.fetch("message").fetch("message_id")
          if panel && (!panel[:list] || panel[:message_id] != message_id)
            answer(callback, text(locale, :list_replaced))
            panel
          else
            handle_list_action(callback, action, unique_code, locale, owner)
            { message_id: message_id, list: true, hidden_view: %w[g j].include?(action), locale: locale, digest_day: @clock.call.utc.strftime("%Y-%m-%d") }
              .merge(panel_screen(action, unique_code))
          end
        end
      end

      if action == "s" && callback.dig("message", "text").to_s.start_with?("/watch #{unique_code} — ")
        return subscribe_from_card(callback, owner, chat_id, locale, unique_code)
      end
      return unsubscribe_trader(callback, owner, chat_id, locale, unique_code) if action == "u"
      return undo_unsubscribe(callback, owner, chat_id, locale, unique_code) if action == "z"

      label = label_for(owner, unique_code)
      with_watch_panel(owner, chat_id) do |panel|
        if action == "s"
          @lab.watch_subscribe(owner: owner, unique_code: unique_code, label: label)
        else
          @lab.watch_unsubscribe(owner: owner, unique_code: unique_code)
        end
        next panel unless panel && panel[:list] && !panel[:hidden_view]

        refresh_list_panel(owner, chat_id, panel, locale)
      end

      if action == "s"
        edit(callback, result_text(locale, :subscribed, :subscribed_hint, label, unique_code), following_keyboard(locale, unique_code))
        answer(callback, text(locale, :done_subscribed))
      else
        edit(callback, result_text(locale, :unsubscribed, :unsubscribed_hint, label, unique_code), follow_keyboard(locale, unique_code))
        answer(callback, text(locale, :done_unsubscribed))
      end
    rescue TradingLabAPI::JobError => error
      answer(callback, COPY.fetch(locale || "en").fetch(error.code.to_sym, text(locale, :unavailable)))
    rescue TradingLabAPI::Error
      answer(callback, text(locale, :unavailable))
    end

    # The card stays a card after a subscription attempt. Callback toasts alone
    # disappear before a user can see why an otherwise unchanged card failed.
    def subscribe_from_card(callback, owner, chat_id, locale, code)
      id = callback.fetch("message").fetch("message_id")
      with_watch_panel(owner, chat_id) do |panel|
        # Keep the previous action available even if Telegram cannot deliver the final edit.
        # The lab's subscribe endpoint is idempotent for this owner and trader.
        begin
          edit_message(chat_id, id, trader_header(locale, code) + text(locale, :card_subscribing), follow_keyboard(locale, code))
        rescue TelegramAPI::Error
          answer_subscription(callback, text(locale, :unavailable))
          next panel
        end

        label = remembered_label(code)
        subscribed = nil
        notice = nil
        begin
          followed = subscriptions(owner)
          subscribed = followed.any? { |entry| entry.first == code }
          label = followed.to_h[code] || label
          @lab.watch_subscribe(owner: owner, unique_code: code, label: label)
          subscribed = true
        rescue TradingLabAPI::Error => error
          # A transport failure has an unknown outcome; never assert a failed write.
          subscribed = nil unless error.is_a?(TradingLabAPI::JobError)
          notice = error.is_a?(TradingLabAPI::JobError) ? COPY.fetch(locale).fetch(error.code.to_sym, text(locale, :unavailable)) : text(locale, :unavailable)
          remember_unavailable_trader(code) if error.is_a?(TradingLabAPI::JobError) && error.code == "trader_unobservable"
        end

        answer_subscription(callback, notice || text(locale, :done_subscribed))
        render_subscription_result(chat_id, id, locale, owner, code, subscribed, label, notice)
        next panel unless panel && panel[:list] && !panel[:hidden_view] && (subscribed || notice)

        refresh_list_panel(owner, chat_id, panel, locale)
      end
    end

    def answer_subscription(callback, message)
      answer(callback, message)
    rescue TelegramAPI::Error => error
      warn "Trader subscription acknowledgement failed (#{error.class})"
    end

    def render_subscription_result(chat_id, id, locale, owner, code, subscribed, label, notice)
      render_trader_card(chat_id, id, locale, owner, code, notice: notice,
                         known_subscription: subscribed, known_label: label)
    rescue TelegramAPI::Error
      # If the detailed edit failed, try a small result with the known state and action.
      # Do not send a duplicate message or repeat the subscription write.
      lines = [label, subscribed.nil? ? nil : text(locale, subscribed ? :card_subscribed : :card_not_subscribed),
               notice, text(locale, :unavailable)].compact.uniq
      markup = subscribed ? following_keyboard(locale, code) : card_follow_keyboard(locale, code, nil)
      begin
        edit_message(chat_id, id, trader_header(locale, code) + lines.join("\n"), markup)
      rescue TelegramAPI::Error
        warn "Trader subscription result edit failed (#{error.class})"
      end
    end

    def unsubscribe_trader(callback, owner, chat_id, locale, code)
      id = callback.fetch("message").fetch("message_id")
      label = label_for(owner, code)
      with_watch_panel(owner, chat_id) do |panel|
        if panel && panel[:undo_code] && panel[:message_id] == id
          answer(callback, nil)
          next panel
        end
        answer(callback, nil)
        edit_message(chat_id, id, trader_header(locale, code) + text(locale, :unfollowing), nil)
        begin
          @lab.watch_unsubscribe(owner: owner, unique_code: code)
        rescue TradingLabAPI::Error
          render_trader_card(chat_id, id, locale, owner, code)
          next panel
        end
        edit_message(chat_id, id, trader_header(locale, code) + text(locale, :unfollowed),
                     keyboard([[button(text(locale, :undo), "wz", code)]]))
        deadline = @clock.call.to_f + @undo_seconds
        start_transition do
          sleep @undo_seconds
          with_watch_panel(owner, chat_id) do |current|
            next current unless current && current[:message_id] == id && current[:undo_deadline] == deadline

            body, markup = list_view(locale, subscriptions(owner))
            fresh = show_list_message(chat_id, id, body, markup)
            previous = current[:previous_list_id]
            if previous && previous != fresh
              begin
                @telegram.delete_message(chat_id: chat_id, message_id: previous)
              rescue TelegramAPI::Error
                # The previous list may already have been removed.
              end
            end
            { message_id: fresh, list: true, locale: locale, digest_day: @clock.call.utc.strftime("%Y-%m-%d") }
          end
        end
        { message_id: id, list: false, undo_code: code, undo_label: label, undo_deadline: deadline,
          previous_list_id: panel && (panel[:list] ? panel[:message_id] : panel[:previous_list_id]) }
      end
    end

    def undo_unsubscribe(callback, owner, chat_id, locale, code)
      id = callback.fetch("message").fetch("message_id")
      with_watch_panel(owner, chat_id) do |panel|
        unless panel && panel[:message_id] == id && panel[:undo_code] == code && @clock.call.to_f < panel[:undo_deadline]
          # A restart, a newer unfollow or the end of the window: say so, and leave no button that does nothing.
          answer(callback, text(locale, :undo_expired))
          render_trader_card(chat_id, id, locale, owner, code)
          next panel
        end
        @lab.watch_subscribe(owner: owner, unique_code: code, label: panel[:undo_label])
        answer(callback, nil)
        render_trader_card(chat_id, id, locale, owner, code)
        previous = panel[:previous_list_id]
        next nil unless previous

        previous_panel = { message_id: previous, list: true, locale: locale, digest_day: @clock.call.utc.strftime("%Y-%m-%d") }
        refresh_list_panel(owner, chat_id, previous_panel, locale)
      end
    end

    # Waits for the unfollow transitions that are still running (tests and an orderly shutdown).
    def await_transitions
      @transitions_lock.synchronize { @transitions.dup }.each(&:join)
    end

    private

    # A background step after an answer, such as turning a card into the list when the undo window ends. A
    # failure is logged and never kills the bot; it leaves the card as it is.
    def start_transition(&step)
      @transitions_lock.synchronize do
        @transitions.select!(&:alive?)
        @transitions << Thread.new do
          step.call
        rescue StandardError => error
          warn "Unfollow transition failed (#{error.class})"
        end
      end
    end

    # The trader's name as Trading Lab's trader entity gives it (the older `nickname` for an older lab);
    # a trader with no name is shown by the code.
    def bank_trader_name(item)
      raw = item.dig("trader", "name") if item["trader"].is_a?(Hash)
      name = (raw || item["nickname"]).to_s.gsub(/[[:space:][:cntrl:]]+/, " ").strip[0, 32]
      name.empty? ? item["unique_code"] : name
    end

    def bank_action(callback, action, user_id, owner, chat_id, locale)
      current = with_bank_lock(chat_id) { read_bank_binding(chat_id) }
      slot = bank_slot(current)
      pressed = callback.dig("message", "message_id")
      unless current && current[:owner] == user_id && pressed && [slot.current, slot.candidate].include?(pressed)
        return answer(callback, text(locale, :list_replaced))
      end

      unless action == "l"
        body = case action
               when "settings" then text(locale, :budget_invalid)
               when "traders"
                 rows = @lab.paper_bank.fetch("by_trader").first(20)
                 rows.map do |item|
                   format(text(locale, :bank_trader), code: bank_trader_name(item), pnl: signed_plain(item["pnl"]),
                          trades: trades_text(locale, item["trades"], accusative: true))
                 end.join("\n")
               when "positions"
                 @lab.paper_bank.fetch("open_positions").first(30).map do |item|
                   "#{item['instrument']} #{item['side']} · #{signed_plain(item['unrealized_pnl'])} USDT"
                 end.join("\n")
               end
        label = { "settings" => :bank_settings, "positions" => :bank_positions_label, "traders" => :bank_traders }.fetch(action)
        @telegram.send_message(chat_id: chat_id, text: [text(locale, label), body.empty? ? "—" : body].join("\n"))
        return answer(callback, nil)
      end

      # A press asks to see the list, so it goes to the bottom of the chat like /watch_list. Editing an
      # earlier list in place would change a message far up, or one hidden by a cleared history.
      replace_watch_panel(owner, chat_id, list: true, locale: locale) { list_view(locale, subscriptions(owner)) }
      answer(callback, nil)
    end

    # The shared Prism Bot engine decides every send, edit, pin and removal of the main panel; this
    # class only renders it, performs those actions and stores the slot. `replace` is the explicit
    # reset: a visible new card that is pinned before the previous one is removed. Returns the ID of
    # an earlier panel that was shown again, so the caller can point to it.
    def show_bank_panel(chat_id, user, locale, replace: false)
      user_id = user.fetch("id")
      with_bank_lock(chat_id) do
        stored = read_bank_binding(chat_id)
        stored = nil unless stored && stored[:owner] == user_id
        before = bank_slot(stored).current
        body = bank_text(locale, user)
        fingerprint = Digest::SHA256.hexdigest(body)
        request = replace ? PrismBotCore::Request.reset(fingerprint) : PrismBotCore::Request.open(fingerprint)
        step = drive_bank_slot(chat_id, stored || { owner: user_id }, request, body, bank_keyboard(locale, body), locale: locale)
        if step.action.type == :needs_reset
          @telegram.send_message(chat_id: chat_id, text: text(locale, :bank_needs_reset))
          next nil
        end

        current = step.slot.current
        current if !replace && current && current == before
      end
    end

    # Runs one request until the engine is done, storing the slot after every step.
    def drive_bank_slot(chat_id, binding, request, body, markup, locale: binding.fetch(:locale))
      base = { owner: binding.fetch(:owner), locale: locale }
      step = PrismBotCore.start(bank_slot(binding), request)
      until step.action.final?
        write_bank_binding(chat_id, base.merge(slot: step.slot.to_h))
        step = PrismBotCore.advance(step, perform_bank_action(chat_id, step.action, body, markup))
      end
      write_bank_binding(chat_id, base.merge(slot: step.slot.to_h))
      step
    end

    # Performs one engine action and reports what Telegram answered. The engine, not this method,
    # decides what follows a failure.
    def perform_bank_action(chat_id, action, body, markup)
      html = body.is_a?(HtmlList) ? { parse_mode: "HTML" } : {}
      case action.type
      when :send
        sent = @telegram.send_message(chat_id: chat_id, text: body, reply_markup: markup, **html)
        bank_outcome(:sent, sent.fetch("message_id"))
      when :edit
        @telegram.edit_message_text(chat_id: chat_id, message_id: action.message_id, text: body, reply_markup: markup, **html)
        bank_outcome(:edited)
      when :pin
        pinned = @telegram.pin_chat_message(chat_id: chat_id, message_id: action.message_id) == true
        bank_outcome(pinned ? :pinned : :pin_failed)
      when :remove
        remove_bank_message(chat_id, action.message_id)
      else
        raise ArgumentError, "unexpected bank panel action #{action.type}"
      end
    rescue TelegramAPI::Error => error
      @pace.heed(chat_id, error)
      bank_failure(action.type, error)
    end

    def bank_failure(action, error)
      case action
      when :send
        warn "Trading Lab main panel send failed (#{failure_name(error)})"
        # No answer from Telegram: the card may exist, so the engine must not send another blindly.
        bank_outcome(error.status ? :send_failed : :send_unknown)
      when :edit
        return bank_outcome(:edit_missing) if error.message.include?("message to edit not found") || error.chat_unavailable?

        warn "Paper bank message edit failed (#{failure_name(error)})"
        bank_outcome(:edit_failed)
      when :pin
        return bank_outcome(:pin_missing) if error.message.include?("message to pin not found")

        warn "Trading Lab main panel pin failed (#{error.class})"
        bank_outcome(:pin_failed)
      end
    end

    # Telegram can refuse deletion of older messages while still allowing their pin to be removed.
    def remove_bank_message(chat_id, message_id)
      @telegram.delete_message(chat_id: chat_id, message_id: message_id)
      bank_outcome(:removed)
    rescue TelegramAPI::Error => error
      return bank_outcome(:removed) if error.message.include?("message to delete not found")

      begin
        @telegram.unpin_chat_message(chat_id: chat_id, message_id: message_id)
        bank_outcome(:removed)
      rescue TelegramAPI::Error => unpin_error
        warn "Trading Lab previous panel cleanup failed (#{unpin_error.class})"
        bank_outcome(:remove_failed)
      end
    end

    # The class, and Telegram's status as a token the log summary counts (`http_429`). Never the message.
    def failure_name(error)
      status = [error, error.cause].grep(TelegramAPI::Error).first&.status
      [error.class, status && "http_#{status}"].compact.join(" ")
    end

    def bank_outcome(type, message_id = nil) = PrismBotCore::Outcome.new(type: type, message_id: message_id)

    # The stored slot; a binding written before the shared engine held one message ID and a pin flag.
    def bank_slot(binding)
      return PrismBotCore::Slot.new unless binding
      return PrismBotCore::Slot.new(**binding[:slot]) if binding[:slot]
      return PrismBotCore::Slot.new unless binding[:message_id]

      if binding[:pinned]
        PrismBotCore::Slot.new(current: binding[:message_id], fingerprint: binding[:digest])
      else
        PrismBotCore::Slot.new(candidate: binding[:message_id], fingerprint: binding[:digest])
      end
    end

    def replace_watch_panel(owner, chat_id, list:, locale: nil)
      with_watch_panel(owner, chat_id) do |panel|
        body, markup = yield
        message_id = if body.is_a?(HtmlList)
                       fresh = show_list_message(chat_id, nil, body, markup)
                       remove_old_panel(chat_id, panel)
                       fresh
                     else
                       @messages.replace(chat_id: chat_id, previous_id: panel&.fetch(:message_id), text: body, reply_markup: markup)
                     end
        { message_id: message_id, list: list, locale: locale, digest_day: @clock.call.utc.strftime("%Y-%m-%d") }
      end
    end

    # Like MessageLifecycle#replace: the new panel is already sent, so a panel that is gone or cannot be
    # deleted is logged and must not undo the state that points at the new one.
    def remove_old_panel(chat_id, panel)
      return unless panel&.fetch(:message_id, nil)

      @telegram.delete_message(chat_id: chat_id, message_id: panel.fetch(:message_id))
    rescue TelegramAPI::Error => error
      warn "Telegram message cleanup failed (#{error.class})"
    end

    # Trading Lab owns subscriptions. This store holds only the chat's current watch panel.
    def with_watch_panel(owner, chat_id)
      @list_locks[chat_id.hash % @list_locks.length].synchronize do
        if @list_state_dir
          store = PStore.new(File.join(@list_state_dir, "#{Integer(chat_id)}.pstore"))
          store.transaction do
            panel = store[owner]
            panel = { message_id: panel, list: true } if panel.is_a?(Integer)
            store[owner] = yield panel
          end
        else
          key = [owner, chat_id]
          @list_messages[key] = yield @list_messages[key]
        end
      end
    end

    # One chat's bank panel is changed by one flow at a time.
    def with_bank_lock(chat_id, &block)
      @list_locks[chat_id.hash % @list_locks.length].synchronize(&block)
    end

    def read_bank_binding(chat_id)
      return @bank_messages[chat_id] unless @list_state_dir

      store = bank_store(chat_id)
      store.transaction(true) { store[:binding] }
    end

    def write_bank_binding(chat_id, binding)
      return @bank_messages[chat_id] = binding unless @list_state_dir

      store = bank_store(chat_id)
      store.transaction { store[:binding] = binding }
    end

    def bank_store(chat_id) = PStore.new(File.join(@list_state_dir, "bank-#{Integer(chat_id)}.pstore"))

    def bank_keyboard(locale, body)
      rows = [[{ text: text(locale, :budget_subscriptions), callback_data: "wl" },
               { text: text(locale, :bank_positions_label), callback_data: "bank:positions" }],
              [{ text: text(locale, :bank_traders), callback_data: "bank:traders" },
               { text: text(locale, :bank_settings), callback_data: "bank:settings" }]]
      rows.unshift([QuantMessages.button(@web_app_url, locale, :title)]) if body.is_a?(HtmlList) && @web_app_url
      keyboard(rows)
    end

    def bank_report(locale)
      [text(locale, :bank_title)] + bank_lines(locale)
    end

    def bank_text(locale, user, report: bank_report(locale), experiment: experiment_lines(locale, user), refresh: false)
      snapshot = bank_budget(locale, user.fetch("id"), refresh: refresh)
      return unless snapshot

      budget, positions = snapshot
      lines = ["", budget]
      lines.concat(["", *positions]) unless positions.empty?
      return [*report, *lines].join("\n") if experiment.empty?

      title, *report = report.map { |line| CGI.escapeHTML(line) }
      HtmlList.new(["<b>#{title}</b>", *report, "", *experiment, *lines.map { |line| CGI.escapeHTML(line) }].join("\n"))
    end

    # The BTC paper experiment in two lines, for administrators like its screen in the Mini App.
    def experiment_lines(locale, user)
      return [] unless admin?(user)

      QuantMessages.bank(QuantReading.new(@lab.quant_board), locale)
    rescue TradingLabAPI::Error, KeyError, NoMethodError, TypeError, ArgumentError
      []
    end

    def bank_budget(locale, user_id, refresh:)
      snapshot = @lab.watch_budget_snapshot(owner: @lab.watch_owner_reference(user_id))
      amount = snapshot["budget"]
      budget = amount ? format(text(locale, :budget_current), budget: amount) : text(locale, :budget_none)
      positions = snapshot["active_positions"]
      return [budget, [text(locale, :budget_exposure_unavailable)]] unless positions.is_a?(Array) && positions.all? { |item| budget_position?(item) }
      return [budget, []] if positions.empty?

      [budget, bank_positions(locale, positions, amount)]
    rescue TradingLabAPI::Error
      refresh ? nil : [text(locale, :budget_unavailable), []]
    end

    def budget_position?(item)
      item.is_a?(Hash) && BUDGET_INSTRUMENT.match?(item["instrument"].to_s) &&
        %w[LONG SHORT].include?(item["side"].to_s.upcase) &&
        BUDGET_DECIMAL.match?(item["margin"].to_s) && BUDGET_DECIMAL.match?(item["planned_loss"].to_s)
    end

    def bank_positions(locale, positions, amount)
      lines = [text(locale, :budget_active)]
      used = positions.sum { |item| BigDecimal(item.fetch("margin").to_s) }
      if BUDGET_DECIMAL.match?(amount.to_s)
        free = BigDecimal(amount.to_s) - used
        lines << format(text(locale, :budget_exposure), used: plain(used.to_s("F"), places: 2),
                        free: plain((free.negative? ? "0" : free.to_s("F")), places: 2))
        lines << format(text(locale, :budget_exposure_over), over: plain((-free).to_s("F"), places: 2)) if free.negative?
      end
      positions.first(BUDGET_POSITION_ROWS).each do |item|
        lines << format(text(locale, :budget_position), instrument: item.fetch("instrument"), side: item.fetch("side").upcase,
                        margin: plain(item.fetch("margin"), places: 2), loss: plain(item.fetch("planned_loss"), places: 2))
      end
      remaining = positions.size - BUDGET_POSITION_ROWS
      lines << format(text(locale, :budget_more), count: remaining) if remaining.positive?
      lines
    end

    def refresh_list_panel(owner, chat_id, panel, locale)
      body, markup = list_view(locale, subscriptions(owner))
      message_id = show_list_message(chat_id, panel.fetch(:message_id), body, markup)
      panel.merge(message_id: message_id, mode: "list", page: nil, after: nil, hidden_view: false, locale: locale)
    rescue TradingLabAPI::Error, TelegramAPI::Error => error
      # Preserve the last visible screen and binding if the redraw fails.
      warn "Watch list message refresh failed (#{error.class})"
      panel
    end

    def show_list_message(chat_id, message_id, body, markup)
      if body.is_a?(HtmlList)
        begin
          if message_id && @telegram.edit_message_text(chat_id: chat_id, message_id: message_id, text: body, reply_markup: markup,
                                                       parse_mode: "HTML", link_preview_options: NO_LINK_PREVIEW) != false
            return message_id
          end
        rescue TelegramAPI::Error => error
          raise unless error.message.include?("message to edit not found")
        end
        return @telegram.send_tracked_message(chat_id: chat_id, text: body, reply_markup: markup, parse_mode: "HTML",
                                              link_preview_options: NO_LINK_PREVIEW).fetch("message_id")
      end
      if message_id && @messages.edit(chat_id: chat_id, message_id: message_id, text: body,
                                      reply_markup: markup || { inline_keyboard: [] })
        return message_id
      end

      @messages.replace(chat_id: chat_id, previous_id: nil, text: body, reply_markup: markup)
    end

    def handle_list_action(callback, action, unique_code, locale, owner)
      case action
      when "d"
        label = label_for(owner, unique_code)
        @lab.watch_unsubscribe(owner: owner, unique_code: unique_code)
        edit(callback, *list_view(locale, subscriptions(owner), removed: [unique_code, label]))
        answer_subscription(callback, text(locale, :done_unsubscribed))
      when "f", "r", "m"
        current = subscriptions(owner)
        notice = nil
        if action == "m"
          @lab.hide_recommendation(owner: owner, unique_code: unique_code, label: remembered_label(unique_code))
          notice = :candidate_hidden
        elsif action == "r"
          if current.assoc(unique_code)
            notice = :done_subscribed
          elsif current.size >= SUBSCRIPTION_LIMIT
            notice = :list_full
          else
            begin
              @lab.watch_subscribe(owner: owner, unique_code: unique_code, label: remembered_label(unique_code))
              notice = :done_subscribed
            rescue TradingLabAPI::JobError => error
              case error.code
              when "trader_unobservable"
                remember_unavailable_trader(unique_code)
                notice = :suggestion_unobservable
              when "subscription_limit"
                notice = :list_full
              else
                raise
              end
            end
            current = subscriptions(owner)
          end
        end
        edit(callback, *discovery_view(locale, current, notice, owner))
        answer_subscription(callback, notice && text(locale, notice))
      when "g"
        edit(callback, *hidden_candidates_view(locale, owner, page: unique_code.to_i))
        answer_subscription(callback, nil)
      when "j"
        @lab.restore_recommendation(owner: owner, unique_code: unique_code)
        begin
          edit(callback, *hidden_candidates_view(locale, owner, after: unique_code))
        rescue TradingLabAPI::Error
          # The restore is done; only the list could not be read again, so say both and offer a reread.
          body = [text(locale, :hidden_candidates), text(locale, :candidate_restored), text(locale, :retry_candidates)].join("\n")
          edit(callback, watch_list_body(locale, body),
               keyboard([[{ text: text(locale, :hidden_candidates), callback_data: "wg" }], [{ text: text(locale, :list_back), callback_data: "wb" }]]))
        end
        answer_subscription(callback, text(locale, :candidate_restored))
      when "b"
        edit(callback, *list_view(locale, subscriptions(owner)))
        answer_subscription(callback, nil)
      when "c"
        current = subscriptions(owner)
        if current.empty? || revision(current) != unique_code
          edit(callback, *list_view(locale, current, notice: :list_changed))
        else
          edit(callback, *confirm_view(locale, current))
        end
        answer_subscription(callback, nil)
      when "y"
        clear_all(callback, locale, owner, unique_code)
      end
    end

    # Codes this broker already follows, so the menu offers to unfollow them instead of following twice.
    # If the list cannot be read the error ends the command with "unavailable": a menu drawn without it
    # would offer Follow for traders already followed, and pressing it reads the same list again.
    def followed_codes(user)
      owner = @lab.watch_owner_reference(user.fetch("id"))
      @lab.watch_subscriptions(owner: owner).fetch("subscriptions").map { |item| item["unique_code"] }
    end

    # [[unique_code, label], ...] this owner follows.
    def subscriptions(owner)
      @lab.watch_subscriptions(owner: owner).fetch("subscriptions").map do |item|
        [item.fetch("unique_code"), item["label"].to_s.strip.empty? ? item.fetch("unique_code") : item["label"]]
      end
    end

    # Every watch-list screen (loading, list, error, confirmation) keeps the command header and its
    # instructions on top, so navigation never loses what the panel is for.
    def watch_list_body(locale, body)
      [text(locale, :list_command), text(locale, :list_instructions), body].join("\n\n")
    end

    # A trader's name as a link that opens this bot on that trader's card. The label is already HTML-escaped.
    def trader_link(code, escaped_label)
      return escaped_label unless @bot_username && TradingLabAPI::UNIQUE_CODE.match?(code.to_s)

      %(🔗 <a href="https://t.me/#{@bot_username}?start=watch_#{code}">#{escaped_label}</a>)
    end

    # Only this screen reads the leaderboard. Follow and hide both refresh the same message.
    def discovery_view(locale, followed, notice, owner)
      full = followed.size >= SUBSCRIPTION_LIMIT
      head = [format(text(locale, :list_title), count: followed.size, limit: SUBSCRIPTION_LIMIT)]
      head << text(locale, notice) if notice
      picks = []
      unless full
        begin
          hidden_codes = @lab.recommendation_hides(owner: owner).map { |row| row.fetch("unique_code") }
          picks = suggestions(followed, hidden_codes)
          head << text(locale, :no_candidates) if picks.empty?
        rescue TradingLabAPI::Error
          head << text(locale, :retry_candidates)
        end
      end
      head << text(locale, :list_full) if full && notice != :list_full
      rows = picks.map do |code, label, _|
        [button(label[0, 24], "wv", code), button(text(locale, :subscribe), "wr", code),
         button(text(locale, :hide_candidate), "wm", code)]
      end
      rows << [{ text: text(locale, :discover), callback_data: "wf" }] if picks.empty? && !full
      rows << [{ text: text(locale, :list_back), callback_data: "wb" }]
      activity = activities([], picks.map(&:first))
      [list_body(locale, head, [], picks, activity), keyboard(rows)]
    end

    # Sorted here so pages do not depend on the Lab's collation. After a restore (`after`), the page that
    # held the restored trader stays open: it now starts with, or contains, the next code.
    def hidden_candidates_view(locale, owner, page: 0, after: nil)
      hidden = @lab.recommendation_hides(owner: owner).sort_by { |entry| entry.fetch("unique_code") }
      pages = [(hidden.length.to_f / HIDDEN_CANDIDATES_PER_PAGE).ceil, 1].max
      page = (hidden.index { |entry| entry.fetch("unique_code") > after } || hidden.length - 1) / HIDDEN_CANDIDATES_PER_PAGE if after
      page = page.clamp(0, pages - 1)
      shown = hidden.slice(page * HIDDEN_CANDIDATES_PER_PAGE, HIDDEN_CANDIDATES_PER_PAGE) || []
      head = [text(locale, :hidden_candidates), text(locale, hidden.empty? ? :hidden_empty : :hidden_help)]
      head << "#{page + 1}/#{pages}" if pages > 1
      rows = shown.map do |entry|
        code = entry.fetch("unique_code")
        label = entry["label"].to_s.strip
        label = remembered_label(code) if label.empty?
        until_at = Time.parse(entry.fetch("hidden_until")).utc.strftime("%Y-%m-%d %H:%M")
        head << "#{label} · #{format(text(locale, :hidden_until), time: until_at)}"
        [button("#{text(locale, :restore_candidate)} · #{label[0, 24]}", "wj", code)]
      end
      pages_row = []
      pages_row << button("‹", "wg", page - 1) if page.positive?
      pages_row << button("›", "wg", page + 1) if page < pages - 1
      rows << pages_row unless pages_row.empty?
      rows << [{ text: text(locale, :list_back), callback_data: "wb" }]
      [watch_list_body(locale, head.join("\n")), keyboard(rows)]
    end

    def list_view(locale, followed, removed: nil, notice: nil)
      free = SUBSCRIPTION_LIMIT - followed.size
      head = [format(text(locale, :list_title), count: followed.size, limit: SUBSCRIPTION_LIMIT)]
      head << format(text(locale, :list_removed), label: removed.last) if removed
      head << text(locale, notice) if notice
      head << text(locale, free <= 0 ? :list_full : (followed.empty? ? :list_empty : :list_hint))
      head << (locale == "uk" ? "Рейтинг підписок: дохідність за 7 днів." : "Following ranked by 7-day return.") unless followed.empty?
      activity = activities(followed.map(&:first), [])
      # Best weekly return first; equal or unknown returns keep the subscription order.
      followed = followed.each_with_index.sort_by do |(code, _label), index|
        ratio = BigDecimal(activity.dig(code, "windows", "7d", "pnl_ratio").to_s, exception: false)
        ratio&.finite? ? [0, -ratio, index] : [1, 0, index]
      end.map(&:first)
      rows = []
      rows << [{ text: text(locale, :discover), callback_data: "wf" }] if free.positive?
      rows << [{ text: text(locale, :unsubscribe_all), callback_data: "wc:#{revision(followed)}" }] if followed.size > 1
      rows << [{ text: text(locale, :hidden_candidates), callback_data: "wg" }]
      rows << [{ text: text(locale, :bank_screening), callback_data: "bank:screening" }]
      [list_body(locale, head, followed, [], activity), keyboard(rows)]
    end

    def list_body(locale, head, followed, picks, activity)
      body = nil
      [2, 1, 0].each do |detail|
        body = watch_list_body(locale, list_text(locale, head, followed, picks, activity, detail))
        body = CGI.escapeHTML(body)
        followed.each_with_index do |(code, label), index|
          prefix = "#{index + 1}. "
          escaped = CGI.escapeHTML(label)
          body = body.sub(/^#{Regexp.escape(prefix + escaped)}/) { "#{prefix}#{trader_link(code, escaped)}" }
        end
        break if CGI.unescapeHTML(body.gsub(/<[^>]*>/, "")).length <= TEXT_LIMIT
      end
      HtmlList.new(body)
    end

    # One block per trader, numbered like his button. `detail` 2 shows everything, 1 drops the 7/30/90
    # day line, 0 drops the latest bet as well; the verdict stays.
    def list_text(locale, head, followed, picks, activity, detail)
      blocks = followed.each_with_index.map do |(code, label), index|
        lines = ["#{index + 1}. #{label}#{(record = record_text(locale, code)) ? " — #{record}" : ''}"]
        data = activity[code]
        lines << "   #{bet_line(locale, data)}" if detail >= 1 && data
        lines << "   #{win_rate_line(locale, data)}" if detail >= 1 && data && win_rate_line(locale, data)
        if detail >= 2 && data && data["windows"]&.any?
          lines << "   #{windows_line(locale, data)}"
        else
          lines << "   #{locale == "uk" ? "7 дн" : "7d"} #{percent(data&.dig("windows", "7d", "pnl_ratio"))}"
        end
        lines.join("\n")
      end
      offered = picks.each_with_index.map do |(code, label, ratio), index|
        results = activity[code]&.dig("recent_results")
        wins = results && results["win_rate"] ? format(text(locale, :suggestion_wins), rate: percent(results["win_rate"], signed: false)) : ""
        suggestion = format(text(locale, :suggestion_line), quarter: percent(ratio), bet: bet_text(locale, activity[code]&.dig("last_position")))
        suggestion = suggestion.sub(" · ", "#{wins} · ") unless wins.empty?
        "#{followed.size + index + 1}. #{label}\n   #{detail >= 1 ? suggestion : percent(ratio)}"
      end
      [*head, *("" unless blocks.empty?), *blocks.flat_map { |block| [block] }, *("" unless offered.empty?),
       *(text(locale, :list_divider) unless offered.empty?), *offered].join("\n")
    end

    # The share of the trader's newest closed positions that ended in profit; nil without any closed one.
    def win_rate_line(locale, data)
      results = data["recent_results"]
      return nil unless results && results["win_rate"] && results["closed"].to_i.positive?

      format(text(locale, :win_rate), rate: percent(results["win_rate"], signed: false), wins: results["wins"].to_i, closed: results["closed"].to_i)
    end

    def bet_line(locale, data)
      position = data["last_position"]
      return text(locale, :last_bet_none) unless position

      format(text(locale, :last_bet), bet: bet_text(locale, position, full: true))
    end

    # "BTC-USDT-SWAP LONG · 2 d ago · +1.74 USDT" in full, "2 d ago (+1.74 USDT)" in short; an open position
    # is shown with its running result, which is not final.
    def bet_text(locale, position, full: false)
      return "—" unless position

      result = "#{signed(position['pnl_usdt'])} USDT"
      result = format(text(locale, :bet_open), result: result) if position["status"] == "open"
      ago = ago_text(locale, position["opened_at"])
      full ? "#{position['instrument']} #{position['side'].to_s.upcase} · #{ago} · #{result}" : "#{ago} (#{result})"
    end

    def windows_line(locale, data)
      windows = data["windows"]
      format(text(locale, :windows_line), week: percent(windows.dig("7d", "pnl_ratio")), month: percent(windows.dig("30d", "pnl_ratio")),
                                          quarter: percent(windows.dig("90d", "pnl_ratio")))
    end

    def ago_text(locale, iso)
      seconds = (@clock.call - Time.iso8601(iso)).to_i
      return text(locale, :ago_now) if seconds < 60
      return format(text(locale, :ago_minutes), n: seconds / 60) if seconds < 3600
      return format(text(locale, :ago_hours), n: seconds / 3600) if seconds < 86_400

      format(text(locale, :ago_days), n: seconds / 86_400)
    rescue ArgumentError, TypeError
      "—"
    end

    # A signed USDT amount: "+1.74", "−0.5".
    def signed(value)
      return "—" unless value.to_s.match?(/\A-?\d+(\.\d+)?\z/)

      number = BigDecimal(value.to_s).round(2)
      body = number.abs.to_s("F").sub(/\.0\z/, "")
      number.negative? ? "−#{body}" : (number.zero? ? "0" : "+#{body}")
    end

    # Activity of the followed (7/30/90 days and the latest bet) and of the offered (the latest bet only),
    # read a few at a time and for a bounded while. A trader whose activity is not in time is shown without it.
    def activities(followed_codes, offered_codes)
      wanted = followed_codes.map { |code| [code, true] } + offered_codes.map { |code| [code, false] }
      results = {}
      lock = Mutex.new
      queue = Queue.new
      wanted.each { |item| queue << item }
      workers = Array.new([ACTIVITY_THREADS, wanted.size].min) do
        Thread.new do
          # A reading that fails for any reason leaves its trader without the extra lines; it must never
          # take the whole list down (Thread#join would re-raise the failure in the command).
          Thread.current.report_on_exception = false
          loop do
            code, windows = queue.pop(true)
            begin
              data = @lab.trader_activity(code, windows: windows)
              lock.synchronize { results[code] = data }
            rescue StandardError => error
              warn "Trader activity read failed (#{error.class})"
            end
          rescue ThreadError
            break
          end
        end
      end
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + ACTIVITY_BUDGET_SECONDS
      workers.each { |worker| worker.join([deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC), 0].max) } # failures are caught in the worker
      workers.each(&:kill)
      lock.synchronize { results.dup }
    end

    def remember_unavailable_trader(code)
      @unavailable_traders_lock.synchronize do
        @unavailable_traders.delete(code)
        @unavailable_traders.shift if @unavailable_traders.size >= MAX_UNAVAILABLE_TRADERS
        @unavailable_traders[code] = @clock.call + UNAVAILABLE_TRADER_TTL_SECONDS
      end
    end

    def suggestions(followed, hidden_codes)
      unavailable = @unavailable_traders_lock.synchronize do
        now = @clock.call
        @unavailable_traders.delete_if { |_code, until_time| until_time <= now }
        @unavailable_traders.keys
      end
      skip = followed.map(&:first) + unavailable + hidden_codes
      picks = []
      (1..LEADER_PAGES).each do |page|
        break if picks.size >= SUGGESTIONS

        @lab.leaders(options: { limit: LEADER_PAGE, page: page }).fetch("traders").each do |trader|
          code = trader["unique_code"]
          next unless TradingLabAPI::UNIQUE_CODE.match?(code.to_s) && !skip.include?(code)

          label = trader["nickname"].to_s.strip[0, 64]
          label = code if label.empty?
          remember(code, label)
          picks << [code, label, trader["pnl_ratio_90d"]]
          skip << code
          break if picks.size >= SUGGESTIONS
        end
      end
      picks
    rescue TradingLabAPI::Error
      raise if picks.empty?

      picks
    end

    # Names the list a bulk action was drawn from, so an older message cannot act on a newer list.
    def revision(followed)
      Digest::SHA256.hexdigest(followed.map(&:first).sort.join(","))[0, 16]
    end

    def confirm_view(locale, followed)
      lines = [format(text(locale, :confirm_all), count: followed.size)] + followed.map { |_code, label| "• #{label}" }
      rows = [[{ text: text(locale, :confirm_yes), callback_data: "wy:#{revision(followed)}" }],
              [{ text: text(locale, :confirm_no), callback_data: "wb" }]]
      [watch_list_body(locale, lines.join("\n")), keyboard(rows)]
    end

    # Trading Lab removes one subscription per call, so a failure part-way leaves some removed. What
    # is left is always read again and shown, and a list that cannot be read is said to be unknown.
    def clear_all(callback, locale, owner, expected_revision)
      current = subscriptions(owner)
      unless revision(current) == expected_revision
        edit(callback, *list_view(locale, current, notice: :list_changed))
        return answer(callback, nil)
      end

      failed = false
      begin
        current.each { |code, _label| @lab.watch_unsubscribe(owner: owner, unique_code: code) }
      rescue TradingLabAPI::Error
        failed = true
      end
      begin
        remaining = subscriptions(owner)
      rescue TradingLabAPI::Error
        edit(callback, text(locale, :list_cleared_unknown), nil)
        return answer(callback, text(locale, :unavailable))
      end
      if remaining.empty?
        edit(callback, *list_view(locale, remaining, notice: :list_cleared))
      else
        edit(callback, *list_view(locale, remaining, notice: failed ? :list_partial : nil))
      end
      answer(callback, text(locale, failed ? :unavailable : :done_unsubscribed))
    end

    def broker?(user)
      attributes = user&.fetch("attributes", {}) || {}
      attributes["status"] == "active" && ROLES.include?(attributes["role"])
    end

    def admin?(user) = broker?(user) && user.dig("attributes", "role") == "admin"

    def result_text(locale, title, hint, label, unique_code)
      lines = [labelled(text(locale, title), label), ""]
      record = record_text(locale, unique_code)
      lines << format(text(locale, :record), verdict: record) if record
      lines += rating_lines(locale, unique_code)
      lines += ["", labelled(text(locale, hint), label), text(locale, :not_advice)]
      lines.join("\n")
    end

    # Not every phrase names the trader; formatting one that does not would warn.
    # The reasons a plan is blocked name their own numbers (the lab's limits), so the text never repeats them.
    def blocked_why(locale, plan)
      format(text(locale, :"why_#{plan['reason']}"), leverage: plain(plan["leverage"]), max: plan["max_leverage"],
                                                      measured: plan["trades_measured"], min: plan["min_trades"])
    end

    def labelled(template, label)
      template.include?("%<label>s") ? format(template, label: label) : template
    end

    def bank_lines(locale)
      bank = @lab.paper_bank
      rules = bank.fetch("rules")
      equity = BigDecimal(bank.fetch("equity").to_s)
      start = BigDecimal(rules.fetch("starting_cash").to_s)
      closed = bank.fetch("trades_closed").to_i
      open = bank.fetch("open_positions").size
      lines = [
        format(text(locale, :bank_equity), equity: plain(bank["equity"], places: 2), return: percent(bank["return"])),
        format(text(locale, :bank_result), pnl: signed_plain((equity - start).to_s("F"))),
        format(text(locale, :bank_closed), count: closed, pnl: signed_plain(bank["realized_pnl"])),
        format(text(locale, :bank_open), count: open, pnl: signed_plain(bank["unrealized_pnl"])),
        format(text(locale, :bank_start), date: bank.fetch("started_at").to_s[0, 10], cash: plain(rules["starting_cash"], places: 2),
                                          share: percent(rules["stake_share"], signed: false))
      ]
      lines << text(locale, :bank_empty) if closed.zero? && open.zero?
      filter = bank["entry_filter"]
      if filter.is_a?(Hash) && filter["skipped"].is_a?(Hash) && filter["max_adverse_bps"].is_a?(Integer) &&
         filter["equity_delta"].to_s.match?(/\A-?\d+(?:\.\d+)?\z/) && filter["trades_closed"].is_a?(Integer)
        threshold = percent((BigDecimal(filter["max_adverse_bps"].to_s) / 10_000).to_s("F"), signed: false)
        delta = signed_plain(filter["equity_delta"])
        skipped = filter["skipped"].fetch("adverse_entry", 0).to_i
        missing = filter["skipped"].fetch("no_leader_entry", 0).to_i
        lines << ""
        if locale == "uk"
          lines << "Тест: не входити гірше за трейдера більш ніж на #{threshold}"
          lines << "Різниця капіталу: #{delta} USDT · закрито: #{filter['trades_closed']}"
          lines << "Пропущено через ціну: #{skipped} · без ціни трейдера: #{missing}"
        else
          lines << "Test: skip entries worse than the trader’s by over #{threshold}"
          lines << "Equity difference: #{delta} USDT · closed: #{filter['trades_closed']}"
          lines << "Skipped on price: #{skipped} · missing trader price: #{missing}"
        end
      end
      lines
    rescue TradingLabAPI::Error, KeyError, NoMethodError, TypeError
      [text(locale, :bank_missing)]
    end

    def screen_lines(locale)
      screening = @lab.screening(limit: 10)
      return [text(locale, :screen_missing)] unless screening

      chosen = screening.fetch("results").select { |item| item["passed"] }
      [format(text(locale, :screen_title), date: screening.fetch("finished_at").to_s[0, 10], passed: screening["passed"],
                                          candidates: screening["candidates"])] +
        chosen.map do |item|
          metrics = item.fetch("metrics")
          name = item["nickname"].to_s.strip.empty? ? item["unique_code"] : item["nickname"].to_s.strip[0, 32]
          screen_row(locale, item["rank"], name, metrics)
        end
    rescue TradingLabAPI::Error, KeyError, NoMethodError, TypeError
      [text(locale, :screen_missing)]
    end

    # A number of trades with the noun in its form for that number: "1 угода", "3 угоди", "5 угод", "21 угода"
    # ("1 угоду" after "за"); "1 trade", "2 trades".
    UK_TRADES = { nominative: %w[угода угоди угод], accusative: %w[угоду угоди угод] }.freeze

    def trades_text(locale, count, accusative: false)
      number = Integer(count.to_s, 10)
      return "#{number} #{number == 1 ? 'trade' : 'trades'}" unless locale == "uk"

      one, few, many = UK_TRADES.fetch(accusative ? :accusative : :nominative)
      form = if (11..14).cover?(number % 100) then many
             elsif number % 10 == 1 then one
             elsif (2..4).cover?(number % 10) then few
             else many
             end
      "#{number} #{form}"
    end

    # What a follower would have made of a trader the screener chose. Trading Lab divides each window in
    # time: the earlier part chose him and ranked him, the later part only confirmed him. The row shows
    # those two parts, not the whole window that mixes the part that was used to choose with the one
    # that only confirmed. A screening made before the parts were kept has the whole window only.
    def screen_row(locale, rank, name, metrics)
      earlier = metrics["selection"]
      later = metrics["holdout"]
      return format(text(locale, :screen_row), rank: rank, name: name, return: percent(metrics["follower_return"]),
                                               drawdown: percent(metrics["max_drawdown"], signed: false), trades: trades_text(locale, metrics["copied"])) unless earlier && later

      format(text(locale, :screen_row_split), rank: rank, name: name, return: percent(earlier["follower_return"]),
                                              drawdown: percent(earlier["max_drawdown"], signed: false), trades: trades_text(locale, earlier["copied"]),
                                              later: percent(later["follower_return"]), later_trades: trades_text(locale, later["copied"]))
    end

    # "12.5" -> "+12.5", "-3" -> "−3": a money amount that keeps its sign.
    def signed_plain(value)
      amount = plain(value, places: 2)
      return amount if amount == "—"

      amount.start_with?("-") ? "−#{amount.delete_prefix('-')}" : (BigDecimal(amount).zero? ? "0" : "+#{amount}")
    end

    # The trader's record for a follower, in one phrase: the verdict and, once there is enough data, the
    # numbers it rests on. Nothing when Trading Lab cannot say, so a missing record never breaks a screen.
    def record_text(locale, unique_code)
      card = scorecard(unique_code)
      verdict = card.fetch("verdict")
      return nil unless VERDICTS.include?(verdict)

      count = card.fetch("trades_measured")
      head = format(text(locale, :"verdict_#{verdict}"), count: count, needed: card.dig("method", "min_trades"))
      follower = card.fetch("follower")
      return head if verdict == "insufficient_data" || follower["hit_rate_lower_bound"].nil? || follower["average_return"].nil?

      numbers = format(text(locale, :record_numbers), trades: trades_text(locale, count), bound: percent(follower["hit_rate_lower_bound"], signed: false),
                                                      avg: percent(follower["average_return"]))
      "#{head} · #{numbers}"
    rescue TradingLabAPI::Error, ArgumentError, KeyError
      nil
    end

    def scorecard(unique_code)
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      cached = @records_lock.synchronize { @records[unique_code] }
      return cached.last if cached && now - cached.first < RECORD_TTL_SECONDS

      card = @lab.trader_scorecard(unique_code)
      @records_lock.synchronize do
        @records.shift while @records.size >= MAX_LABELS && !@records.key?(unique_code)
        @records[unique_code] = [now, card]
      end
      card
    end

    def rating_lines(locale, unique_code)
      summary = @lab.trader_summary(unique_code)
      total = summary["profit_days_90d"].to_i + summary["loss_days_90d"].to_i
      [
        format(text(locale, :rating), ninety: percent(summary["pnl_ratio_90d"]), pnl: plain(summary["pnl_90d"], places: 2)),
        format(text(locale, :rating_days), profit: summary["profit_days_90d"] || "—", total: total.positive? ? total : "—",
                                           win: percent(summary["win_ratio_90d"], signed: false), day: percent(summary["pnl_ratio_change_1d"]))
      ]
    rescue TradingLabAPI::Error, KeyError
      [text(locale, :rating_unavailable)]
    end

    def following_keyboard(locale, code)
      rows = [[button(text(locale, :unsubscribe), "wu", code)],
              [button(locale == "uk" ? "⏱ Симулювати" : "⏱ Simulate", "rp:pick", code)]]
      rows << [{ text: "🔗 #{text(locale, :open_app)}", web_app: { url: @web_app_url } }] if @web_app_url
      keyboard(rows)
    end

    def follow_keyboard(locale, code)
      keyboard([[button(text(locale, :subscribe), "ws", code)]])
    end

    # A trader card for someone not followed offers both choices: follow, or hide from recommendations
    # (Restore once hidden).
    def card_follow_keyboard(locale, code, hidden)
      second = hidden ? button(text(locale, :restore_candidate), "wo", code) : button(text(locale, :hide_candidate), "wx", code)
      keyboard([[button(text(locale, :subscribe), "ws", code), second]])
    end

    def keyboard(rows)
      { inline_keyboard: rows }
    end

    def button(label, prefix, code)
      { text: label, callback_data: "#{prefix}:#{code}" }
    end

    # A tracked position can close as soon as the Lab snapshot confirms it.
    # The relay gets first chance for legacy cards without a watch or accepted plan.
    RELAY_GRACE_SECONDS = 20 * 60

    # `turn` says whether live numbers may be edited in now; a person's own press never waits.
    def refresh_card(chat_id, ref, card, turn: -> { true })
      status = @lab.opening_status(owner: card.fetch(:owner), id: ref)
      return unless status

      locale = card.fetch(:locale, "uk")
      if status["status"] == "closed"
        closed_at = status["exchange_closed_at"] && Time.parse(status["exchange_closed_at"])
        return close_living_card(chat_id, ref) if card[:copying] || card[:observing] || card[:state] == "closing" ||
                                                  (closed_at && @clock.call - closed_at > RELAY_GRACE_SECONDS)

        return
      end
      @cards.with_card_lock(chat_id, ref) do
        # The read above may have started before a confirmed close was shown.
        # Recheck within the same lock that serializes the Telegram edit.
        current = @cards.find(chat_id: chat_id, ref: ref)
        next unless current && current[:state] == "following"

        body = if current[:decision] == "cancelled"
                 cancelled_paper_text(locale, status)
               else
                 following_text(locale, status.fetch("instrument"), current[:observing] ? nil : status["plan"], status)
               end
        render_following_card(chat_id, ref, current, body, turn: turn)
        update_btc(chat_id, ref, current, status) if current[:btc_preview] && turn.call
        announce_timeline(chat_id, ref, @cards.find(chat_id: chat_id, ref: ref) || current, status)
      rescue TelegramAPI::Error => error
        raise unless mark_card_unavailable(chat_id, ref, error)
      end
    end

    # An opening nobody acted on yet stays the same message: the newest state on top, the timeline newest
    # first, the opening as delivered below, its buttons unchanged. Its close belongs to the relay, which
    # replaces the whole card; a close the relay never brings stops the refreshing after its grace.
    def refresh_offered_card(chat_id, ref, card, turn: -> { true })
      return unless card[:owner] && card[:opening_text] && card[:live] != false

      status = @lab.opening_status(owner: card.fetch(:owner), id: ref)
      return unless status

      if status["status"] == "closed"
        closed_at = status["exchange_closed_at"] && Time.parse(status["exchange_closed_at"])
        @cards.annotate(chat_id, ref, live: false) if closed_at.nil? || @clock.call - closed_at > RELAY_GRACE_SECONDS
        return
      end
      @cards.with_card_lock(chat_id, ref) do
        current = @cards.find(chat_id: chat_id, ref: ref)
        next unless current && current[:state] == "offered" && !current[:replacing]

        locale = current[:locale] || @cards.locale_of(chat_id) || PositionCardLabels::DEFAULT
        update_btc(chat_id, ref, current, status) if current[:btc_preview] && turn.call
        body = offered_text(locale, status, current.fetch(:opening_text))
        digest = Digest::SHA256.hexdigest(body)
        next if digest == current[:digest] || !turn.call

        preview = current[:opening_preview]
        buttons = PositionCardLabels.opening_keyboard(locale, ref)
        buttons = OkxDemo.opening_keyboard(buttons, chat_id, ref) if defined?(OkxDemo)
        begin
          @telegram.edit_message_text(chat_id: chat_id, message_id: current.fetch(:message_id), text: body,
                                      reply_markup: buttons,
                                      **(preview ? { link_preview_options: preview } : {}))
        rescue TelegramAPI::Error => error
          raise unless error.message.match?(/message is not modified/i)
        end
        @cards.annotate(chat_id, ref, digest: digest)
      rescue TelegramAPI::Error => error
        raise unless mark_card_unavailable(chat_id, ref, error)
      end
    end

    def offered_text(locale, status, opening)
      live = live_lines(locale, status)
      position_card_text(locale, status, header: live&.join("\n"), footer: opening)
    end

    def render_following_card(chat_id, ref, card, body, turn: -> { true })
      message_id = card.fetch(:message_id)
      digest = Digest::SHA256.hexdigest(body)
      if digest != card[:digest] && turn.call
        markup = paper_cancel_markup(card.fetch(:locale, "uk"), ref) if card[:decision] == "accepted"
        if card[:observing]
          markup = keyboard([[button(text(card.fetch(:locale), :unsubscribe), "o:unwatch", ref)]])
        end
        edit_message(chat_id, message_id, body, markup)
        @cards.annotate(chat_id, ref, digest: digest)
      end
      pin_position_card(chat_id, ref, card)
    rescue TelegramAPI::Error => error
      raise unless mark_card_unavailable(chat_id, ref, error)
    end

    def pin_position_card(chat_id, ref, card)
      return unless card[:pin_pending]

      @telegram.pin_chat_message(chat_id: chat_id, message_id: card.fetch(:message_id))
      @cards.annotate(chat_id, ref, pin_pending: false)
    end

    # The close is already on the card; a pin Telegram refuses must not hold back the exit reminder.
    def pin_closed_card(chat_id, ref, card)
      pin_position_card(chat_id, ref, card)
    rescue TelegramAPI::Error => error
      warn "Closed position card pin failed (#{error.class})"
    end

    # Call while holding the card lock. An absent message can be replaced by a
    # confirmed close; a blocked/missing chat must never fall back to a send.
    def mark_card_unavailable(chat_id, ref, error)
      delivery = if error.chat_unavailable?
                   :undeliverable
                 elsif error.message.include?("message to edit not found") || error.message.include?("message to pin not found")
                   :missing
                 end
      return unless delivery

      @cards.advance(chat_id, ref, from: %w[offered following closing closed], to: "unavailable", delivery: delivery)
      delivery
    end

    # Edit the existing message before advancing. If the edit fails, the next attempt
    # retries that same message. Only a successful edit can trigger the short reply.
    def show_close(chat_id, ref, card, status, locale)
      words = card_words(status)
      message_id = card.fetch(:message_id)
      lasted = lasted_line(locale, status)
      help = legend_keyboard(locale, keys: %w[pnl fees])
      if card[:copying]
        report = result_line(locale, status)
        header = [format(text(locale, :card_closed), **words), report, lasted].compact.join("\n")
        body = position_card_text(locale, status, header: header)
        keyboard = { inline_keyboard: [[{ text: text(locale, :card_closed_button), callback_data: "k:#{ref}" }], *Array(help&.dig(:inline_keyboard))] }
        edit_message(chat_id, message_id, body, keyboard)
        pin_closed_card(chat_id, ref, card)
        notify_card_close(chat_id, ref, card, status, locale, words, report)
        summary = [format(text(locale, :card_done), **words), report].compact.join("\n")
        @cards.advance(chat_id, ref, from: "closing", to: "closed", summary: summary)
      else
        unpin_observation(chat_id, message_id) if card[:observing]
        header = [format(text(locale, :card_observed), **words), lasted].compact.join("\n")
        body = position_card_text(locale, status, header: header)
        edit_message(chat_id, message_id, body, help)
        notify_card_close(chat_id, ref, card, status, locale, words)
        @cards.advance(chat_id, ref, from: "closing", to: "done")
      end
      true
    end

    def notify_card_close(chat_id, ref, card, status, locale, words, report = nil)
      announce_timeline(chat_id, ref, card, status)
      closed = Array(status["timeline"]).reverse.find { |entry| entry["kind"] == "closed" }
      notice = if card[:copying]
                 reminder = format(text(locale, :card_exit_reminder), **words)
                 reminder += " #{format(text(locale, :card_exit_price), **words)}" if words[:exit] != "—"
                 [reminder, report].join("\n")
               elsif closed
                 "#{words[:side]} #{words[:asset]} · #{timeline_line(locale, status, closed)}"
               else
                 format(text(locale, :card_close_notice), **words)
               end
      PositionCloseNotice.deliver(cards: @cards, telegram: @telegram, chat_id: chat_id, ref: ref, text: notice)
    end

    def actionable_plan?(plan)
      plan.is_a?(Hash) && %w[go reduced].include?(plan["verdict"])
    end

    # The card of a copy: what is copied, the plan's figures, and where the trader's position stands.
    def following_text(locale, instrument, plan, status)
      side = (status["side"] || plan&.fetch("side", nil)).to_s.upcase
      asset = instrument.to_s.delete_suffix("-USDT-SWAP")
      lines = if plan.is_a?(Hash) && %w[go reduced].include?(plan["verdict"])
                [format(text(locale, :card_following), side: side, asset: asset, leverage: plan.fetch("leverage").sub(/\.0\z/, "")),
                 format(text(locale, :card_plan), margin: plan.fetch("margin"), stop: plan.fetch("stop"), loss: plan.fetch("planned_loss"))]
              else
                [format(text(locale, :card_watching), side: side, asset: asset), *plan_lines(locale, plan, instrument)]
              end
      live = live_lines(locale, status)
      if live
        lines.concat(live)
      else
        mark = status["mark_price"]
        entry = status["open_price"]
        if mark && entry
          at = status["last_seen_at"] ? Time.parse(status["last_seen_at"]).utc.strftime("%H:%M") : "—"
          lines << format(text(locale, :card_trader), mark: plain(mark), entry: plain(entry), move: percent(signed_move(status, mark)), at: at)
        end
      end
      position_card_text(locale, status, header: lines.join("\n"))
    end

    # The newest part of a living card: the contract's public ticker now, its move from the trader's entry and
    # from the price at the signal, and when OKX last updated it. Nil when the lab gave no usable ticker.
    def live_lines(locale, status)
      quote = status["quote"]
      price = quote.is_a?(Hash) && quote["status"] == "fresh" ? quote["last"] : nil
      entry = status["open_price"]
      return unless price

      lines = [format(text(locale, :card_live), price: plain(price))]
      moves = []
      moves << format(text(locale, :card_live_entry), move: percent(signed_move(status, price))) if entry
      signal = signal_price(status)
      moves << format(text(locale, :card_live_signal), move: percent(signed_move(status, price, from: signal))) if signal
      lines << format(text(locale, :card_live_move), moves: moves.join(" · ")) unless moves.empty?
      stamp = quote["exchange_updated_at"] || quote["fetched_at"]
      lines << format(text(locale, :card_live_at), at: stamp ? Time.parse(stamp).utc.strftime("%H:%M:%S") : "—")
    end

    def signal_price(status)
      Array(status["timeline"]).find { |entry| entry["kind"] == "opened" }&.fetch("signal_price", nil)
    end

    # Keep the newest events first and the original opening at the bottom. When space runs out, omit
    # middle rows and retain the opening summary below the timeline as far as it fits.
    def position_card_text(locale, status, header:, footer: nil)
      limit = TelegramAPI::MAX_TEXT_CHARS
      rows = Array(status["timeline"]).reverse.map { |entry| timeline_line(locale, status, entry) }
      return [header, footer].compact.join("\n\n")[0, limit] if rows.empty?

      title = text(locale, :card_timeline)
      body = [header, [title, *rows].join("\n"), footer].compact.join("\n\n")
      return body if body.length <= limit

      anchors = rows.size > 2 ? [rows.first, "…", rows.last] : rows
      minimum = [title, *anchors].join("\n")
      if footer
        space = limit - [header, minimum, ""].compact.join("\n\n").length
        footer = if space <= 0
                   nil
                 elsif footer.length > space
                   "#{footer[0, space - 1]}…"
                 else
                   footer
                 end
      end

      space = limit - [header, minimum, footer].compact.join("\n\n").length
      recent = rows[1...-1].take_while { |row| (space -= row.length + 1) >= 0 }
      anchors.insert(1, *recent) unless recent.empty?
      [header, [title, *anchors].join("\n"), footer].compact.join("\n\n")
    end

    def timeline_line(locale, status, entry)
      "#{Time.parse(entry.fetch('at')).utc.strftime('%H:%M')} · #{event_text(locale, status, entry)}"
    end

    def event_text(locale, status, entry)
      case entry.fetch("kind")
      when "opened"
        price = status["open_price"]
        words = price ? format(text(locale, :event_opened), entry: plain(price)) : text(locale, :event_opened_no_price)
        signal = entry["signal_price"]
        return words unless signal

        delay = signal_delay_words(locale, entry)
        label = delay ? :event_opened_signal_delay : :event_opened_signal
        "#{words}\n#{format(text(locale, label), signal: plain(signal), delay: delay)}"
      when "updated" then format(text(locale, :event_updated), before: plain(entry["previous_size"]), after: plain(entry["size"]))
      when "revealed" then text(locale, :event_revealed)
      when "disappeared" then text(locale, :event_disappeared)
      when "closed" then format(text(locale, :event_closed), exit: plain(entry["close_price"] || status["close_price"]))
      else entry.fetch("kind")
      end
    end

    def signal_delay_words(locale, entry)
      return unless entry["observed_at"].is_a?(String)

      seconds = (Time.iso8601(entry["observed_at"]) - Time.iso8601(entry.fetch("at"))).to_i
      return if seconds.negative?

      hours, rest = seconds.divmod(3600)
      minutes, secs = rest.divmod(60)
      h, m, s = locale == "en" ? %w[h min s] : %w[год хв с]
      [hours.positive? ? "#{hours} #{h}" : nil, minutes.positive? ? "#{minutes} #{m}" : nil,
       (secs.positive? || seconds.zero?) ? "#{secs} #{s}" : nil].compact.join(" ")
    rescue ArgumentError
      nil
    end

    # Each status the card has not told yet goes out once as a reply to the card. A card that never counted its
    # timeline (one followed before this existed, or just followed) counts it now and repeats nothing old.
    def announce_timeline(chat_id, ref, card, status)
      timeline = Array(status["timeline"])
      return if timeline.empty?

      seen = card[:timeline_seen]
      return @cards.annotate(chat_id, ref, timeline_seen: timeline.size) if seen.nil?

      locale = card.fetch(:locale, "uk")
      head = "#{status.fetch('side').upcase} #{status.fetch('instrument').delete_suffix('-USDT-SWAP')}"
      timeline.drop(seen).each.with_index(seen + 1) do |entry, count|
        # The mandatory close reply has its own durable receipt, even if
        # the timeline was absent or was first seen on the closing snapshot.
        next if entry["kind"] == "closed"

        @telegram.send_reply(chat_id: chat_id, text: "#{head} · #{timeline_line(locale, status, entry)}", reply_to_message_id: card.fetch(:message_id))
        @cards.annotate(chat_id, ref, timeline_seen: count)
      end
    rescue TelegramAPI::Error => error
      @pace.heed(chat_id, error)
      warn "Position status reply failed (#{failure_name(error)})"
    end

    # How long the trader held the position, from the exchange's opening and closing times.
    def lasted_line(locale, status)
      timeline = Array(status["timeline"])
      opened = timeline.find { |entry| entry["kind"] == "opened" }
      closed = timeline.reverse.find { |entry| entry["kind"] == "closed" }
      return unless opened && closed

      seconds = (Time.parse(closed.fetch("at")) - Time.parse(opened.fetch("at"))).to_i
      return if seconds.negative?

      format(text(locale, :card_lasted), duration: duration_words(locale, seconds))
    end

    def duration_words(locale, seconds)
      hours, rest = seconds.divmod(3600)
      minutes = rest / 60
      units = locale == "en" ? %w[h min] : ["год", "хв"]
      return "#{minutes} #{units[1]}" if hours.zero?

      "#{hours} #{units[0]} #{minutes} #{units[1]}"
    end

    def trader_exit(status)
      status["close_price"] || Array(status["timeline"]).reverse.find { |event| event["kind"] == "closed" }&.fetch("close_price", nil)
    end

    def card_words(status)
      exit_price = trader_exit(status)
      entry = status["open_price"]
      move = signed_move(status, exit_price) if entry && exit_price
      result = move && BigDecimal(move)
      outcome = result&.positive? ? " · ✅" : (result&.negative? ? " · ❌" : "")
      { side: status.fetch("side").upcase, asset: status.fetch("instrument").delete_suffix("-USDT-SWAP"),
        entry: plain(entry), exit: plain(exit_price), move: percent(move), outcome: outcome }
    end

    # Estimate the accepted paper plan at the leader's confirmed exit. No exchange fills are implied.
    def result_line(locale, status)
      plan = status["plan"]
      unknown = text(locale, :paper_unknown)
      return unknown unless actionable_plan?(plan) && %w[long short].include?(plan["side"]) && plan["side"] == status["side"]

      inputs = [plan["price"], trader_exit(status), plan["margin"], plan["leverage"]]
      entry, exit_price, margin, leverage = inputs.map { |value| BigDecimal(value.to_s, exception: false) }
      return unknown unless [entry, exit_price, margin, leverage].all? { |n| n&.finite? && n.positive? }

      notional = margin * leverage
      exit_notional = notional * exit_price / entry
      gross = (exit_notional - notional) * (plan["side"] == "long" ? 1 : -1)
      rates = plan.values_at("fee_bps_per_side", "slippage_bps_per_side").map { |v| BigDecimal(v.to_s, exception: false) }
      unless rates.all? { |rate| rate&.finite? && rate.between?(0, 10_000) }
        return format(text(locale, :card_result), result: format("%+.2f", gross.round(2)))
      end

      fees, slip = rates.map { |rate| (notional + exit_notional) * rate / 10_000 }
      net = gross - fees - slip
      format(text(locale, :paper_estimate), net: format("%+.2f", net.round(2)), roi: percent((net / margin).to_s("F")),
             entry: plain(plan["price"]), exit: plain(trader_exit(status)), margin: plain(plan["margin"]),
             leverage: plain(plan["leverage"]), fees: plain(fees.to_s("F"), places: 4), slip: plain(slip.to_s("F"), places: 4))
    end

    # The price's move from the trader's entry, in the trader's direction.
    def signed_move(status, price, from: status.fetch("open_price"))
      move = BigDecimal(price.to_s) / BigDecimal(from.to_s) - 1
      (status.fetch("side") == "short" ? -move : move).to_s("F")
    end

    # The plan Trading Lab sized from the person's own budget, in words. Nothing is guessed here: a verdict
    # Trading Lab did not give shows nothing.
    def plan_lines(locale, plan, instrument)
      return [] unless plan.is_a?(Hash)

      case plan["verdict"]
      when "go", "reduced"
        lines = [format(text(locale, :plan_header), budget: plan.fetch("budget")), format(text(locale, :plan_go), plan_figures(plan, instrument))]
        lines << format(text(locale, :plan_reduced), why: text(locale, :"why_#{plan["reason"]}")) if plan["verdict"] == "reduced"
        lines << text(locale, :plan_disclaimer)
      when "late"
        [format(text(locale, :plan_late), drift: percent(plan.fetch("drift")))]
      when "blocked"
        [format(text(locale, :plan_blocked), why: blocked_why(locale, plan))]
      when "no_budget" then [text(locale, :plan_no_budget)]
      when "no_price" then [text(locale, :plan_no_price)]
      else []
      end
    end

    def plan_figures(plan, instrument)
      { side: plan.fetch("side").upcase, instrument: instrument, leverage: plan.fetch("leverage"), margin: plan.fetch("margin"),
        notional: plan.fetch("notional"), quantity: plan.fetch("quantity"), price: plan.fetch("price"), entry: plan.fetch("entry_trader"),
        drift: percent(plan.fetch("drift")), stop: plan.fetch("stop"), loss: plan.fetch("planned_loss") }
    end

    def edit(callback, body, markup)
      message = callback.fetch("message")
      edit_message(message.fetch("chat").fetch("id"), message.fetch("message_id"), body, markup)
    end

    def edit_message(chat_id, message_id, body, markup)
      options = body.is_a?(HtmlList) ? { parse_mode: "HTML", link_preview_options: NO_LINK_PREVIEW } : {}
      @telegram.edit_message_text(chat_id: chat_id, message_id: message_id, text: body,
                                  reply_markup: markup || { inline_keyboard: [] }, **options)
    end

    def answer(callback, body)
      @telegram.answer_callback_query(callback_query_id: callback.fetch("id"), text: body)
    end

    # An owner label takes precedence over the public leaderboard name.
    def label_for(owner, unique_code)
      mine = @lab.watch_subscriptions(owner: owner).fetch("subscriptions").find { |item| item["unique_code"] == unique_code }
      mine&.fetch("label", nil) || remembered_label(unique_code)
    end

    # The name last seen for a trader in a list or on a card, or its code.
    def remembered_label(unique_code)
      @labels_lock.synchronize { @labels[unique_code] } || unique_code
    end

    def remember(unique_code, label)
      return if label.to_s.empty? || label == unique_code
      @labels_lock.synchronize do
        @labels.shift if @labels.size >= MAX_LABELS && !@labels.key?(unique_code)
        @labels[unique_code] = label
      end
    end

    def text(locale, key)
      COPY.fetch(locale || "en").fetch(key)
    end

    def locale_of(language_code)
      language_code.to_s.downcase.start_with?("uk") ? "uk" : "en"
    end

    # "0.1276" -> "+12.76%"; signed: false for a share such as a win ratio.
    def percent(ratio, signed: true)
      return "—" unless ratio.to_s.match?(/\A-?\d+(\.\d+)?\z/)
      value = (BigDecimal(ratio.to_s) * 100).round(2)
      body = value.abs.to_s("F").sub(/\.0\z/, "")
      return "#{body}%" unless signed
      value.negative? ? "−#{body}%" : (value.zero? ? "0%" : "+#{body}%")
    end

    def plain(value, places: nil)
      return "—" unless value.to_s.match?(/\A-?\d+(\.\d+)?\z/)
      number = BigDecimal(value.to_s)
      number = number.round(places) if places
      number.to_s("F").sub(/\.0\z/, "")
    end
  end
end
