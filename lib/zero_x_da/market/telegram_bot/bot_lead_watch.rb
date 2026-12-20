# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require_relative "namespace"
require_relative "bot"
require_relative "lead_watch_alerts"
require_relative "trading_legend"

module ZeroXDA::Market::TelegramBot
  # Buttons on lead trader alerts. StatusCards owns callback dispatch and routes
  # LEAD_WATCH_CALLBACK here; without a configured LeadWatchAlerts a press is only acknowledged.
  module BotLeadWatch
    def initialize(lead_watch: nil, trading_telegram: nil, **options)
      @lead_watch = lead_watch
      @trading_telegram = trading_telegram || options[:telegram_api]
      super(**options)
    end

    def handle(update)
      message = update["message"]
      if @lead_watch && message && message["text"] && !message["text"].start_with?("/") &&
         @lead_watch.respond_to?(:replay_reply?) && @lead_watch.replay_reply?(message)
        return @lead_watch.start_replay(message, message["text"])
      end
      super
    end

    private

    def watch_commands_available?
      !@lead_watch.nil?
    end

    def dispatch_command(command, message, argument)
      return @lead_watch.start_replay(message, argument) if @lead_watch && command == "/simulate"
      if @lead_watch && command == "/start" && (focus = /\Afocus_([1-9]\d{0,17})\z/.match(argument.to_s))
        return @lead_watch.focus_opening(message, focus[1])
      end
      if @lead_watch && command == "/start" && (trader = /\Awatch_([0-9A-Za-z]{16}|[0-9]{18})\z/.match(argument.to_s))
        @lead_watch.show_trader(message, trader[1])
        return @lead_watch.clear_command(message)
      end
      if @lead_watch && command == "/start" && (term = /\Alegend_([a-z]+)\z/.match(argument.to_s))
        return send_legend(message, term[1])
      end
      return super unless %w[/watch /watch_list /bank /budget /legend /trades /btc].include?(command) && @lead_watch

      case command
      when "/watch"
        if argument.to_s.strip.empty?
          @lead_watch.show_watch_list(message)
        else
          @lead_watch.show_trader(message, argument.to_s.strip)
        end
      when "/watch_list"
        @lead_watch.show_watch_list(message)
      when "/btc"
        @lead_watch.show_btc(message)
      when "/trades"
        @lead_watch.show_trades(message, argument.to_s.strip)
      when "/budget"
        acknowledge_reopened_bank(message, @lead_watch.show_budget(message, argument))
      when "/legend"
        return send_legend(message, argument)
      when "/bank"
        @lead_watch.show_bank(message, replace: true)
      else
        acknowledge_reopened_bank(message, @lead_watch.show_bank(message))
      end
      @lead_watch.clear_command(message)
    end

    def send_legend(message, query)
      chat = message.fetch("chat")
      return unless chat["type"] == "private"

      locale = locale_for(message)
      markup = @lead_watch.legend_keyboard(locale) if query.to_s.strip.empty?
      @trading_telegram.send_message(chat_id: chat.fetch("id"), text: TradingLegend.text(locale, query),
                                     **(markup ? { reply_markup: markup } : {}))
      @lead_watch.clear_command(message)
    end

    def acknowledge_reopened_bank(message, panel_id)
      return unless panel_id.is_a?(Integer)

      chat_id = message.fetch("chat").fetch("id")
      notice = @trading_telegram.send_reply(
        chat_id: chat_id, text: t(:bank_reopened, locale: locale_for(message)), reply_to_message_id: panel_id
      )
      schedule_message_deletion(chat_id, notice)
    rescue TelegramAPI::Error => error
      warn "Trading Lab panel confirmation failed (#{error.class})"
    end

    def lead_watch_action(callback, action, unique_code)
      return super unless @lead_watch

      return @lead_watch.replay_callback(callback) if action == "replay"

      @lead_watch.handle_action(callback, action, unique_code)
    end

    def copy_closed_action(callback, ref)
      return super unless @lead_watch

      @lead_watch.copy_closed(callback, ref)
    end

    def offer_action(callback, offer, ref)
      return super unless @lead_watch

      @lead_watch.take_offer(callback, offer, ref)
    end
  end
end

ZeroXDA::Market::TelegramBot::Bot.prepend(ZeroXDA::Market::TelegramBot::BotLeadWatch)
