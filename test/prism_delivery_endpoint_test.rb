# frozen_string_literal: true

require_relative "test_helper"
require "tmpdir"
require "zero_x_da/market/telegram_bot/prism_delivery_endpoint"
require "zero_x_da/market/telegram_bot/position_cards"

class PrismDeliveryEndpointTest < Minitest::Test
  Bot = ZeroXDA::Market::TelegramBot
  SECRET = "prism-delivery-secret"
  KEY = "a" * 64

  class FakeTelegram
    attr_reader :sent
    attr_accessor :failure, :edit_failure

    def initialize
      @sent = []
    end

    attr_reader :markups

    attr_reader :edits

    attr_reader :previews

    def edit_message_text(chat_id:, message_id:, text:, reply_markup: nil, link_preview_options: nil)
      raise @edit_failure if @edit_failure

      (@previews ||= []) << link_preview_options
      (@edits ||= []) << [chat_id, message_id, text, reply_markup]
      true
    end

    attr_reader :reply_to

    attr_accessor :reply_failure

    def send_reply(chat_id:, text:, reply_to_message_id:, reply_markup: nil)
      raise @reply_failure if @reply_failure

      @reply_to = reply_to_message_id
      send_message(chat_id: chat_id, text: text, reply_markup: reply_markup)
    end

    def send_message(chat_id:, text:, reply_markup: nil, link_preview_options: nil)
      raise Bot::TelegramAPI::Error, @failure if @failure

      (@previews ||= []) << link_preview_options

      (@markups ||= []) << reply_markup
      @sent << [chat_id, text]
      { "message_id" => 700 + @sent.size }
    end
  end

  def setup
    @telegram = FakeTelegram.new
    inner = ->(_env) { [404, {}, ["inner"]] }
    @client = Rack::MockRequest.new(Bot::PrismDeliveryEndpoint.new(app: inner, telegram_api: @telegram, secret: SECRET, logger: nil))
  end

  def deliver(body = {}, secret: SECRET, type: "application/json")
    document = { "chat_id" => 42, "message_thread_id" => nil, "text" => "Trading Lab · Паперове спостереження", "idempotency_key" => KEY }.merge(body)
    @client.post("/api/v1/delivery", "CONTENT_TYPE" => type, "HTTP_X_PRISM_BOT_DELIVERY_SECRET" => secret,
                                     input: JSON.generate(document.merge(body)))
  end

  def json(response) = JSON.parse(response.body)

  def test_sends_the_rendered_text_and_answers_with_the_message_id
    response = deliver
    assert_equal 200, response.status
    assert_equal({ "status" => "ok", "delivery" => { "idempotency_key" => KEY, "provider_message_id" => 701 } }, json(response))
    assert_equal [[42, "Trading Lab · Паперове спостереження"]], @telegram.sent
  end

  def test_a_picture_is_shown_above_the_plain_text_as_a_link_preview
    url = "https://static.example.com/cdn/users/headimages/20261205/a7c73d48"
    assert_equal 200, deliver({ "preview_url" => url }).status
    assert_equal [{ url: url, show_above_text: true }], @telegram.previews
  end

  def test_a_delivery_without_a_picture_asks_for_no_preview
    deliver
    assert_equal [nil], @telegram.previews
  end

  def test_a_picture_address_that_is_not_plain_https_refuses_the_delivery
    ["http://static.example.com/a.png", "https://x/ a", "javascript:alert(1)", "https://", 7, "https://#{'a' * 600}.example.com/x"].each do |bad|
      assert_equal 400, deliver({ "preview_url" => bad }).status, bad.inspect
    end
    assert_empty @telegram.instance_variable_get(:@sent)
  end

  def test_a_retry_with_the_same_key_does_not_send_twice
    deliver
    second = deliver
    assert_equal 701, json(second).dig("delivery", "provider_message_id")
    assert_equal 1, @telegram.sent.size
    deliver({ "idempotency_key" => "b" * 64 })
    assert_equal 2, @telegram.sent.size
  end

  def test_refuses_a_wrong_secret_and_other_routes_pass_through
    assert_equal 401, deliver(secret: "nope").status
    assert_equal 401, deliver(secret: "").status
    assert_empty @telegram.sent
    assert_equal "inner", @client.get("/health").body
    assert_equal 405, @client.get("/api/v1/delivery").status
  end

  def test_only_plain_private_messages_are_accepted
    [{ "chat_id" => -100123 }, { "chat_id" => "42" }, { "message_thread_id" => 7 }, { "text" => " " },
     { "text" => "x" * 4097 }, { "idempotency_key" => "short" }, { "edit_message_id" => 0 }, { "edit_message_id" => "5" }, { "pin" => true }].each do |change|
      response = deliver(change)
      assert_equal 400, response.status, change.inspect
      assert_equal "bot.delivery.invalid_request", json(response).dig("error", "code")
    end
    assert_equal 415, deliver(type: "text/plain").status
    assert_empty @telegram.sent
  end

  def test_maps_telegram_failures_to_what_hub_can_act_on
    @telegram.failure = "Too Many Requests: retry after 7"
    limited = deliver
    assert_equal 429, limited.status
    assert_equal 7, json(limited).dig("error", "retry_after_seconds")

    @telegram.failure = "Forbidden: bot was blocked by the user"
    assert_equal ["bot.telegram.recipient_unavailable", 400], [json(deliver).dig("error", "code"), deliver.status]

    @telegram.failure = "Telegram API request failed: execution expired"
    assert_equal 502, deliver.status

    @telegram.failure = nil
    assert_equal 200, deliver.status, "a failed attempt is not remembered as sent"
    assert_equal 1, @telegram.sent.size
  end
  def test_an_offer_is_drawn_as_a_button_that_carries_the_offer_and_its_reference_back
    response = deliver({ "offers" => [{ "id" => "follow", "ref" => "42" }] })

    assert_equal 200, response.status
    assert_equal [{ inline_keyboard: [[{ text: "✅ Працюємо", callback_data: "o:follow:42" }]] }], @telegram.markups
    assert_operator "o:follow:42".bytesize, :<=, 64
  end

  def test_a_delivery_without_offers_has_no_keyboard
    deliver
    assert_equal [nil], @telegram.markups
  end

  def test_an_offer_this_bot_cannot_draw_refuses_the_whole_delivery
    [[{ "id" => "follow", "ref" => "x y" }], [{ "id" => "bogus", "ref" => "1" }], [{ "id" => "follow" }], "follow",
     Array.new(5) { { "id" => "follow", "ref" => "1" } }, [{ "id" => "follow", "ref" => "1", "extra" => 1 }]].each do |bad|
      assert_equal 400, deliver({ "offers" => bad }).status, bad.inspect
    end
    assert_empty @telegram.sent
  end
  def card_client(cards)
    inner = ->(_env) { [404, {}, ["inner"]] }
    Rack::MockRequest.new(Bot::PrismDeliveryEndpoint.new(app: inner, telegram_api: @telegram, secret: SECRET, logger: nil, cards: cards))
  end

  def post(client, document)
    base = { "chat_id" => 42, "message_thread_id" => nil, "text" => "⏹ LONG BTC · трейдер закрив", "idempotency_key" => KEY }
    client.post("/api/v1/delivery", "CONTENT_TYPE" => "application/json", "HTTP_X_PRISM_BOT_DELIVERY_SECRET" => SECRET,
                                    input: JSON.generate(base.merge(document)))
  end

  # A stand-in for TraderTrades: waiting to replace message 55 in chat 42.
  class WaitingPage
    attr_reader :delivered

    def initialize = @delivered = []
    def draws?(offers) = !offers.empty? && offers.all? { |offer| offer["id"].start_with?("trades_") }
    def expects_edit?(chat_id, message_id) = chat_id == 42 && message_id == 55

    def deliver(chat_id, text, offers, edit)
      raise Bot::TraderTrades::Unexpected unless edit.nil? || edit == 55

      @delivered << [chat_id, text, offers, edit]
      edit || 77
    end
  end

  def test_a_trades_page_and_its_buttons_go_to_trader_trades_and_only_the_awaited_page_may_be_replaced
    page = WaitingPage.new
    client = Rack::MockRequest.new(Bot::PrismDeliveryEndpoint.new(app: ->(_env) { [404, {}, []] }, telegram_api: @telegram, secret: SECRET,
                                                                 logger: nil, trader_trades: page))
    offers = [{ "id" => "trades_more", "ref" => "123" }, { "id" => "trades_refresh", "ref" => "123" }]
    response = post(client, "text" => "📋 Угоди", "offers" => offers, "edit_message_id" => 55)
    assert_equal [200, 55], [response.status, json(response).dig("delivery", "provider_message_id")]
    assert_equal [[42, "📋 Угоди", offers, 55]], page.delivered
    assert_nil @telegram.edits, "the page draws its own buttons"

    assert_equal 400, post(client, "offers" => offers, "edit_message_id" => 56, "idempotency_key" => "b" * 64).status
    assert_equal 400, post(Rack::MockRequest.new(Bot::PrismDeliveryEndpoint.new(app: ->(_env) { [404, {}, []] }, telegram_api: @telegram,
                                                                                secret: SECRET, logger: nil)),
                           "offers" => offers, "idempotency_key" => "c" * 64).status, "without /trades its buttons are unknown"
  end

  def test_a_close_whose_send_outcome_is_unknown_is_not_retried_by_hub
    digest = Object.new
    def digest.deliver(*) = raise(Bot::CloseDigest::OutcomeUnknown)
    inner = ->(_env) { [404, {}, ["inner"]] }
    client = Rack::MockRequest.new(Bot::PrismDeliveryEndpoint.new(app: inner, telegram_api: @telegram, secret: SECRET, logger: nil,
                                                                  close_digest: digest))
    response = post(client, "offers" => [{ "id" => "close_details", "ref" => "71" }])
    assert_equal 400, response.status, "Hub retries other statuses"
    assert_equal "bot.delivery.outcome_unknown", json(response).dig("error", "code")
  end

  def test_an_edit_changes_a_known_card_of_this_chat_and_keeps_its_id
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 42, ref: "77", message_id: 701)
    response = post(card_client(cards), { "edit_message_id" => 701 })
    assert_equal [200, 701], [response.status, json(response).dig("delivery", "provider_message_id")]
    assert_equal [[42, 701, "⏹ LONG BTC · трейдер закрив", { inline_keyboard: [] }]], @telegram.edits
    assert_empty @telegram.sent, "nothing new is sent"
  end

  def test_the_opening_buttons_speak_the_language_the_person_last_used_in_that_chat
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 42, ref: "70", message_id: 600)
    cards.annotate(42, "70", locale: "en")
    inner = ->(_env) { [404, {}, ["inner"]] }
    client = Rack::MockRequest.new(Bot::PrismDeliveryEndpoint.new(app: inner, telegram_api: @telegram, secret: SECRET, logger: nil, cards: cards))
    document = { "chat_id" => 42, "message_thread_id" => nil, "text" => "🟢 LONG BTC", "idempotency_key" => KEY,
                 "offers" => [{ "id" => "follow", "ref" => "77" }] }
    client.post("/api/v1/delivery", "CONTENT_TYPE" => "application/json", "HTTP_X_PRISM_BOT_DELIVERY_SECRET" => SECRET, input: JSON.generate(document))
    rows = @telegram.markups.first.fetch(:inline_keyboard)
    assert_equal [["📌 Enter"], %w[Follow Hide]], rows.map { |row| row.map { |button| button.fetch(:text) } }
  end

  def test_claimed_close_edits_then_sends_one_reply_even_after_restart
    Dir.mktmpdir do |dir|
      cards = Bot::PositionCards.new(state_dir: dir)
      cards.remember(chat_id: 42, ref: "77", message_id: 701)
      cards.advance(42, "77", from: "offered", to: "closing", replacing: true)
      assert_equal 200, post(card_client(cards), "edit_message_id" => 701).status
      assert_equal 701, @telegram.reply_to
      assert_equal [[42, "⏹ LONG BTC · трейдер закрив"]], @telegram.sent
      assert_equal :sent, cards.find(chat_id: 42, ref: "77")[:close_notice]

      restarted = Bot::PositionCards.new(state_dir: dir)
      assert_equal 200, post(card_client(restarted), "edit_message_id" => 701).status
      restarted.advance(42, "77", from: "closing", to: "done")
      assert_equal 200, post(card_client(restarted), "edit_message_id" => 701).status
      assert_equal 1, @telegram.edits.size
      assert_equal 1, @telegram.sent.size
    end
  end

  def test_claimed_close_keeps_the_card_timeline_under_the_rendered_close
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 42, ref: "77", message_id: 701)
    cards.advance(42, "77", from: "offered", to: "closing", replacing: true)
    calls = []
    closed_card = lambda do |chat_id, ref, text|
      calls << [chat_id, ref]
      "#{text}\n\nХронологія (UTC):\n12:40 · ставка закрита\n12:31 · трейдер відкрив позицію"
    end
    inner = ->(_env) { [404, {}, ["inner"]] }
    client = Rack::MockRequest.new(Bot::PrismDeliveryEndpoint.new(app: inner, telegram_api: @telegram, secret: SECRET, logger: nil,
                                                                  cards: cards, closed_card: closed_card))
    assert_equal 200, post(client, "edit_message_id" => 701).status
    assert_equal [[42, "77"]], calls
    assert_equal "⏹ LONG BTC · трейдер закрив\n\nХронологія (UTC):\n12:40 · ставка закрита\n12:31 · трейдер відкрив позицію",
                 @telegram.edits.last[2]
    assert_equal 701, @telegram.reply_to

    # A retry after the edit landed neither asks Trading Lab again nor edits the card twice.
    assert_equal 200, post(client, "edit_message_id" => 701).status
    assert_equal 1, calls.size
    assert_equal 1, @telegram.edits.size
  end

  def test_missing_claimed_card_is_marked_for_standalone_close_without_a_short_reply
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 42, ref: "77", message_id: 701)
    cards.advance(42, "77", from: "offered", to: "closing", replacing: true)
    @telegram.edit_failure = Bot::TelegramAPI::Error.new("message to edit not found", status: 400)

    assert_equal 502, post(card_client(cards), "edit_message_id" => 701).status
    card = cards.find(chat_id: 42, ref: "77")
    assert_equal "unavailable", card[:state]
    assert_equal :missing, card[:delivery]
    assert_empty @telegram.sent
  end

  def test_rate_limited_close_reply_retries_without_reediting
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 42, ref: "77", message_id: 701)
    cards.advance(42, "77", from: "offered", to: "closing", replacing: true)
    @telegram.reply_failure = Bot::TelegramAPI::Error.new("retry after 1", status: 429)
    assert_equal 429, post(card_client(cards), "edit_message_id" => 701).status
    assert_empty @telegram.sent

    @telegram.reply_failure = nil
    assert_equal 200, post(card_client(cards), "edit_message_id" => 701).status
    assert_equal 1, @telegram.edits.size
    assert_equal 1, @telegram.sent.size
  end

  def test_ambiguous_close_reply_is_not_sent_again
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 42, ref: "77", message_id: 701)
    cards.advance(42, "77", from: "offered", to: "closing", replacing: true)
    @telegram.reply_failure = Bot::TelegramAPI::Error.new("timeout")
    assert_equal 200, post(card_client(cards), "edit_message_id" => 701).status
    assert_equal :unconfirmed, cards.find(chat_id: 42, ref: "77")[:close_notice]

    @telegram.reply_failure = nil
    assert_equal 200, post(card_client(cards), "edit_message_id" => 701).status
    assert_empty @telegram.sent
    assert_equal 1, @telegram.edits.size
  end

  def test_an_edit_of_a_message_that_is_not_a_card_of_this_chat_is_refused
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 7, ref: "77", message_id: 701)
    assert_equal 400, post(card_client(cards), { "edit_message_id" => 701 }).status, "another chat's card"
    assert_equal 400, post(card_client(cards), { "edit_message_id" => 999 }).status, "an unknown message"
    assert_equal 400, deliver({ "edit_message_id" => 701 }).status, "a bot without cards edits nothing"
    assert_nil @telegram.edits
  end

  def test_the_message_an_offer_rides_on_is_remembered_as_the_card_of_that_opening
    cards = Bot::PositionCards.new
    inner = ->(_env) { [404, {}, ["inner"]] }
    client = Rack::MockRequest.new(Bot::PrismDeliveryEndpoint.new(app: inner, telegram_api: @telegram, secret: SECRET, logger: nil, cards: cards))
    document = { "chat_id" => 42, "message_thread_id" => nil, "text" => "🟢 LONG BTC", "idempotency_key" => KEY,
                 "offers" => [{ "id" => "follow", "ref" => "77" }] }
    client.post("/api/v1/delivery", "CONTENT_TYPE" => "application/json", "HTTP_X_PRISM_BOT_DELIVERY_SECRET" => SECRET, input: JSON.generate(document))
    assert_equal({ message_id: 701, state: "offered", opening_text: "🟢 LONG BTC" }, cards.find(chat_id: 42, ref: "77"))
    entry, actions = @telegram.markups.first.fetch(:inline_keyboard)
    assert_equal [{ text: "📌 Зайти", callback_data: "o:paper_entry:77" }], entry
    assert_equal %w[Підписатися Сховати], actions.map { |button| button.fetch(:text) }
    assert_equal %w[o:watch:77 o:hide:77], actions.map { |button| button.fetch(:callback_data) }

    retry_document = document.merge("idempotency_key" => "b" * 64)
    restarted = Rack::MockRequest.new(Bot::PrismDeliveryEndpoint.new(app: inner, telegram_api: @telegram, secret: SECRET, logger: nil, cards: cards))
    response = restarted.post("/api/v1/delivery", "CONTENT_TYPE" => "application/json",
                              "HTTP_X_PRISM_BOT_DELIVERY_SECRET" => SECRET, input: JSON.generate(retry_document))
    assert_equal 701, json(response).dig("delivery", "provider_message_id")
    assert_equal 1, @telegram.sent.size
  end
end
