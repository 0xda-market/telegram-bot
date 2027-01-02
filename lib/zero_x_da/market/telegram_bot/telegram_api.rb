# frozen_string_literal: true

require_relative "namespace"

require "json"
require "net/http"
require "timeout"
require "uri"

module ZeroXDA::Market::TelegramBot
  class TelegramAPI
    MAX_TEXT_CHARS = 4096

    class Error < StandardError
      # The HTTP status Telegram answered with; nil when no answer arrived, so the outcome is unknown.
      # `retry_after` is how many seconds Telegram asks to wait, or nil when it does not.
      attr_reader :status, :retry_after

      def initialize(message = nil, status: nil, retry_after: nil)
        @status = status
        @retry_after = retry_after
        super(message)
      end

      def chat_unavailable?
        @status == 403 || (@status == 400 && message.include?("chat not found"))
      end
    end

    def initialize(token:)
      raise ArgumentError, "Telegram token must not be empty" if token.to_s.empty?

      @base_url = URI("https://api.telegram.org/bot#{token}/")
    end

    def get_me
      post("getMe", {})
    end

    def get_webhook_info
      post("getWebhookInfo", {})
    end

    def send_message(chat_id:, text:, reply_markup: nil, parse_mode: nil, link_preview_options: nil)
      payload = { chat_id: chat_id, text: text }
      payload[:link_preview_options] = link_preview_options if link_preview_options
      payload[:reply_markup] = reply_markup if reply_markup
      payload[:parse_mode] = parse_mode if parse_mode
      post_text("sendMessage", payload)
    end

    def send_tracked_message(**options) = send_message(**options)

    def edit_message_text(chat_id:, message_id:, text:, reply_markup: nil, parse_mode: nil, link_preview_options: nil)
      payload = { chat_id: chat_id, message_id: message_id, text: text }
      payload[:link_preview_options] = link_preview_options if link_preview_options
      payload[:reply_markup] = reply_markup if reply_markup
      payload[:parse_mode] = parse_mode if parse_mode
      post_text("editMessageText", payload)
    rescue Error => error
      return nil if error.message.include?("message is not modified")

      raise
    end

    # A short message that answers an earlier one and makes a sound, for news an edit cannot announce.
    def send_reply(chat_id:, text:, reply_to_message_id:, reply_markup: nil)
      payload = { chat_id: chat_id, text: text, reply_parameters: { message_id: reply_to_message_id, allow_sending_without_reply: true } }
      payload[:reply_markup] = reply_markup if reply_markup
      post_text("sendMessage", payload)
    end

    def pin_chat_message(chat_id:, message_id:)
      post("pinChatMessage", { chat_id: chat_id, message_id: message_id, disable_notification: true })
    end

    def unpin_chat_message(chat_id:, message_id:)
      post("unpinChatMessage", { chat_id: chat_id, message_id: message_id })
    end

    def answer_callback_query(callback_query_id:, text: nil)
      payload = { callback_query_id: callback_query_id }
      payload[:text] = text if text
      post("answerCallbackQuery", payload)
    end

    def delete_message(chat_id:, message_id:)
      post("deleteMessage", { chat_id: chat_id, message_id: message_id })
    end

    def save_prepared_keyboard_button(user_id:, button:)
      post("savePreparedKeyboardButton", { user_id: user_id, button: button })
    end

    # Telegram Stars invoices for digital goods intentionally omit
    # provider_token. XTR prices must contain exactly one item.
    def create_invoice_link(title:, description:, payload:, amount:)
      stars = Integer(amount)
      raise ArgumentError, "Telegram Stars amount must be a positive integer" unless stars.positive?

      post(
        "createInvoiceLink",
        {
          title: title,
          description: description,
          payload: payload,
          currency: "XTR",
          prices: [{ label: title, amount: stars }]
        }
      )
    rescue TypeError
      raise ArgumentError, "Telegram Stars amount must be a positive integer"
    end

    def answer_pre_checkout_query(pre_checkout_query_id:, ok:, error_message: nil)
      payload = { pre_checkout_query_id: pre_checkout_query_id, ok: !!ok }
      payload[:error_message] = error_message if !ok && error_message
      # Telegram requires this answer within ten seconds. Reserve protocol
      # margin by bounding connection + response time to seven seconds total.
      post("answerPreCheckoutQuery", payload, open_timeout: 2, read_timeout: 5)
    end

    def refund_star_payment(user_id:, telegram_payment_charge_id:)
      post(
        "refundStarPayment",
        {
          user_id: user_id,
          telegram_payment_charge_id: telegram_payment_charge_id
        }
      )
    rescue Error => error
      # Telegram reports an already-refunded charge as an RPC error. Treat that
      # exact condition as success so repeated successful_payment delivery stays
      # operationally idempotent.
      return true if error.message.include?("CHARGE_ALREADY_REFUNDED")

      raise
    end

    def set_webhook(url:, secret_token:)
      post(
        "setWebhook",
        {
          url: url,
          secret_token: secret_token,
          allowed_updates: %w[message callback_query pre_checkout_query],
          drop_pending_updates: false
        }
      )
    end

    def set_commands(commands, scope: nil)
      payload = { commands: commands }
      payload[:scope] = scope if scope
      post("setMyCommands", payload)
    end

    def set_chat_menu_web_app(text:, url:)
      raise ArgumentError, "Telegram menu button text must not be empty" if text.to_s.strip.empty?
      uri = URI(url.to_s)
      raise ArgumentError, "Telegram WebApp URL must use HTTPS" unless uri.is_a?(URI::HTTPS) && uri.host

      post(
        "setChatMenuButton",
        {
          menu_button: {
            type: "web_app",
            text: text.to_s.strip,
            web_app: { url: uri.to_s }
          }
        }
      )
    rescue URI::InvalidURIError
      raise ArgumentError, "Telegram WebApp URL is invalid"
    end

    private

    def post_text(method, payload) = post(method, payload)

    def post(method, payload, open_timeout: 5, read_timeout: 10)
      uri = URI.join(@base_url, method)
      request = Net::HTTP::Post.new(uri)
      request["content-type"] = "application/json"
      request.body = JSON.generate(payload)
      response = Net::HTTP.start(uri.host, uri.port, use_ssl: true) do |http|
        http.open_timeout = open_timeout
        http.read_timeout = read_timeout
        http.request(request)
      end
      document = JSON.parse(response.body)
      unless response.is_a?(Net::HTTPSuccess) && document["ok"]
        raise Error.new(document["description"] || "Telegram API request failed",
                        status: response.code.to_i, retry_after: document.dig("parameters", "retry_after"))
      end

      document["result"]
    rescue JSON::ParserError, IOError, SystemCallError, Timeout::Error => error
      raise Error, "Telegram API request failed: #{error.message}"
    end
  end
end
