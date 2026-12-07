# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require_relative "../lib/zero_x_da/market/telegram_bot/close_digest"

class CloseDigestTest < Minitest::Test
  DigestView = ZeroXDA::Market::TelegramBot::CloseDigest
  class Telegram
    attr_reader :messages
    def initialize = @messages = {}
    def send_message(chat_id:, text:, **)
      id = @messages.size + 1
      @messages[[chat_id, id]] = text
      { "message_id" => id }
    end
    def edit_message_text(chat_id:, message_id:, text:, **) = @messages[[chat_id, message_id]] = text
    def delete_message(chat_id:, message_id:) = @messages.delete([chat_id, message_id])
  end

  def deliver(view, chat, ref, entry)
    payload = { "venue" => "OKX", "trader_code" => "123400", "instrument" => "BTC-USDT-SWAP", "side" => "short",
                "stake" => { "open_price" => entry, "leverage" => "100" }, "exchange_closed_at" => "2026-12-07T10:38:00Z",
                "close_price" => "47606.4", "follower_return" => "0.01" }
    view.with_close(chat, ref, payload) { view.deliver(chat, ref, "Detail #{ref}") }
  end

  def test_retries_and_restarts_keep_each_entry_once_and_chats_separate
    telegram = Telegram.new
    Dir.mktmpdir do |dir|
      view = DigestView.new(telegram: telegram, directory: dir)
      id = deliver(view, 1, "71", "48190")
      view = DigestView.new(telegram: telegram, directory: dir)
      assert_equal id, deliver(view, 1, "72", "47662.8")
      assert_equal id, deliver(view, 1, "72", "47662.8")
      body = telegram.messages.fetch([1, id])
      assert_equal 2, body.scan(/Вхід /).size
      assert_includes body, "48190"
      assert_includes body, "47662.8"
      deliver(view, 2, "73", "48000")
      assert_equal 2, telegram.messages.size
      view.press(1, id, "details", "71")
      assert_equal "Detail 71\n\nDetail 72", telegram.messages.fetch([1, id])
      view.press(1, id, "hide", "71")
      assert_equal id, deliver(view, 1, "71", "48190")
      assert_equal 1, telegram.messages.size
    end
  end
end
