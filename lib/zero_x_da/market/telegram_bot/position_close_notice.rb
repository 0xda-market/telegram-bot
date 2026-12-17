# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require_relative "namespace"
require_relative "telegram_api"

module ZeroXDA::Market::TelegramBot
  # A separate short reply is necessary for a Telegram notification. The card is
  # the source of truth; the receipt belongs to its stable opening reference.
  module PositionCloseNotice
    def self.deliver(cards:, telegram:, chat_id:, ref:, text:)
      cards.with_card_lock(chat_id, ref) do
        card = cards.find(chat_id: chat_id, ref: ref)
        return if card[:close_notice]

        # Persist before sending: Telegram has no sendMessage idempotency key.
        # A crash or ambiguous response may lose the notice, but never repeats it.
        cards.annotate(chat_id, ref, close_notice: :attempted)
        begin
          message = telegram.send_reply(chat_id: chat_id, text: text, reply_to_message_id: card.fetch(:message_id))
          cards.annotate(chat_id, ref, close_notice: :sent, close_notice_message_id: message.fetch("message_id"))
        rescue TelegramAPI::Error => error
          if error.status == 429
            # Telegram explicitly refused this send; the next close pass may retry.
            cards.annotate(chat_id, ref, close_notice: nil)
            raise
          end

          cards.annotate(chat_id, ref, close_notice: :unconfirmed)
          warn "Position close notice not confirmed (#{error.status || 'no response'})"
        end
      end
    end
  end
end
