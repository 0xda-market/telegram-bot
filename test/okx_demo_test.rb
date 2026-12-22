# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require "minitest/autorun"
require_relative "../lib/zero_x_da/market/telegram_bot/namespace"
require_relative "../lib/zero_x_da/market/telegram_bot/okx_demo"

class OkxDemoTest < Minitest::Test
  Demo = ZeroXDA::Market::TelegramBot::OkxDemo

  def test_paper_is_independent
    bot = Object.new
    def bot.handle(_) = :paper
    bot.extend(Demo::Commands)
    assert_equal :paper, bot.handle("callback_query" => { "data" => "o:paper_entry:1" })
  end

  def test_private_actor_only
    bot = Object.new.extend(Demo::Commands)
    Demo.stub(:allowed?, true) do
      assert_nil bot.handle("callback_query" => {
        "from" => { "id" => 2 }, "data" => "od:approve:bad",
        "message" => { "chat" => { "id" => 1, "type" => "private" } }
      })
    end
  end

  def test_demo_receipt
    text = Demo.card("opened" => "1712345600000", "net" => "0.17", "state" => "flat")
    assert_includes text, "OKX DEMO"
    assert_includes text, "0.17 USDT"
  end
end
