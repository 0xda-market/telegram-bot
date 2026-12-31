# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org
# SPDX-License-Identifier: MIT

require_relative "test_helper"
require "zero_x_da/market/telegram_bot/live_spot"

class LiveSpotTest < Minitest::Test
  Bot = ZeroXDA::Market::TelegramBot

  def setup
    @messages = []
    messages = @messages
    telegram = Object.new
    telegram.define_singleton_method(:send_message) { |**args| messages << args }
    @users = []
    market = Struct.new(:active_users).new(@users)
    @live = Bot::LiveSpot.new(chat: "34", socket: "/example", telegram: telegram, market: market)
    @calls = []
    calls = @calls
    @live.define_singleton_method(:rpc) do |body|
      calls << body
      { "id" => "order", "message" => "filled", "summary" => "BUY", "code" => "014567" }
    end
  end

  def test_only_owner_can_request_preview_and_code_stays_in_chat
    body = { "action" => "buy", "amount" => "10" }
    assert_raises(Bot::PurchaseFlow::AccessDenied) { @live.request(35, body) }
    assert_raises(ArgumentError) { @live.request(34, body.merge("chat" => "45")) }
    assert_raises(ArgumentError) { @live.request(34, { "action" => "poll" }) }
    assert_empty @calls
    refute @live.request(34, body).key?("code")
    assert_equal 34, @messages.first[:chat_id]
    assert_includes @messages.first[:text], "014567"
  end

  def test_stop_and_release_take_no_amount_and_their_codes_stay_in_chat
    assert_raises(ArgumentError) { @live.request(34, { "action" => "release" }) }
    %w[stop release].each do |action|
      @calls.clear
      assert_raises(ArgumentError) { @live.request(34, { "action" => action, "amount" => "10" }) }
      assert_empty @calls
      body = { "action" => action }
      body["id"] = "order" if action == "release"
      refute @live.request(34, body).key?("code")
      assert_equal body, @calls.last
      assert_includes @messages.last[:text], "014567"
    end
    assert_equal 2, @messages.size
  end

  def test_ack_only_after_delivery_to_active_admin
    @live.deliver
    assert_empty @messages
    assert_equal [{ "action" => "poll", "authorized" => false }], @calls
    @users << { "attributes" => { "telegram_user_id" => 34, "role" => "admin", "status" => "active" } }
    @live.deliver
    assert_equal true, @calls[1]["authorized"]
    assert_includes @messages.first[:text], "filled"
    assert_equal({ "action" => "ack", "id" => "order" }, @calls.last)
  end
end
