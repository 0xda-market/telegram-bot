# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org
# SPDX-License-Identifier: MIT

require "socket"
require "timeout"
require "json"
require_relative "namespace"
require_relative "purchase_flow"
require_relative "trading_lab_api"

module ZeroXDA::Market::TelegramBot
  class LiveSpot
    FIELDS = { "wallet" => [], "fund" => ["amount"], "buy" => ["amount"],
               "sell" => ["amount"], "stop" => [], "release" => ["id"], "confirm" => %w[code id] }.freeze

    def initialize(chat:, socket:, telegram:, market:)
      raise ArgumentError unless chat.match?(/\A[1-9]\d{1,17}\z/) && socket.start_with?("/")
      @chat, @socket, @telegram, @market = chat, socket, telegram, market
    end

    def owner?(id) = id.to_s == @chat

    def request(id, body)
      raise PurchaseFlow::AccessDenied, "pilot only" unless id.to_s == @chat

      action = body["action"]
      fields = FIELDS[action]
      unless fields && body.keys.sort == (fields + ["action"]).sort &&
             fields.all? { |key| body[key].is_a?(String) && body[key].bytesize <= 32 }
        raise ArgumentError, "invalid live request"
      end
      begin
        result = rpc(body)
        if %w[fund buy sell stop release].include?(action)
          code = result.delete("code")
          notify("#{result.fetch('summary')}\nКод на 60 с · #{code}\nВведіть лише в Mini App, якщо ви створили запит.")
        end
        result
      rescue StandardError
        raise TradingLabAPI::Error, "live status unavailable"
      end
    end

    def deliver
      authorized = @market.active_users.any? do |user|
        attrs = user.fetch("attributes")
        attrs["role"] == "admin" && attrs["status"] == "active" && attrs["telegram_user_id"].to_s == @chat
      end
      event = rpc("action" => "poll", "authorized" => authorized)
      return if !authorized || event.empty?

      notify(event.fetch("message"))
      rpc("action" => "ack", "id" => event.fetch("id"))
    end

    def start
      Thread.new do
        loop do
          begin
            deliver
          rescue StandardError
            warn "Live OKX notifications unavailable"
          end
          sleep 10
        end
      end
      self
    end

    private

    def notify(text)
      @telegram.send_message(chat_id: @chat.to_i, text: "OKX LIVE · #{@chat}\n#{text}")
    end

    def rpc(body)
      Timeout.timeout(25) do
        UNIXSocket.open(@socket) do |io|
          io.puts(JSON.generate(body.merge("chat" => @chat)))
          JSON.parse(io.gets.to_s).fetch("data")
        end
      end
    end
  end
end
