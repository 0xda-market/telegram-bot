# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require "bigdecimal"
require "time"
require_relative "namespace"
require_relative "trading_lab_api"
require_relative "telegram_api"

module ZeroXDA::Market::TelegramBot
  # Telegram side of "follow a lead trader": delivers what Trading Lab queued for brokers and
  # handles their buttons. Trading Lab decides whether something is worth telling (freshness,
  # loss streaks, daily candidates); this class decides who that is and how it reads.
  #
  # Only active broker and admin accounts receive anything or may press a button. Trading Lab
  # knows each of them only by an opaque owner reference. Nothing here places or copies an
  # order: a message states facts and the person decides.
  class LeadWatchAlerts
    ACTIONS = %w[s u k h].freeze
    # The same roles that may use the Mini App's Trading tab (TelegramWebAppService).
    ROLES = %w[broker admin].freeze
    POLL_SECONDS = 15
    MAX_LABELS = 1_000

    COPY = {
      "uk" => {
        watch_menu: "Оберіть трейдера OKX, щоб отримувати відкриття позицій.",
        no_candidates: "OKX поки не повернув трейдерів. Спробуйте /watch пізніше.",
        long: "LONG", short: "SHORT", unknown_side: "позицію",
        opened: "🔔 %<label>s відкрив %<side>s %<instrument>s",
        opened_details: "Плече %<leverage>s× · вхід %<price>s · обсяг %<size>s",
        opened_timing: "Відкрито на OKX о %<time>s UTC · Lab побачив через %<lag>s с",
        loss_streak: "⚠️ %<label>s: %<count>s збиткові угоди поспіль (%<losses>s)",
        loss_streak_hint: "Можливо, варто переглянути підписку.",
        suggestion: "💡 Кандидат для стеження: %<label>s",
        suggestion_details: "За останній день %<day>s · за 90 днів %<ninety>s · частка прибуткових %<win>s",
        suggestion_activity: "Веде угоди %<days>s днів · відкрив %<openings>s позицій за 12 год",
        ninety: "За 90 днів: %<ninety>s",
        subscribed: "✅ Ви підписані на %<label>s",
        subscribed_hint: "Я повідомлю, коли %<label>s відкриє позицію.",
        unsubscribed: "🔕 Ви відписалися від %<label>s",
        unsubscribed_hint: "Сповіщень про цього трейдера більше не буде.",
        rating: "Рейтинг за 90 днів: дохідність %<ninety>s · PnL %<pnl>s USDT",
        rating_days: "Прибуткових днів %<profit>s з %<total>s · частка прибуткових %<win>s · за останній день %<day>s",
        rating_unavailable: "Рейтинг тимчасово недоступний.",
        hidden: "Пропозицію приховано.",
        not_advice: "Лише інформація, не порада. Рішення за вами.",
        subscribe: "Підписатися", unsubscribe: "Відписатися", keep: "Залишити", hide: "Сховати", open_app: "Відкрити в Mini App",
        done_subscribed: "Підписано", done_unsubscribed: "Відписано", done_kept: "Залишаємо", done_hidden: "Сховано",
        brokers_only: "Стеження за трейдерами доступне брокерам.",
        subscription_limit: "Досягнуто ліміту підписок (20).",
        watch_capacity: "Lab уже стежить за максимумом трейдерів (50).",
        trader_unobservable: "OKX не віддає позиції цього трейдера.",
        unavailable: "Trading Lab тимчасово недоступний. Спробуйте за хвилину."
      },
      "en" => {
        watch_menu: "Choose an OKX trader to receive position openings.",
        no_candidates: "OKX returned no traders. Try /watch again later.",
        long: "LONG", short: "SHORT", unknown_side: "a position",
        opened: "🔔 %<label>s opened %<side>s %<instrument>s",
        opened_details: "Leverage %<leverage>s× · entry %<price>s · size %<size>s",
        opened_timing: "Opened on OKX at %<time>s UTC · Lab saw it %<lag>s s later",
        loss_streak: "⚠️ %<label>s: %<count>s losing trades in a row (%<losses>s)",
        loss_streak_hint: "You may want to review this subscription.",
        suggestion: "💡 A trader to consider: %<label>s",
        suggestion_details: "Last day %<day>s · 90 days %<ninety>s · win ratio %<win>s",
        suggestion_activity: "Leading for %<days>s days · opened %<openings>s positions in 12 h",
        ninety: "90 days: %<ninety>s",
        subscribed: "✅ You follow %<label>s",
        subscribed_hint: "I will tell you when %<label>s opens a position.",
        unsubscribed: "🔕 You no longer follow %<label>s",
        unsubscribed_hint: "No more alerts about this trader.",
        rating: "90-day record: return %<ninety>s · PnL %<pnl>s USDT",
        rating_days: "Profitable days %<profit>s of %<total>s · win ratio %<win>s · last day %<day>s",
        rating_unavailable: "The record is unavailable right now.",
        hidden: "Suggestion hidden.",
        not_advice: "Information only, not advice. The decision is yours.",
        subscribe: "Follow", unsubscribe: "Unfollow", keep: "Keep", hide: "Hide", open_app: "Open Mini App",
        done_subscribed: "Following", done_unsubscribed: "Unfollowed", done_kept: "Kept", done_hidden: "Hidden",
        brokers_only: "Following traders is available to brokers.",
        subscription_limit: "Subscription limit reached (20).",
        watch_capacity: "Lab already watches the maximum number of traders (50).",
        trader_unobservable: "OKX does not serve this trader's positions.",
        unavailable: "Trading Lab is unavailable right now. Try again in a minute."
      }
    }.freeze

    def initialize(trading_lab_api:, market_api:, telegram_api:, web_app_url: nil, logger: $stderr)
      @lab = trading_lab_api
      @market = market_api
      @telegram = telegram_api
      @web_app_url = web_app_url
      @logger = logger
      @labels = {}
      @labels_lock = Mutex.new
    end

    # Delivers every pending notification once and acknowledges it. A notification for an owner
    # who is no longer an active broker or admin is acknowledged as undeliverable; one Telegram
    # refused for a passing reason stays pending and is retried until Trading Lab expires it.
    def deliver_pending
      notes = @lab.watch_notifications(limit: 100)
      return 0 if notes.empty?
      recipients = recipients_by_owner
      acks = notes.filter_map { |note| deliver(note, recipients[note.fetch("owner_ref")]) }
      acks.each_slice(100) { |batch| @lab.watch_acknowledge(batch) }
      acks.count { |ack| ack["outcome"] == "sent" }
    end

    MAX_BACKOFF_SECONDS = 300

    # Polls Trading Lab in the background. The bot runs one process, so one poller delivers.
    # After a failure the pause doubles up to five minutes, so a Trading Lab that is down or not
    # yet upgraded is not hammered; the first success returns to the normal pace.
    def start(interval: POLL_SECONDS, sleeper: ->(seconds) { sleep(seconds) })
      Thread.new do
        pause = interval
        loop do
          begin
            deliver_pending
            pause = interval
          rescue StandardError => error
            @logger&.puts("lead watch alerts: #{error.class}: #{error.message}")
            pause = [pause * 2, MAX_BACKOFF_SECONDS].min
          end
          sleeper.call(pause)
        end
      end.tap { |thread| thread.report_on_exception = false }
    end

    def show_watch_menu(message)
      chat = message.fetch("chat")
      return unless chat["type"] == "private"

      from = message.fetch("from")
      locale = locale_of(from["language_code"])
      user = @market.authenticate_telegram(user: from, chat: chat)
      return @telegram.send_message(chat_id: chat.fetch("id"), text: text(locale, :brokers_only)) unless broker?(user)

      traders = @lab.leaders(options: { limit: 5 }).fetch("traders")
      rows = traders.filter_map do |trader|
        code = trader["unique_code"]
        next unless TradingLabAPI::UNIQUE_CODE.match?(code.to_s)

        label = trader["nickname"].to_s.strip[0, 64]
        label = code if label.empty?
        remember(code, label)
        [button("#{text(locale, :subscribe)} · #{label}", "ws", code)]
      end
      @telegram.send_message(chat_id: chat.fetch("id"), text: text(locale, rows.empty? ? :no_candidates : :watch_menu),
                             reply_markup: rows.empty? ? nil : keyboard(rows))
    rescue TradingLabAPI::Error
      @telegram.send_message(chat_id: chat.fetch("id"), text: text(locale, :unavailable))
    end

    # A button press: s = follow, u = unfollow, k = keep following, h = hide a suggestion.
    # Follow and unfollow replace the message with the result and the trader's 90-day record.
    def handle_action(callback, action, unique_code)
      raise ArgumentError, "unknown action" unless ACTIONS.include?(action)
      locale = locale_of(callback.fetch("from", {})["language_code"])
      user = @market.authenticate_telegram(user: callback.fetch("from"), chat: callback.fetch("message").fetch("chat"))
      return answer(callback, text(locale, :brokers_only)) unless broker?(user)

      owner = @lab.watch_owner_reference(user.fetch("id"))
      case action
      when "s"
        label = label_for(owner, unique_code)
        @lab.watch_subscribe(owner: owner, unique_code: unique_code, label: label)
        edit(callback, result_text(locale, :subscribed, :subscribed_hint, label, unique_code), following_keyboard(locale, unique_code))
        answer(callback, text(locale, :done_subscribed))
      when "u"
        label = label_for(owner, unique_code)
        @lab.watch_unsubscribe(owner: owner, unique_code: unique_code)
        edit(callback, result_text(locale, :unsubscribed, :unsubscribed_hint, label, unique_code), follow_keyboard(locale, unique_code))
        answer(callback, text(locale, :done_unsubscribed))
      when "k"
        edit(callback, callback.dig("message", "text").to_s, following_keyboard(locale, unique_code))
        answer(callback, text(locale, :done_kept))
      when "h"
        edit(callback, text(locale, :hidden), nil)
        answer(callback, text(locale, :done_hidden))
      end
    rescue TradingLabAPI::JobError => error
      answer(callback, COPY.fetch(locale || "en").fetch(error.code.to_sym, text(locale, :unavailable)))
    rescue TradingLabAPI::Error
      answer(callback, text(locale, :unavailable))
    end

    # What a notification reads like and which buttons it offers. nil for a kind this bot does
    # not know yet: the notification then stays pending instead of being sent half-understood.
    def render(note, locale)
      code = note.fetch("unique_code")
      label = note["label"].to_s.empty? ? code : note["label"]
      payload = note.fetch("payload", {})
      case note.fetch("kind")
      when "opened"
        lines = [
          format(text(locale, :opened), label: label, side: side(locale, note["side"]), instrument: note["instrument"]),
          format(text(locale, :opened_details), leverage: plain(note["leverage"]), price: plain(note["open_price"]), size: plain(note["size"])),
          format(text(locale, :opened_timing), time: clock(note["exchange_opened_at"]), lag: whole(note["detection_lag_seconds"])),
          "", text(locale, :not_advice)
        ]
        [lines.join("\n"), following_keyboard(locale, code)]
      when "loss_streak"
        losses = Array(payload["losses"]).map { |ratio| percent(ratio) }
        lines = [format(text(locale, :loss_streak), label: label, count: losses.size, losses: losses.join(", "))]
        lines << format(text(locale, :ninety), ninety: percent(payload["pnl_ratio_90d"])) if payload["pnl_ratio_90d"]
        lines += [text(locale, :loss_streak_hint), "", text(locale, :not_advice)]
        [lines.join("\n"), keyboard([[button(text(locale, :unsubscribe), "wu", code), button(text(locale, :keep), "wk", code)]])]
      when "suggestion"
        lines = [
          format(text(locale, :suggestion), label: label),
          format(text(locale, :suggestion_details), day: percent(payload["pnl_ratio_change_1d"]), ninety: percent(payload["pnl_ratio_90d"]),
                                                    win: percent(payload["win_ratio_90d"], signed: false)),
          format(text(locale, :suggestion_activity), days: payload["lead_days"] || "—", openings: payload["openings_12h"] || "—"),
          "", text(locale, :not_advice)
        ]
        markup = note["subscribed"] ? following_keyboard(locale, code) : keyboard([[button(text(locale, :subscribe), "ws", code), button(text(locale, :hide), "wh", code)]])
        [lines.join("\n"), markup]
      end
    end

    private

    def deliver(note, recipient)
      id = Integer(note.fetch("id").to_s, 10)
      return { "id" => id, "outcome" => "undeliverable" } unless recipient

      rendered = render(note, recipient[:locale])
      return nil unless rendered

      remember(note.fetch("unique_code"), note["label"])
      @telegram.send_message(chat_id: recipient[:chat_id], text: rendered[0], reply_markup: rendered[1])
      { "id" => id, "outcome" => "sent" }
    rescue TelegramAPI::Error => error
      # A person who blocked the bot or a chat that is gone will not come back within minutes.
      return { "id" => id, "outcome" => "undeliverable" } if error.message.match?(/blocked|chat not found|deactivated/i)
      @logger&.puts("lead watch alert not sent: #{error.message}")
      nil
    end

    def recipients_by_owner
      @market.active_users.filter_map do |user|
        attributes = user.fetch("attributes")
        private_id = attributes["telegram_user_id"].to_s
        next unless broker?(user) && /\A[1-9]\d*\z/.match?(private_id)
        [@lab.watch_owner_reference(user.fetch("id")), { chat_id: private_id, locale: locale_of(attributes["language_code"]) }]
      end.to_h
    end

    def broker?(user)
      attributes = user.fetch("attributes", {})
      attributes["status"] == "active" && ROLES.include?(attributes["role"])
    end

    def result_text(locale, title, hint, label, unique_code)
      lines = [labelled(text(locale, title), label), ""]
      lines += rating_lines(locale, unique_code)
      lines += ["", labelled(text(locale, hint), label), text(locale, :not_advice)]
      lines.join("\n")
    end

    # Not every phrase names the trader; formatting one that does not would warn.
    def labelled(template, label)
      template.include?("%<label>s") ? format(template, label: label) : template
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
      rows = [[button(text(locale, :unsubscribe), "wu", code)]]
      rows << [{ text: text(locale, :open_app), web_app: { url: @web_app_url } }] if @web_app_url
      keyboard(rows)
    end

    def follow_keyboard(locale, code)
      keyboard([[button(text(locale, :subscribe), "ws", code)]])
    end

    def keyboard(rows)
      { inline_keyboard: rows }
    end

    def button(label, prefix, code)
      { text: label, callback_data: "#{prefix}:#{code}" }
    end

    def edit(callback, body, markup)
      message = callback.fetch("message")
      @telegram.edit_message_text(chat_id: message.fetch("chat").fetch("id"), message_id: message.fetch("message_id"),
                                  text: body, reply_markup: markup || { inline_keyboard: [] })
    end

    def answer(callback, body)
      @telegram.answer_callback_query(callback_query_id: callback.fetch("id"), text: body)
    end

    # The trader's name as the owner last saw it: from a delivered message, else the owner's own
    # subscription, else the code itself.
    def label_for(owner, unique_code)
      known = @labels_lock.synchronize { @labels[unique_code] }
      return known if known
      mine = @lab.watch_subscriptions(owner: owner).fetch("subscriptions").find { |item| item["unique_code"] == unique_code }
      mine&.fetch("label", nil) || unique_code
    rescue TradingLabAPI::Error
      unique_code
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

    def side(locale, value)
      { "long" => text(locale, :long), "short" => text(locale, :short) }.fetch(value.to_s, text(locale, :unknown_side))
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

    def whole(value)
      value.to_s.match?(/\A-?\d+(\.\d+)?\z/) ? BigDecimal(value.to_s).round.to_i : "—"
    end

    def clock(iso)
      Time.parse(iso.to_s).utc.strftime("%H:%M")
    rescue ArgumentError
      "—"
    end
  end
end
