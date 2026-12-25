# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require "minitest/autorun"
require "tmpdir"
require "socket"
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

  def test_preview_uses_authorized_opening_and_exact_timestamp
    bot = Object.new
    lab = Object.new
    def lab.watch_owner_reference(id) = "owner-#{id}"
    def lab.opening_status(owner:, id:)
      raise unless owner == "owner-me" && id == "19"

      { "status" => "open", "sub_position_id" => "778", "side" => "long",
        "timeline" => [{ "kind" => "opened", "at" => "2026-01-01T00:00:00.123Z",
                         "observed_at" => "2026-01-01T00:00:01.456Z" }] }
    end
    bot.instance_variable_set(:@demo_lab, lab)
    def bot.answer_callback(_) = nil
    def bot.authenticate_callback_user(_) = { "id" => "me", "attributes" => { "status" => "active" } }
    def bot.send_message(_chat, _text, reply_markup:) = reply_markup
    bot.extend(Demo::Commands)
    def bot.demo_amount_picker = ZeroXDA::Market::TelegramBot::AmountPicker.new(route: "od", presets: %w[5 10 20], minimum: 500, maximum: 2000, secret: "test")
    expected_margins = %w[20 7.5]
    capture = lambda do |action, **req|
      assert_equal "preview", action
      assert_equal "778", req[:signal]["sub_position_id"]
      assert_equal "1767225600123", req[:signal]["opened"]
      assert_equal expected_margins.shift, req[:margin]
      { "id" => "test", "opened" => "1767225600123" }
    end
    Demo.stub(:allowed?, true) do
      Demo.stub(:rpc, capture) do
        keys = bot.handle("callback_query" => {
          "from" => { "id" => 1 }, "data" => "od:preview:19:20",
          "message" => { "chat" => { "id" => 1, "type" => "private" } }
        })
        assert_equal "od:approve:test", keys[:inline_keyboard][0][0][:callback_data]
        prompt = bot.demo_amount_picker.request(ref: "19", actor: 1, text: "Amount", placeholder: "7.50")
        def bot.authenticate_user(msg) = authenticate_callback_user(msg)
        keys = bot.handle("message" => {
          "from" => { "id" => 1 }, "chat" => { "id" => 1, "type" => "private" }, "text" => "7,50",
          "reply_to_message" => { "from" => { "is_bot" => true }, "text" => prompt[:text] }
        })
        assert_equal "od:approve:test", keys[:inline_keyboard][0][0][:callback_data]
        assert_empty expected_margins
      end
    end
  end

  def test_pilot_is_hidden_once_the_worker_stops_listening
    Dir.mktmpdir do |dir|
      socket = File.join(dir, "worker.sock")
      server = UNIXServer.new(socket)
      File.write("#{socket}.chat", "123")
      env = { "DEPLOY_ENV" => "production", "OKX_DEMO_SOCKET" => socket, "OKX_DEMO_CHAT" => nil }
      previous = env.keys.to_h { |key| [key, ENV[key]] }
      env.each { |key, value| ENV[key] = value }
      assert Demo.allowed?(123)
      server.close # A killed worker: both files stay, nobody accepts.
      assert File.socket?(socket)
      refute Demo.enabled?
    ensure
      previous&.each { |key, value| ENV[key] = value }
    end
  end

  def test_demo_receipt
    text = Demo.card("opened" => "1712345600000", "net" => "0.17", "state" => "flat")
    assert_includes text, "OKX DEMO"
    assert_includes text, "0.17 USDT"
  end
end
