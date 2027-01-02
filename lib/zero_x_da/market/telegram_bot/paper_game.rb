# frozen_string_literal: true
# © 2027 aiaiaiai · aiaiaiai.org

require "logger"
require_relative "namespace"
require_relative "lead_watch_alerts"
require_relative "telegram_api"
require_relative "trading_lab_api"
require_relative "../../trading_game/panel"

module ZeroXDA::Market::TelegramBot
  # A person's own paper game in the private chat: /play shows it, and its buttons choose, start and end it. Trading
  # Lab has the game and its rules, TradingGame the words and the screen; nothing is kept here.
  class PaperGame
    Copy = ZeroXDA::TradingGame::Copy
    Panel = ZeroXDA::TradingGame::Panel
    # A trader may be called like a web site.
    NO_LINK_PREVIEW = { is_disabled: true }.freeze
    SUM = /\A(\d+)(?:[.,]\d{1,2})?\z/
    MOST_DIGITS = 7

    # Who may play, and with whom the bot talks about a game.
    def self.open_to?(user)
      attributes = user.fetch("attributes", {})
      attributes["status"] == "active" && LeadWatchAlerts::ROLES.include?(attributes["role"])
    end

    def initialize(trading_lab_api:, market_api:, telegram_api:, news: nil, clock: -> { Time.now })
      @lab = trading_lab_api
      @market = market_api
      @telegram = telegram_api
      @news = news
      @clock = clock
      @messages = PrismBot::Channels::Telegram::MessageLifecycle.new(telegram: telegram_api, delivery_error: TelegramAPI::Error, logger: Logger.new($stderr))
    end

    # `sum` is what the person wrote after /play: the bank to start with.
    def show(message, sum = nil)
      return unless private_chat?(message)

      copy = copy_for(message)
      owner = enter(message, message.fetch("chat"), copy)
      if owner
        panel = Panel.new(copy, @lab.game(owner: owner), now: @clock.call)
        choice = panel.choice.with(cash: cash(sum)) if cash(sum)
        write(message, panel.text(choice), panel.keyboard(choice))
      else
        write(message, copy.text("error.access"))
      end
      @messages.clear_command(message)
    rescue TradingLabAPI::Error
      write(message, copy.text("error.unavailable"), { inline_keyboard: [[{ text: copy.text("button.refresh"), callback_data: "g:p" }]] })
    end

    def press(callback)
      message = callback.fetch("message", {}).merge("from" => callback.fetch("from"))
      return answer(callback) unless private_chat?(message)

      copy = copy_for(callback)
      owner = enter(callback, message.fetch("chat"), copy) or return answer(callback, copy.text("error.access"))
      action, choice = Panel.press(callback.fetch("data"))
      panel = Panel.new(copy, act(action, owner, choice), now: @clock.call)
      screen = action == "x" && panel.stoppable? ? [panel.confirm_text, panel.confirm_keyboard] : [panel.text(choice), panel.keyboard(choice)]
      action == "o" ? write(message, *screen) : rewrite(message, *screen)
      answer(callback)
    rescue TradingLabAPI::Error
      answer(callback, copy.text("error.unavailable"))
    end

    private

    def act(action, owner, choice)
      case action
      when "s" then @lab.start_game(owner: owner, **choice.to_h)
      when "y" then @lab.stop_game(owner: owner)
      else @lab.game(owner: owner)
      end
    rescue TradingLabAPI::JobError, ArgumentError
      # An old button: the game runs already, it is over, or the lab has other rules now. The screen shows what is.
      @lab.game(owner: owner)
    end

    # The lab's reference of the person, or nil for somebody the game is not open to.
    def enter(update, chat, copy)
      user = @market.authenticate_telegram(user: update.fetch("from"), chat: chat)
      return unless self.class.open_to?(user)

      @lab.watch_owner_reference(user.fetch("id")).tap { |owner| @news&.meet(owner, chat.fetch("id"), copy.language) }
    end

    # "750", "1 000 $" and "$1,000" name the same kind of sum. Telegram's own limit on a button ends at seven digits.
    def cash(sum)
      digits = sum.to_s.gsub(/[\s$]|,(?=\d{3}(?:\D|\z))/, "")[SUM, 1] or return
      digits.length > MOST_DIGITS ? 10**MOST_DIGITS - 1 : digits.to_i
    end

    def private_chat?(message)
      chat = message["chat"]
      chat && chat["type"] == "private" && chat["id"] == message.dig("from", "id")
    end

    def copy_for(update) = Copy.new(update.fetch("from", {})["language_code"])

    def write(message, text, keyboard = nil)
      @telegram.send_message(chat_id: message.fetch("chat").fetch("id"), text: text, reply_markup: keyboard, parse_mode: "HTML", link_preview_options: NO_LINK_PREVIEW)
    end

    # A screen that is gone or too old to change comes as a new message.
    def rewrite(message, text, keyboard)
      @telegram.edit_message_text(chat_id: message.fetch("chat").fetch("id"), message_id: message.fetch("message_id"), text: text,
                                  reply_markup: keyboard, parse_mode: "HTML", link_preview_options: NO_LINK_PREVIEW)
    rescue TelegramAPI::Error => error
      raise unless error.message.match?(/message (?:to edit not found|can't be edited)/)

      write(message, text, keyboard)
    end

    def answer(callback, text = nil)
      @telegram.answer_callback_query(callback_query_id: callback.fetch("id"), text: text)
    rescue TelegramAPI::Error => error
      # Telegram takes an answer for a short while only; the screen is right without it.
      warn "paper game button was not answered (#{error.class})"
    end
  end
end
