# frozen_string_literal: true

# © 2026 aiaiaiai · aiaiaiai.org

module PrismBot
  module Channels
    module Telegram
      # Chat messages with standard Telegram IDs. The caller owns its bindings and serializes
      # updates to each binding. Ephemeral messages use a different provider API.
      class MessageLifecycle
        def initialize(telegram:, delivery_error:, logger:)
          @telegram = telegram
          @delivery_error = delivery_error
          @logger = logger
        end

        # Send first so a failed replacement leaves the last visible response intact.
        def replace(chat_id:, previous_id:, text:, reply_markup: nil)
          current_id = send_tracked(chat_id:, text:, reply_markup:)
          remove(chat_id:, message_id: previous_id) if previous_id
          current_id
        end

        def upsert(chat_id:, message_id:, text:)
          return message_id if message_id && edit(chat_id:, message_id:, text:)

          send_tracked(chat_id:, text:)
        end

        # Returns false only if Telegram says that the message is gone.
        def edit(chat_id:, message_id:, text:, reply_markup: nil)
          @telegram.edit_message_text(chat_id:, message_id:, text:, reply_markup:) != false
        rescue @delivery_error => error
          return false if error.message.include?("message to edit not found")

          raise
        end

        # Call only after handling a command, and only for a normal private message.
        def clear_command(message)
          chat = message.fetch("chat")
          message_id = message["message_id"]
          return unless chat["type"] == "private" && chat["id"] == message.dig("from", "id")
          return unless message_id.is_a?(Integer) && message_id.positive?

          remove(chat_id: chat.fetch("id"), message_id:)
        end

        private

        def send_tracked(chat_id:, text:, reply_markup: nil)
          @telegram.send_tracked_message(chat_id:, text:, reply_markup:).fetch("message_id")
        end

        def remove(chat_id:, message_id:)
          @telegram.delete_message(chat_id:, message_id:)
        rescue @delivery_error => error
          @logger&.warn("Telegram message cleanup failed (#{error.class})")
        end
      end
    end
  end
end
