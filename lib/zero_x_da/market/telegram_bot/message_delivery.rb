# frozen_string_literal: true
# © 2027 aiaiaiai · aiaiaiai.org

require "cgi"
require "net/http"
require "openssl"
require_relative "namespace"
require_relative "telegram_api"

module ZeroXDA::Market::TelegramBot
  # Sends a message nobody is waiting for and says whether to try it again, for the threads that tell news.
  class MessageDelivery
    # Telegram never got such a request. After any other failure without an answer it may have.
    UNSENT = [Net::OpenTimeout, Errno::ECONNREFUSED, Errno::EHOSTUNREACH, Errno::ENETUNREACH].freeze

    # `subject` names the news in the log.
    def initialize(telegram_api, subject)
      @telegram = telegram_api
      @subject = subject
    end

    # The sent message; an empty one when it never will arrive, or may have; nil when it is worth another try.
    def call(**message)
      deliver(message)
    rescue TelegramAPI::Error => error
      warn "#{@subject} message failed (#{error.class}, #{error.status || 'no answer'})"
      # Telegram asks to wait with 429 and has its own trouble with 5xx. A closed chat stays closed.
      later = error.status ? error.status == 429 || error.status >= 500 : UNSENT.any? { |kind| error.cause.is_a?(kind) }
      later ? nil : {}
    rescue OpenSSL::SSL::SSLError => error
      warn "#{@subject} message failed (#{error.class})"
      # A handshake fails before the message leaves. Later on only the answer is missing.
      error.message.start_with?("SSL_connect") ? nil : {}
    end

    private

    def deliver(message)
      @telegram.send_message(**message, parse_mode: "HTML") || {}
    rescue TelegramAPI::Error => error
      raise unless error.message.include?("can't parse entities")

      # The words are complete without the markup.
      warn "Telegram refused the markup of a #{@subject} message"
      @telegram.send_message(**message, text: CGI.unescapeHTML(message.fetch(:text).gsub(/<[^>]+>/, ""))) || {}
    end
  end
end
