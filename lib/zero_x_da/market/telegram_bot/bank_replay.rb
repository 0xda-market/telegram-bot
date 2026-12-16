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
    PICK = /\Arp:pick:([0-9A-Za-z]{16}|\d{18})\z/
    TRADER_PROMPT = /\A(?:#{PROMPTS.map { |prompt| Regexp.escape(prompt) }.join('|')})\n\/watch ([0-9A-Za-z]{16}|\d{18})\z/
    LEVELS = %w[▁ ▂ ▃ ▄ ▅ ▆ ▇ █].freeze
    ACTION = /\Arp:(page|run):([0-9A-Za-z]{16}|\d{18}):(\d{1,7}(?:\.\d{1,2})?):(\d{1,2})\z/

    def replay_reply?(message)
      reply = message["reply_to_message"]
      reply && reply.dig("from", "is_bot") && (PROMPTS.include?(reply["text"]) || TRADER_PROMPT.match?(reply["text"].to_s))
    end

    def start_replay(message, argument)
      chat = message.fetch("chat")
      return unless chat["type"] == "private"
      user = @market.authenticate_telegram(user: message.fetch("from"), chat: chat)
      uk = message.dig("from", "language_code").to_s.start_with?("uk")
      id = chat.fetch("id")
      return @telegram.send_message(chat_id: id, text: text(locale_of(message.dig("from", "language_code")), :brokers_only)) unless broker?(user)
      chosen = message.dig("reply_to_message", "from", "is_bot") && TRADER_PROMPT.match(message.dig("reply_to_message", "text").to_s)&.captures&.first
      prompt = PROMPTS.fetch(uk ? 0 : 1)
      prompt += "\n/watch #{chosen}" if chosen
      amount = argument.to_s.strip.sub(/\s*USDT\z/i, "").tr(",", ".")
      unless AMOUNT.match?(amount) && BigDecimal(amount).positive?
        return @telegram.send_message(chat_id: id, text: prompt, reply_markup: { force_reply: true })
      end
      owner = @lab.watch_owner_reference(user.fetch("id"))
      subs = @lab.watch_subscriptions(owner: owner).fetch("subscriptions")
      if chosen
        sub = subs.find { |row| row["unique_code"] == chosen }
        max = sub && sub.fetch("replay_days").to_i
        unless max && max.positive?
          return @telegram.send_message(chat_id: id, text: uk ? "Історія підписки недоступна. /simulate" : "Subscription history unavailable. /simulate")
        end
        body, markup = replay_days_view(chosen, amount, sub["label"].to_s.empty? ? chosen : sub["label"], max, 0, uk)
        return @telegram.send_message(chat_id: id, text: body, reply_markup: markup)
      end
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
      pick = PICK.match(callback["data"])
      action, code, amount, number = pick ? ["pick", pick[1], nil, nil] : ACTION.match(callback["data"]).captures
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
      if action == "pick"
        body = if max && max.positive?
                 "#{PROMPTS.fetch(uk ? 0 : 1)}\n/watch #{code}"
               else
                 uk ? "Для симуляції потрібна підписка з історією від 1 повної доби. /watch_list" : "Follow a trader for at least one full day. /watch_list"
               end
        return @telegram.send_message(chat_id: id, text: body, reply_markup: max && max.positive? ? { force_reply: true } : nil)
      end
      unless max && max.positive?
        return edit_message(id, panel, uk ? "Історія підписки недоступна. /simulate" : "Subscription history unavailable. /simulate", nil)
      end
      label = sub["label"].to_s.empty? ? code : sub["label"]
      n = number.to_i
      if action == "page"
        return edit_message(id, panel, *replay_days_view(code, amount, label, max, n, uk))
      end
      return unless (1..max).cover?(n) && BigDecimal(amount).positive?
      animate_replay(id, panel, owner, code, amount, n, label, uk)
    rescue TradingLabAPI::Error, KeyError
      # A callback without its message has no panel to edit.
      return unless message && chat

      edit_message(chat.fetch("id"), message.fetch("message_id"), uk ? "Дані недоступні. /simulate" : "History unavailable. /simulate", nil)
    end

    private

    def replay_days_view(code, amount, label, max, n, uk)
      page = [n, (max - 1) / 15].min
      rows = ((page * 15 + 1)..[page * 15 + 15, max].min).each_slice(5).map do |days|
        days.map { |day| { text: day.to_s, callback_data: "rp:run:#{code}:#{amount}:#{day}" } }
      end
      nav = []
      nav << { text: "‹", callback_data: "rp:page:#{code}:#{amount}:#{page - 1}" } if page.positive?
      nav << { text: "›", callback_data: "rp:page:#{code}:#{amount}:#{page + 1}" } if (page + 1) * 15 < max
      rows << nav unless nav.empty?
      title = uk ? "За скільки останніх днів відтворити банк?" : "How many recent days should we replay?"
      ["#{label} · #{amount} USDT\n#{title} (1–#{max})", { inline_keyboard: rows }]
    end

    def comparison_lines(frame, curve, amount, uk)
      return [] unless frame.key?("leader_balance")

      start = BigDecimal(amount)
      leader = BigDecimal(frame.fetch("leader_balance"))
      lines = [uk ? "За цінами трейдера · #{format('%.2f', leader)} USDT (#{format('%+.2f', leader - start)})" :
                    "At trader prices · #{format('%.2f', leader)} USDT (#{format('%+.2f', leader - start)})",
               uk ? "Угоди трейдера: #{frame.fetch('leader_closed')} · пропущено #{frame.fetch('leader_skipped')}" :
                    "Trader-price trades: #{frame.fetch('leader_closed')} · skipped #{frame.fetch('leader_skipped')}"]
      return lines unless curve.is_a?(Array) && curve.size >= 2

      leader_values = curve.map { |point| BigDecimal(point.fetch("leader_balance")) }
      follower_values = curve.map { |point| BigDecimal(point.fetch("follower_balance")) }
      low, high = (leader_values + follower_values + [start]).minmax
      sparkline = lambda do |values|
        values.map do |value|
          index = high == low ? 3 : ((value - low) * 7 / (high - low)).round
          LEVELS.fetch(index)
        end.join
      end
      lines += ["", uk ? "Динаміка балансу · спільна шкала" : "Balance history · shared scale",
                "#{uk ? 'Трейдер' : 'Trader'}  #{sparkline.call(leader_values)}",
                "#{uk ? 'Підписник' : 'Follower'}  #{sparkline.call(follower_values)}",
                "#{format('%.2f', low)}–#{format('%.2f', high)} USDT · #{uk ? 'рівні інтервали часу' : 'equal time intervals'}"]
      lines << (uk ? "Немає виміряних угод підписника." : "No measured follower trades.") if frame["closed"].zero? && frame["leader_closed"].positive?
      lines
    rescue ArgumentError, KeyError, TypeError
      []
    end

    def animate_replay(id, panel, owner, code, amount, days, label, uk)
      # One running replay per private chat, including duplicate callback deliveries.
      acquired = @replay_lock.synchronize { @replay_chats[id] = panel unless @replay_chats.key?(id) }
      unless acquired
        return if @replay_lock.synchronize { @replay_chats[id] == panel }
        return edit_message(id, panel, uk ? "Уже триває симуляція. /simulate" : "Another replay is running. /simulate", nil)
      end
      Thread.new do
        begin
          edit_message(id, panel, uk ? "Розраховуємо симуляцію…" : "Calculating replay…", nil)
          replay = @lab.subscription_replay(owner: owner, unique_code: code, budget: amount, days: days)
          frames = replay.fetch("frames")
          end_date = Time.iso8601(frames.last.fetch("at")).utc.strftime("%d.%m.%Y %H:%M")
          frames.each_with_index do |frame, i|
            at = Time.iso8601(frame.fetch("at")).utc
            cash = BigDecimal(frame.fetch("cash"))
            allocated = frame.fetch("allocated")
            total = allocated.values.sum(cash) { |v| BigDecimal(v) }
            lines = ["#{CLOCKS[i % CLOCKS.size]} #{at.strftime('%d.%m.%Y %H:%M')} UTC · #{label}",
                     "#{days} #{uk ? 'дн. до' : 'days ending'} #{end_date} UTC",
                     "#{uk ? 'Банк підписника' : 'Follower bank'} #{format('%.2f', total)} USDT · #{format('%+.2f', total - BigDecimal(amount))}",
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
            lines << (uk ? "Симуляція без плеча. На угоду 10% стартового банку. Лише підтверджені закриті угоди. Позиції за ціною входу. Комісії враховано при виході." :
                           "Unlevered simulation. 10% of initial cash per trade. Confirmed round trips only. Positions shown at entry cost. Fees included at exit.")
            last = i == frames.size - 1
            lines += comparison_lines(frame, last ? replay["curve"] : nil, amount, uk)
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
