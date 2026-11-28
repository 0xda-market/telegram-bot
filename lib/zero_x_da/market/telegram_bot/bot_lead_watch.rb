# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require_relative "namespace"
require_relative "bot"
require_relative "lead_watch_alerts"

module ZeroXDA::Market::TelegramBot
  # Buttons on lead trader alerts: ws = follow, wu = unfollow, wk = keep, wh = hide a suggestion.
  # Without a configured LeadWatchAlerts the bot behaves exactly as before.
  module BotLeadWatch
    CALLBACK_PATTERN = /\Aw([sukh]):((?:[0-9A-Za-z]{16}|[0-9]{18}))\z/

    def initialize(lead_watch: nil, **options)
      @lead_watch = lead_watch
      super(**options)
    end

    private

    def handle_callback(callback)
      match = CALLBACK_PATTERN.match(callback.fetch("data").to_s)
      return super unless @lead_watch && match

      @lead_watch.handle_action(callback, match[1], match[2])
    end
  end
end

ZeroXDA::Market::TelegramBot::Bot.prepend(ZeroXDA::Market::TelegramBot::BotLeadWatch)
