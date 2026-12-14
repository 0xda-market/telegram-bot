# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require_relative "bot"
require_relative "aiaiaiai_login"
require_relative "aiaiaiai_login_messages"

module ZeroXDA::Market::TelegramBot
  # /login, and the deep link /start login that market.nilx.one/bot?provider=telegram
  # opens: sign in with aiaiaiai from a private chat (AiaiaiaiLogin). Without
  # `aiaiaiai_login:`, /login is not a command and /start login is /start.
  module BotAiaiaiaiLogin
    def initialize(aiaiaiai_login: nil, **options)
      @aiaiaiai_login = aiaiaiai_login
      super(**options)
    end

    private

    def dispatch_command(command, message, argument)
      return super unless @aiaiaiai_login && (command == "/login" || (command == "/start" && argument == "login"))

      chat = message.fetch("chat")
      locale = locale_for(message)
      # The sign-in button is a Mini App, and it names the account that asked: private chats only.
      unless chat["type"] == "private" && chat["id"] == message.dig("from", "id")
        return send_message(chat.fetch("id"), AiaiaiaiLoginMessages.text(:private_only, locale))
      end

      screen = @aiaiaiai_login.start(user: message.fetch("from"), chat: chat, locale: locale)
      send_message(chat.fetch("id"), screen.text, reply_markup: screen.reply_markup)
    end
  end

  Bot.prepend(BotAiaiaiaiLogin)
end
