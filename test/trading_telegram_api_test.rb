# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require_relative "test_helper"
require "zero_x_da/market/telegram_bot/trading_telegram_api"

class TradingTelegramAPITest < Minitest::Test
  class Client < ZeroXDA::Market::TelegramBot::TradingTelegramAPI
    attr_reader :calls
    attr_accessor :failure, :offline

    def initialize(pack: "Animated")
      super(token: "test", pack: pack)
      @calls = []
    end

    def post(method, payload, **_timeouts)
      @calls << [method, payload]
      if method == "getStickerSet"
        raise Error, "timeout" if offline

        return { "sticker_type" => "custom_emoji", "stickers" => [
          { "emoji" => "🟢", "is_animated" => true, "custom_emoji_id" => "11" },
          { "emoji" => "⚠", "is_video" => true, "custom_emoji_id" => "22" },
          { "emoji" => "🔴", "is_animated" => true, "custom_emoji_id" => "33" },
          { "emoji" => "🟡", "custom_emoji_id" => "44" }
        ] }
      end
      if failure
        error, self.failure = failure, nil
        raise error
      end
      { "message_id" => 9 }
    end
  end

  def setup
    @api = Client.new
  end

  def test_utf16_offsets_edits_replies_and_cache
    text = "🚀 🟢 ⚠️ 🔴 🟡"
    @api.send_tracked_message(chat_id: 1, text: text)
    @api.edit_message_text(chat_id: 1, message_id: 9, text: text)
    @api.send_reply(chat_id: 1, reply_to_message_id: 9, text: text)
    assert_equal %w[getStickerSet sendMessage editMessageText sendMessage], @api.calls.map(&:first)
    @api.calls.drop(1).each do |_, payload|
      assert_equal text, payload[:text]
      assert_equal [[3, 2, "5357186659047714464"], [6, 2, "22"], [9, 2, "5357099110434350881"]], payload.fetch(:entities).map { |e| e.values_at(:offset, :length, :custom_emoji_id) }
    end
    assert_equal 9, @api.calls.last.last.dig(:reply_parameters, :message_id)
  end

  def test_html_and_keyboard
    button = { text: "🟢 Enter", callback_data: "o:follow:7" }.freeze
    @api.send_message(chat_id: 1, text: '<a href="https://t.me/test">A &amp; B</a> 🟢',
                      parse_mode: "HTML", reply_markup: { inline_keyboard: [[button]] })
    payload = @api.calls.last.last
    assert_equal '<a href="https://t.me/test">A &amp; B</a> <tg-emoji emoji-id="5357186659047714464">🟢</tg-emoji>', payload[:text]
    refute payload.key?(:entities)
    assert_equal button.merge(text: "Enter", icon_custom_emoji_id: "5357186659047714464"), payload.dig(:reply_markup, :inline_keyboard, 0, 0)
  end

  def test_red_dot_html_and_button
    @api.send_message(chat_id: 1, text: "🔴 SHORT", parse_mode: "HTML",
                      reply_markup: { inline_keyboard: [[{ text: "🔴 Short", callback_data: "short" }]] })
    payload = @api.calls.last.last
    assert_equal '<tg-emoji emoji-id="5357099110434350881">🔴</tg-emoji> SHORT', payload[:text]
    assert_equal({ text: "Short", callback_data: "short", icon_custom_emoji_id: "5357099110434350881" },
                 payload.dig(:reply_markup, :inline_keyboard, 0, 0))
  end

  def test_korysnosti_result_and_link_icons
    @api.send_message(chat_id: 1, text: "🔀 ✅ ❌ 🔗 ℹ️")
    assert_equal %w[5355169308613812907 5442811002506716493 5440381017384822513 5411131310846518149 5415705360822446110],
                 @api.calls.last.last.fetch(:entities).map { |entity| entity[:custom_emoji_id] }
  end

  def test_link_buttons_are_marked_without_replacing_the_info_icon
    buttons = [{ text: "Trader", url: "https://t.me/example" }, { text: "ℹ️ PnL", url: "https://t.me/example?start=legend_pnl" }]
    @api.send_message(chat_id: 1, text: "Links", reply_markup: { inline_keyboard: [buttons] })
    row = @api.calls.last.last.dig(:reply_markup, :inline_keyboard, 0)
    assert_equal ["5411131310846518149", "5415705360822446110"], row.map { |button| button[:icon_custom_emoji_id] }
    assert_equal buttons.map { |button| button[:url] }, row.map { |button| button[:url] }
    api = Client.new(pack: "")
    api.send_message(chat_id: 1, text: "Links", reply_markup: { inline_keyboard: [buttons] })
    assert_equal ["🔗 Trader", "ℹ️ PnL"], api.calls.last.last.dig(:reply_markup, :inline_keyboard, 0).map { |button| button[:text] }
  end

  def test_empty_pack_keeps_unicode
    api = Client.new(pack: "")
    api.send_message(chat_id: 1, text: "🟢 🔴")
    assert_equal [["sendMessage", { chat_id: 1, text: "🟢 🔴" }]], api.calls
  end

  def test_rejection_restores_original_payload_and_cools_down
    @api.failure = Client::Error.new("CUSTOM_EMOJI_INVALID", status: 400)
    options = { chat_id: 1, text: "🟢", reply_markup: { inline_keyboard: [[{ text: "🟢 Go", callback_data: "go" }]] } }
    2.times { @api.send_message(**options) }
    assert_equal 4, @api.calls.size
    assert_equal [options, options], @api.calls.last(2).map(&:last)
  end

  def test_lookup_failure_never_blocks_delivery
    @api.offline = true
    2.times { @api.send_message(chat_id: 1, text: "🟢") }
    assert_equal %w[getStickerSet sendMessage sendMessage], @api.calls.map(&:first)
    refute @api.calls.last.last.key?(:entities)
  end

  def test_unknown_outcome_never_replays
    @api.failure = Client::Error.new("timeout")
    assert_raises(Client::Error) { @api.send_message(chat_id: 1, text: "🟢") }
    assert_equal 2, @api.calls.size
  end

  def test_a_widget_update_keeps_its_data_when_the_caption_is_unchanged
    @api.update_btc_widget(1, 9, "{}", "BTC")
    assert_equal %w[editMessageWidgetData editMessageCaption], @api.calls.map(&:first)

    api = Class.new(Client) do
      def post(method, payload, **)
        super
        raise Client::Error.new("Bad Request: message is not modified", status: 400) if method == "editMessageCaption"
      end
    end.new
    assert api.update_btc_widget(1, 9, "{}", "BTC")
    other = Class.new(Client) do
      def post(method, payload, **)
        super
        raise Client::Error.new("Bad Request: message to edit not found", status: 400) if method == "editMessageCaption"
      end
    end.new
    assert_raises(Client::Error) { other.update_btc_widget(1, 9, "{}", "BTC") }
  end
end
