# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require_relative "namespace"
require_relative "bot"
require_relative "lead_watch_alerts"

module ZeroXDA::Market::TelegramBot
  # Buttons on lead trader alerts. StatusCards owns callback dispatch and routes
  # LEAD_WATCH_CALLBACK here; without a configured LeadWatchAlerts a press is only acknowledged.
  module BotLeadWatch
    def initialize(lead_watch: nil, **options)
      @lead_watch = lead_watch
      super(**options)
    end

    private

    def watch_commands_available?
      !@lead_watch.nil?
    end

    def dispatch_command(command, message, argument)
      if @lead_watch && command == "/start" && (focus = /\Afocus_([1-9]\d{0,17})\z/.match(argument.to_s))
        return @lead_watch.focus_opening(message, focus[1])
      end
      return super unless %w[/watch /watch_list /bank /budget].include?(command) && @lead_watch

      case command
      when "/budget" then @lead_watch.show_budget(message, argument)
      # One screen for both: the traders followed and the best ones not yet, with their buttons.
      when "/watch", "/watch_list" then @lead_watch.show_watch_list(message)
      else @lead_watch.show_bank(message)
      end
      @lead_watch.clear_command(message)
    end

    def lead_watch_action(callback, action, unique_code)
      return super unless @lead_watch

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
