# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org
# SPDX-License-Identifier: MIT

require "minitest/autorun"
require_relative "../lib/zero_x_da/market/telegram_bot/amount_picker"

class AmountPickerTest < Minitest::Test
  Picker = ZeroXDA::Market::TelegramBot::AmountPicker

  def picker(route: "od", secret: "secret", time: 1000)
    Picker.new(route: route, presets: %w[5 10 20], minimum: 500, maximum: 2000,
               secret: secret, clock: -> { time })
  end

  def reply_message(prompt, actor: 12, chat: 12, type: "private", bot: true)
    { "from" => { "id" => actor }, "chat" => { "id" => chat, "type" => type }, "text" => "7,50",
      "reply_to_message" => { "from" => { "is_bot" => bot }, "text" => prompt[:text] } }
  end

  def test_exact_decimal_amounts
    assert_equal "7.5", picker.normalize("7,50")
    assert_equal "5", picker.normalize("005.00")
    assert_equal "20", picker.normalize("20")
    assert_equal "5.01", picker.normalize("5.01")
    %w[0 -5 4.99 20.01 7.123 1e1 NaN Infinity 9999999999].each do |value|
      assert_nil picker.normalize(value), value
    end
  end

  def test_keyboard_addresses_stable_reference
    rows = picker.keyboard(ref: "19", other: "Other", cancel: "Cancel")[:inline_keyboard]
    assert_equal %w[od:preview:19:5 od:preview:19:10 od:preview:19:20], rows.first.map { |button| button[:callback_data] }
    assert_equal %w[od:amount:19 od:cancel_amount:19], rows.last.map { |button| button[:callback_data] }
  end

  def test_prompt_survives_restart_but_not_expiry_or_tampering
    prompt = picker.request(ref: "19", actor: 12, text: "Amount", placeholder: "7.50")
    assert prompt.dig(:reply_markup, :force_reply)
    assert_equal "19", picker(time: 1001).reply_reference(reply_message(prompt))
    assert_nil picker(time: 1601).reply_reference(reply_message(prompt))
    assert_nil picker.reply_reference(reply_message(prompt, actor: 13, chat: 13))
    assert_nil picker.reply_reference(reply_message(prompt, chat: 13))
    assert_nil picker.reply_reference(reply_message(prompt, type: "group"))
    assert_nil picker.reply_reference(reply_message(prompt, bot: false))
    assert_nil picker(secret: "different").reply_reference(reply_message(prompt))
    assert_nil picker(route: "other").reply_reference(reply_message(prompt))
    assert_nil picker.reply_reference(reply_message(prompt.merge(text: prompt[:text].sub(":19:", ":20:"))))
  end
end
