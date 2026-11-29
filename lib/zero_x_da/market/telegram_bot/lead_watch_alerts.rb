# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require "bigdecimal"
require_relative "namespace"
require_relative "trading_lab_api"

module ZeroXDA::Market::TelegramBot
  class LeadWatchAlerts
    ACTIONS = %w[s u d r c].freeze
    # The same roles that may use the Mini App's Trading tab (TelegramWebAppService).
    ROLES = %w[broker admin].freeze
    MAX_LABELS = 1_000

    COPY = {
      "uk" => {
        watch_menu: "Оберіть трейдера OKX, за яким хочете стежити.",
        no_candidates: "OKX поки не повернув трейдерів. Спробуйте /watch пізніше.",
        subscribed: "✅ Ви підписані на %<label>s",
        subscribed_hint: "Підписку збережено.",
        unsubscribed: "🔕 Ви відписалися від %<label>s",
        unsubscribed_hint: "Підписку видалено.",
        rating: "Рейтинг за 90 днів: дохідність %<ninety>s · PnL %<pnl>s USDT",
        rating_days: "Прибуткових днів %<profit>s з %<total>s · частка прибуткових %<win>s · за останній день %<day>s",
        rating_unavailable: "Рейтинг тимчасово недоступний.",
        not_advice: "Лише інформація, не порада. Рішення за вами.",
        list_title: "Ваші підписки (%<count>d):",
        list_empty: "У вас немає підписок. Оберіть трейдера через /watch.",
        list_removed: "🔕 Ви відписалися від %<label>s.",
        list_cleared: "🔕 Усі підписки видалено. Оберіть трейдера через /watch.",
        unsubscribe_all: "Відписатися від усіх",
        subscribe: "Підписатися", unsubscribe: "Відписатися", following: "Ви слідкуєте", open_app: "Відкрити в Mini App",
        done_subscribed: "Підписано", done_unsubscribed: "Відписано",
        brokers_only: "Стеження за трейдерами доступне брокерам.",
        subscription_limit: "Досягнуто ліміту підписок (20).",
        watch_capacity: "У Trading Lab досягнуто ліміту підписаних трейдерів (50).",
        trader_unobservable: "OKX не віддає позиції цього трейдера.",
        unavailable: "Trading Lab тимчасово недоступний. Спробуйте за хвилину."
      },
      "en" => {
        watch_menu: "Choose an OKX trader to follow.",
        no_candidates: "OKX returned no traders. Try /watch again later.",
        subscribed: "✅ You follow %<label>s",
        subscribed_hint: "Subscription saved.",
        unsubscribed: "🔕 You no longer follow %<label>s",
        unsubscribed_hint: "Subscription removed.",
        rating: "90-day record: return %<ninety>s · PnL %<pnl>s USDT",
        rating_days: "Profitable days %<profit>s of %<total>s · win ratio %<win>s · last day %<day>s",
        rating_unavailable: "The record is unavailable right now.",
        not_advice: "Information only, not advice. The decision is yours.",
        list_title: "Your subscriptions (%<count>d):",
        list_empty: "You follow no traders. Pick one with /watch.",
        list_removed: "🔕 You no longer follow %<label>s.",
        list_cleared: "🔕 All subscriptions removed. Pick a trader with /watch.",
        unsubscribe_all: "Unfollow all",
        subscribe: "Follow", unsubscribe: "Unfollow", following: "Following", open_app: "Open Mini App",
        done_subscribed: "Following", done_unsubscribed: "Unfollowed",
        brokers_only: "Following traders is available to brokers.",
        subscription_limit: "Subscription limit reached (20).",
        watch_capacity: "Trading Lab reached the subscribed-trader limit (50).",
        trader_unobservable: "OKX does not serve this trader's positions.",
        unavailable: "Trading Lab is unavailable right now. Try again in a minute."
      }
    }.freeze

    def initialize(trading_lab_api:, market_api:, telegram_api:, web_app_url: nil)
      @lab = trading_lab_api
      @market = market_api
      @telegram = telegram_api
      @web_app_url = web_app_url
      @labels = {}
      @labels_lock = Mutex.new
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
      @telegram.send_message(chat_id: chat.fetch("id"), text: text(locale, rows.empty? ? :no_candidates : :watch_menu),
                             reply_markup: rows.empty? ? nil : keyboard(rows))
    rescue TradingLabAPI::Error
      @telegram.send_message(chat_id: chat.fetch("id"), text: text(locale, :unavailable))
    end

    def show_watch_list(message)
      chat = message.fetch("chat")
      return unless chat["type"] == "private"

      from = message.fetch("from")
      locale = locale_of(from["language_code"])
      user = @market.authenticate_telegram(user: from, chat: chat)
      return @telegram.send_message(chat_id: chat.fetch("id"), text: text(locale, :brokers_only)) unless broker?(user)

      body, markup = list_view(locale, subscriptions(@lab.watch_owner_reference(user.fetch("id"))))
      @telegram.send_message(chat_id: chat.fetch("id"), text: body, reply_markup: markup)
    rescue TradingLabAPI::Error
      @telegram.send_message(chat_id: chat.fetch("id"), text: text(locale, :unavailable))
    end

    # Follow and unfollow replace the message with the result and the trader's 90-day record.
    def handle_action(callback, action, unique_code)
      raise ArgumentError, "unknown action" unless ACTIONS.include?(action)
      locale = locale_of(callback.fetch("from", {})["language_code"])
      chat = callback.dig("message", "chat")
      return answer(callback, nil) unless chat && chat["type"] == "private" && chat["id"] == callback.dig("from", "id")

      user = @market.authenticate_telegram(user: callback.fetch("from"), chat: chat)
      return answer(callback, text(locale, :brokers_only)) unless broker?(user)

      owner = @lab.watch_owner_reference(user.fetch("id"))
      case action
      when "d"
        label = label_for(owner, unique_code)
        @lab.watch_unsubscribe(owner: owner, unique_code: unique_code)
        edit(callback, *list_view(locale, subscriptions(owner), removed: [unique_code, label]))
        answer(callback, text(locale, :done_unsubscribed))
      when "r"
        label = label_for(owner, unique_code)
        @lab.watch_subscribe(owner: owner, unique_code: unique_code, label: label)
        edit(callback, *list_view(locale, subscriptions(owner)))
        answer(callback, text(locale, :done_subscribed))
      when "c"
        subscriptions(owner).each { |code, _label| @lab.watch_unsubscribe(owner: owner, unique_code: code) }
        edit(callback, text(locale, :list_cleared), nil)
        answer(callback, text(locale, :done_unsubscribed))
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
      end
    rescue TradingLabAPI::JobError => error
      answer(callback, COPY.fetch(locale || "en").fetch(error.code.to_sym, text(locale, :unavailable)))
    rescue TradingLabAPI::Error
      answer(callback, text(locale, :unavailable))
    end

    private

    # Codes this broker already follows, so the menu offers to unfollow them instead of following twice.
    # If the list cannot be read the menu still works and simply offers every trader.
    def followed_codes(user)
      owner = @lab.watch_owner_reference(user.fetch("id"))
      @lab.watch_subscriptions(owner: owner).fetch("subscriptions").map { |item| item["unique_code"] }
    rescue TradingLabAPI::Error
      []
    end

    # [[unique_code, label], ...] this owner follows.
    def subscriptions(owner)
      @lab.watch_subscriptions(owner: owner).fetch("subscriptions").map do |item|
        [item.fetch("unique_code"), item["label"].to_s.strip.empty? ? item.fetch("unique_code") : item["label"]]
      end
    end

    # The list of subscriptions with one unfollow button each and one to clear them all. A trader just
    # removed from it is kept as a last row so the broker can follow again with one press.
    def list_view(locale, followed, removed: nil)
      lines = [followed.empty? && !removed ? text(locale, :list_empty) : format(text(locale, :list_title), count: followed.size)]
      lines << format(text(locale, :list_removed), label: removed.last) if removed
      rows = followed.map { |code, label| [button("🔕 #{text(locale, :unsubscribe)} · #{label}", "wd", code)] }
      rows << [{ text: text(locale, :unsubscribe_all), callback_data: "wc" }] if followed.size > 1
      rows << [button("#{text(locale, :subscribe)} · #{removed.last}", "wr", removed.first)] if removed
      [lines.join("\n"), rows.empty? ? nil : keyboard(rows)]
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

    # An owner label takes precedence over the public leaderboard name.
    def label_for(owner, unique_code)
      mine = @lab.watch_subscriptions(owner: owner).fetch("subscriptions").find { |item| item["unique_code"] == unique_code }
      mine&.fetch("label", nil) || @labels_lock.synchronize { @labels[unique_code] } || unique_code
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
