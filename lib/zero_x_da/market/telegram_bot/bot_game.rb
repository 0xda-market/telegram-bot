# frozen_string_literal: true
# © 2027 aiaiaiai · aiaiaiai.org

require_relative "namespace"
require_relative "bot"
require_relative "status_cards"
require_relative "game_news"
require_relative "paper_game"

module ZeroXDA::Market::TelegramBot
  # /play, the link /start play and the buttons of the paper game. StatusCards owns callback dispatch and routes
  # GAME_CALLBACK here; without a configured PaperGame a press is only acknowledged.
  module BotGame
    def initialize(game: nil, **options)
      @game = game
      super(**options)
    end

    private

    def dispatch_command(command, message, argument)
      return super unless @game && (command == "/play" || (command == "/start" && argument == "play"))

      @game.show(message, (argument if command == "/play"))
    end

    def game_action(callback)
      return super unless @game

      @game.press(callback)
    end
  end
end

ZeroXDA::Market::TelegramBot::Bot.prepend(ZeroXDA::Market::TelegramBot::BotGame)
