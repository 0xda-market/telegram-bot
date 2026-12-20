# frozen_string_literal: true

require "pstore"
require "time"
require "fileutils"
require_relative "namespace"
require_relative "telegram_api"
require_relative "trading_legend"

module ZeroXDA::Market::TelegramBot
  # Each notification keeps its own receipt. Only standalone closes with the same
  # exchange minute, trader, contract, side and leverage share a Telegram message.
  class CloseDigest
    # A send that got no answer from Telegram may have arrived. It is never sent again.
    OutcomeUnknown = Class.new(StandardError)

    def initialize(telegram:, directory: nil, bot_username: nil)
      @telegram = telegram
      @bot_username = bot_username
      @directory = directory
      FileUtils.mkdir_p(directory) if directory
      @pending = {}
      @memory = {}
      @locks = Array.new(32) { Mutex.new }
      @pending_lock = Mutex.new
    end

    def with_close(chat, ref, payload)
      @pending_lock.synchronize { @pending[[chat, ref]] = payload }
      yield
    ensure
      @pending_lock.synchronize { @pending.delete([chat, ref]) }
    end

    def deliver(chat, ref, detail)
      payload = @pending_lock.synchronize { @pending[[chat, ref]] }
      raise IOError, "Close delivery context expired" unless payload

      key = [*payload.values_at("venue", "trader_code", "instrument", "side"), payload.dig("stake", "leverage"),
             Time.iso8601(payload.fetch("exchange_closed_at")).to_i / 60]
      message = change(chat) do |groups|
        known = groups.values.find { |group| group[:items].key?(ref) }
        next known[:message] || :unknown if known

        group = groups.values.reverse.find do |g|
          next false unless g[:key] == key && !g[:hidden] && g[:message] && g[:items].size < 5

          g[:items].values.sum { |_, text| text.length + 2 } + detail.length <= 4096
        end
        group ||= { key: key, items: {}, first: ref }
        row = "Вхід #{payload.dig('stake', 'open_price') || '—'} → #{payload['close_price'] || '—'}"
        trader = payload["trader_return"]
        if trader
          gross = Rational(trader)
          outcome = gross.positive? ? "✅ " : (gross.negative? ? "❌ " : "")
          row += format(" · %sтрейдер %+.2f%% до комісій", outcome, gross * 100)
        end
        result = payload["follower_return"]
        row += result ? format(" · підписник %+.2f%% після комісій", Rational(result) * 100) : " · симуляцію не оцінено"
        group[:items][ref] = [row, detail]
        group[:expanded] = false
        body = summary(group)
        markup = buttons(group)
        if group[:message]
          begin
            @telegram.edit_message_text(chat_id: chat, message_id: group[:message], text: body, reply_markup: markup)
          rescue TelegramAPI::Error => error
            raise unless error.message.include?("message to edit not found")
            group.delete(:message)
          end
        end
        group[:message] ||= send_group(chat, body, markup)
        groups[group[:first]] = group
        groups.shift while groups.size > 500
        group[:message] || :unknown
      end
      raise OutcomeUnknown, "Close message outcome is unknown" if message == :unknown

      message
    end

    def press(chat, message, action, ref)
      change(chat) do |groups|
        group = groups[ref]
        next unless group && group[:message] == message && !group[:hidden]

        if action == "hide"
          @telegram.delete_message(chat_id: chat, message_id: message)
          group[:hidden] = true
        else
          group[:expanded] = !group[:expanded]
          body = group[:expanded] ? group[:items].values.map(&:last).join("\n\n") : summary(group)
          @telegram.edit_message_text(chat_id: chat, message_id: message, text: body, reply_markup: buttons(group))
        end
      end
    end

    private

    # Keeps the group when Telegram gave no answer, so a retry finds it and sends nothing.
    def send_group(chat, body, markup)
      @telegram.send_message(chat_id: chat, text: body, reply_markup: markup).fetch("message_id")
    rescue TelegramAPI::Error => error
      raise unless error.status.nil?

      nil
    end

    def change(chat)
      @locks[chat.hash % @locks.size].synchronize do
        if @directory
          store = PStore.new(File.join(@directory, "#{Integer(chat)}.pstore"))
          store.transaction { yield(store[:groups] ||= {}) }
        else
          # Commit the edit only after Telegram succeeds, as PStore does on disk.
          groups = Marshal.load(Marshal.dump(@memory.fetch(chat, {})))
          result = yield(groups)
          @memory[chat] = groups
          result
        end
      end
    end

    def summary(group)
      venue, trader, instrument, side, leverage, minute = group[:key]
      time = Time.at(minute * 60).utc.strftime("%d.%m %H:%M UTC")
      head = [instrument, side.to_s.upcase, ("#{leverage}×" if leverage)].compact.join(" · ")
      ["🔀 #{head}", "#{venue} · трейдер …#{trader[-4..]} · #{time}", "Закриті позиції: #{group[:items].size} · без плеча", "Комісії трейдера: даних немає",
       *group[:items].values.map(&:first)].join("\n")
    end

    def buttons(group)
      ref = group[:first]
      help = TradingLegend.keyboard("uk_UA", @bot_username, keys: %w[pnl fees])
      { inline_keyboard: [[{ text: group[:expanded] ? "Згорнути" : "Докладніше", callback_data: "digest:details:#{ref}" },
                           { text: "Сховати", callback_data: "digest:hide:#{ref}" }], *Array(help&.dig(:inline_keyboard))] }
    end
  end
end
