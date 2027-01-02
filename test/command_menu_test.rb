# frozen_string_literal: true

require_relative "test_helper"
require "zero_x_da/market/telegram_bot/bot_lead_watch"
require "zero_x_da/market/telegram_bot/bot"
require "zero_x_da/market/telegram_bot/command_menu"

class CommandMenuTest < Minitest::Test
  Bot = ZeroXDA::Market::TelegramBot::Bot
  CommandMenu = ZeroXDA::Market::TelegramBot::CommandMenu

  def test_unauthorized_menu_uses_authorization_icon
    assert_equal [
      { command: "start", description: "🔐 авторизація" }
    ], CommandMenu.start(locale: "uk_UA")
  end

  def test_admin_menu_keeps_four_footer_commands_last
    menu = CommandMenu.admin(locale: "uk_UA")

    assert_equal %w[
      buy apply_prices apply_price rates set_rate ready status servers users set_admin
    ], menu.map { |item| item.fetch(:command) }
    assert_equal %w[status servers users set_admin], menu.last(4).map { |item| item.fetch(:command) }
  end

  def test_a_broker_gets_the_trader_watch_commands_only_where_it_is_available
    names = ->(menu) { menu.map { |item| item.fetch(:command) } }
    broker = { "attributes" => { "role" => "broker" } }
    admin = { "attributes" => { "role" => "admin" } }
    client = { "attributes" => { "role" => "client" } }

    assert_equal %w[buy status ready play watch_list trades bank budget simulate legend], names.call(CommandMenu.for_user(broker, locale: "en_US", watch: true))
    assert_equal %w[buy status ready], names.call(CommandMenu.for_user(broker, locale: "en_US"))
    assert_equal %w[buy play watch_list trades], names.call(CommandMenu.for_user(admin, locale: "en_US", watch: true)).first(4)
    refute_includes names.call(CommandMenu.for_user(admin, locale: "en_US")), "watch"
    assert_equal CommandMenu.client, CommandMenu.for_user(client, locale: "en_US", watch: true)
  end

  def test_the_bot_advertises_the_watch_commands_to_a_broker_only_with_trader_watch_configured
    broker = { "attributes" => { "role" => "broker", "locale" => "uk_UA" } }
    advertised = lambda do |bot_options, payments: false|
      telegram = FakeTelegramAPI.new
      bot = build_bot(telegram: telegram, **bot_options)
      if payments
        terms = Struct.new(:text) { def command_description(locale:) = "terms" }.new
        bot.instance_variable_set(:@payments, Object.new)
        bot.instance_variable_set(:@payment_terms, terms)
      end
      bot.send(:sync_commands, 9, broker)
      telegram.command_sets.last.fetch(:commands).map { |item| item.fetch(:command) }
    end

    [false, true].each do |payments|
      assert_includes advertised.call({ lead_watch: Object.new }, payments: payments), "watch_list"
      refute_includes advertised.call({}, payments: payments), "watch_list", "no Trading Lab integration, no Watch commands (payments: #{payments})"
      refute_includes advertised.call({}, payments: payments), "watch"
      refute_includes advertised.call({}, payments: payments), "bank"
    end
  end

  def test_every_menu_command_is_supported_by_the_dispatcher
    menu_commands = [
      *CommandMenu.start,
      *CommandMenu.client,
      *CommandMenu.broker,
      *CommandMenu.admin(watch: true)
    ].map { |item| "/#{item.fetch(:command)}" }.uniq.sort
    dispatcher_commands = (Bot::SUPPORTED_COMMANDS + ["/ready", "/play", "/watch_list", "/trades", "/bank", "/budget", "/simulate", "/legend"]).uniq.sort

    assert_equal menu_commands, dispatcher_commands
    assert_includes dispatcher_commands, "/ready"
    assert_includes dispatcher_commands, "/set_admin"
    refute_includes dispatcher_commands, "/setadmin"
  end

  def test_status_ready_and_servers_delete_only_the_incoming_command
    %w[status ready servers].each_with_index do |name, index|
      telegram = FakeTelegramAPI.new
      bot = build_bot(telegram: telegram)
      message_id = 600 + index

      bot.handle(update(command: "/#{name}", message_id: message_id))

      assert_equal [{ chat_id: 990, message_id: message_id }], telegram.deleted_messages, name
      telegram.messages.each do |message|
        refute_includes(
          telegram.deleted_messages,
          { chat_id: message.fetch(:chat_id), message_id: message.fetch("message_id") },
          name
        )
      end
      next if name == "ready"

      expected_callback = name == "status" ? "s:a" : "s:s"
      assert_equal(
        expected_callback,
        telegram.messages.last.dig(:reply_markup, :inline_keyboard, 0, 0, :callback_data),
        name
      )
    end
  end

  def test_ready_checks_authenticated_core_and_reports_both_runtime_boundaries
    market = FakeMarketAPI.new
    telegram = FakeTelegramAPI.new
    bot = build_bot(market: market, telegram: telegram)

    bot.handle(update(command: "/ready", message_id: 650))

    assert_equal 1, market.requests.length
    assert_equal 1, market.health_requests
    assert_equal "✅ ready\n✅ Market core\n✅ Client bot", telegram.messages.last.fetch(:text)
    assert_includes telegram.command_sets.last.fetch(:commands).map { |item| item.fetch(:command) }, "ready"
  end

  def test_users_and_work_commands_remain_visible
    %w[users set_admin apply_prices apply_price rates set_rate buy].each_with_index do |name, index|
      telegram = FakeTelegramAPI.new
      bot = build_bot(telegram: telegram)
      message_id = 700 + index

      bot.handle(update(command: command_for(name), message_id: message_id))

      refute_includes telegram.deleted_messages, { chat_id: 990, message_id: message_id }, name
    end
  end

  def test_client_menu_keeps_buy_status_and_ready
    assert_equal %w[buy status ready], CommandMenu.client(locale: "uk_UA").map { |item| item.fetch(:command) }
    assert_equal "✅ готовність", CommandMenu.client(locale: "uk_UA").last.fetch(:description)
  end

  private

  def build_bot(market: FakeMarketAPI.new, telegram:, status_message_ttl: 0, **options)
    ZeroXDA::Market::TelegramBot::Bot.new(
      market_api: market,
      telegram_api: telegram,
      status_message_ttl: status_message_ttl,
      **options
    )
  end

  def command_for(name)
    case name
    when "set_admin" then "/set_admin 88"
    when "apply_price" then "/apply_price premium_6m 7.45"
    when "set_rate" then "/set_rate EUR 1.16"
    else "/#{name}"
    end
  end

  def update(command:, language_code: "uk", message_id:)
    {
      "message" => {
        "message_id" => message_id,
        "text" => command,
        "from" => {
          "id" => 99,
          "username" => "zero",
          "first_name" => "Sasha",
          "language_code" => language_code
        },
        "chat" => { "id" => 990, "type" => "private" }
      }
    }
  end
end
