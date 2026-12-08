# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require "bigdecimal"
require "time"

module ZeroXDA::Market::TelegramBot
  module BankReplay
    PROMPTS = ["Який бюджет симулюємо? Введіть суму в USDT, наприклад 100.",
               "What budget should we simulate? Enter an amount in USDT, for example 100."].freeze
    CLOCKS = %w[🕛 🕐 🕑 🕒 🕓 🕔 🕕 🕖 🕗 🕘 🕙 🕚].freeze
    AMOUNT = /\A\d{1,7}(?:\.\d{1,2})?\z/
    ACTION = /\Arp:(page|run):([0-9A-Za-z]{16}|\d{18}):(\d{1,7}(?:\.\d{1,2})?):(\d{1,2})\z/

    def replay_reply?(message)
      reply = message["reply_to_message"]
      reply && reply.dig("from", "is_bot") && PROMPTS.include?(reply["text"])
    end

    def start_replay(message, argument)
      chat = message.fetch("chat")
      return unless chat["type"] == "private"
      user = @market.authenticate_telegram(user: message.fetch("from"), chat: chat)
      uk = message.dig("from", "language_code").to_s.start_with?("uk")
      id = chat.fetch("id")
      return @telegram.send_message(chat_id: id, text: text(locale_of(message.dig("from", "language_code")), :brokers_only)) unless broker?(user)
      amount = argument.to_s.strip.sub(/\s*USDT\z/i, "").tr(",", ".")
      unless AMOUNT.match?(amount) && BigDecimal(amount).positive?
        return @telegram.send_message(chat_id: id, text: PROMPTS.fetch(uk ? 0 : 1), reply_markup: { force_reply: true })
      end
      owner = @lab.watch_owner_reference(user.fetch("id"))
      subs = @lab.watch_subscriptions(owner: owner).fetch("subscriptions")
      rows = subs.filter_map do |sub|
        days = sub.fetch("replay_days").to_i
        next unless days.positive?
        label = sub["label"].to_s.empty? ? sub.fetch("unique_code") : sub["label"]
        [{ text: "#{label} · #{days} #{uk ? 'дн.' : 'd'}", callback_data: "rp:page:#{sub.fetch('unique_code')}:#{amount}:0" }]
      end
      if rows.empty?
        body = uk ? "Для симуляції потрібна підписка з історією від 1 повної доби. /watch_list" : "Follow a trader for at least one full day. /watch_list"
        return @telegram.send_message(chat_id: id, text: body)
      end
      body = uk ? "Оберіть трейдера зі своїх підписок" : "Choose a trader from your subscriptions"
      @telegram.send_message(chat_id: id, text: "#{amount} USDT · #{body}", reply_markup: { inline_keyboard: rows })
    rescue TradingLabAPI::Error, KeyError
      @telegram.send_message(chat_id: id, text: text(locale_of(message.dig("from", "language_code")), :unavailable))
    end

    def replay_callback(callback)
      # The person's language first, so that whatever fails below is reported in it.
      uk = callback.dig("from", "language_code").to_s.start_with?("uk")
      action, code, amount, number = ACTION.match(callback["data"]).captures
      message = callback.fetch("message")
      chat = message.fetch("chat")
      @telegram.answer_callback_query(callback_query_id: callback.fetch("id"))
      return unless chat["type"] == "private" && chat["id"] == callback.dig("from", "id")
      user = @market.authenticate_telegram(user: callback.fetch("from"), chat: chat)
      return unless broker?(user)
      owner = @lab.watch_owner_reference(user.fetch("id"))
      sub = @lab.watch_subscriptions(owner: owner).fetch("subscriptions").find { |row| row["unique_code"] == code }
      max = sub && sub.fetch("replay_days").to_i
      id = chat.fetch("id")
      panel = message.fetch("message_id")
      unless max && max.positive?
        return edit_message(id, panel, uk ? "Історія підписки недоступна. /simulate" : "Subscription history unavailable. /simulate", nil)
      end
      label = sub["label"].to_s.empty? ? code : sub["label"]
      n = number.to_i
      if action == "page"
        page = [n, (max - 1) / 15].min
        rows = ((page * 15 + 1)..[page * 15 + 15, max].min).each_slice(5).map do |days|
          days.map { |day| { text: day.to_s, callback_data: "rp:run:#{code}:#{amount}:#{day}" } }
        end
        nav = []
        nav << { text: "‹", callback_data: "rp:page:#{code}:#{amount}:#{page - 1}" } if page.positive?
        nav << { text: "›", callback_data: "rp:page:#{code}:#{amount}:#{page + 1}" } if (page + 1) * 15 < max
        rows << nav unless nav.empty?
        title = uk ? "За скільки останніх днів відтворити банк?" : "How many recent days should we replay?"
        return edit_message(id, panel, "#{label} · #{amount} USDT\n#{title} (1–#{max})", { inline_keyboard: rows })
      end
      return unless (1..max).cover?(n)
      animate_replay(id, panel, owner, code, amount, n, label, uk)
    rescue TradingLabAPI::Error, KeyError
      # A callback without its message has no panel to edit.
      return unless message && chat

      edit_message(chat.fetch("id"), message.fetch("message_id"), uk ? "Дані недоступні. /simulate" : "History unavailable. /simulate", nil)
    end

    private

    def animate_replay(id, panel, owner, code, amount, days, label, uk)
      # One running replay per private chat, including duplicate callback deliveries.
      acquired = @replay_lock.synchronize { @replay_chats[id] = panel unless @replay_chats.key?(id) }
      unless acquired
        return if @replay_lock.synchronize { @replay_chats[id] == panel }
        return edit_message(id, panel, uk ? "Уже триває симуляція. /simulate" : "Another replay is running. /simulate", nil)
      end
      Thread.new do
        begin
          frames = @lab.subscription_replay(owner: owner, unique_code: code, budget: amount, days: days).fetch("frames")
          end_date = Time.iso8601(frames.last.fetch("at")).utc.strftime("%d.%m.%Y %H:%M")
          frames.each_with_index do |frame, i|
            at = Time.iso8601(frame.fetch("at")).utc
            cash = BigDecimal(frame.fetch("cash"))
            allocated = frame.fetch("allocated")
            total = allocated.values.sum(cash) { |v| BigDecimal(v) }
            lines = ["#{CLOCKS[i % CLOCKS.size]} #{at.strftime('%d.%m.%Y %H:%M')} UTC · #{label}",
                     "#{days} #{uk ? 'дн. до' : 'days ending'} #{end_date} UTC",
                     "#{uk ? 'Банк' : 'Bank'} #{format('%.2f', total)} USDT · #{format('%+.2f', total - BigDecimal(amount))}",
                     "#{uk ? 'Вільно' : 'Available'} #{format('%.2f', cash)} USDT"]
            allocated.each { |symbol, value| lines << "#{symbol} · #{format('%.2f', value)} USDT" }
            if (trade = frame["last_close"])
              lines << "#{uk ? 'Останній вихід' : 'Last exit'} · #{trade['instrument']} #{format('%+.2f', trade['pnl'])} USDT"
            end
            lines << (uk ? "Закрито #{frame['closed']} · пропущено #{frame['skipped']}" : "Closed #{frame['closed']} · skipped #{frame['skipped']}")
            if (reasons = frame["skipped_reasons"])
              late = reasons.fetch("late_entry", 0) + reasons.fetch("late_exit", 0)
              insufficient = reasons.fetch("insufficient_cash", 0)
              other = frame.fetch("skipped") - late - insufficient
              lines << (uk ? "Запізнілі #{late} · брак коштів #{insufficient} · інші #{other}" :
                             "Late #{late} · insufficient cash #{insufficient} · other #{other}")
            end
            lines << (uk ? "Лише підтверджені закриті угоди. На угоду 10% стартового банку. Позиції за ціною входу. Комісії враховано при виході." :
                           "Confirmed round trips only. 10% of initial cash per trade. Positions shown at entry cost. Fees included at exit.")
            last = i == frames.size - 1
            lines << (uk ? "Симуляцію завершено · #{days} дн." : "Replay complete · #{days} days") if last
            edit_message(id, panel, lines.join("\n"), nil)
            sleep 1.6 unless last
          end
        rescue TelegramAPI::Error => error
          warn "Subscription replay delivery interrupted (#{error.class})"
        rescue StandardError => error
          warn "Subscription replay interrupted (#{error.class})"
          begin
            edit_message(id, panel, uk ? "Симуляцію перервано. /simulate" : "Replay interrupted. /simulate", nil)
          rescue StandardError => delivery_error
            warn "Subscription replay error notice failed (#{delivery_error.class})"
          end
        ensure
          @replay_lock.synchronize { @replay_chats.delete(id) }
        end
      end
    end
  end
end
