# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require_relative "namespace"

require "json"
require "rack"
require_relative "telegram_api"
require_relative "position_card_labels"
require_relative "trading_legend"
require_relative "position_close_notice"
require_relative "close_digest"
require_relative "trader_trades"

module ZeroXDA::Market::TelegramBot
  # The Market bot's side of Prism Hub's bot delivery contract (HttpBotDeliveryGateway):
  # `POST /api/v1/delivery` with `x-prism-bot-delivery-secret`. Hub has already verified the
  # private binding and Prism Porter rendered the text; this endpoint only sends it to the chat
  # and answers with Telegram's message id. Only private-chat messages are accepted. Hub may ask to
  # edit a message this bot sent earlier (`edit_message_id`), which keeps one card per position; it
  # never deletes, pins or posts into a group thread here (the bot pins its own cards).
  #
  # A retry with the same idempotency key returns the first message id instead of sending
  # again. The record is kept in memory (one Puma process), so a restart in the middle of a
  # retry can still deliver twice: at least once, never silently lost.
  class PrismDeliveryEndpoint
    PATH = "/api/v1/delivery"
    MAX_BODY_BYTES = 16 * 1024
    MAX_TEXT_CHARS = TelegramAPI::MAX_TEXT_CHARS
    MAX_REMEMBERED = 10_000
    KEYS = %w[chat_id idempotency_key message_thread_id text].freeze
    # Hub may add the actions a person can take on the message. This bot draws one button for each:
    # a press comes back as callback data `o:<offer>:<ref>` (Telegram allows 64 bytes).
    OFFERS_KEY = "offers"
    # Hub may ask to change a message this bot sent earlier instead of sending a new one.
    EDIT_KEY = "edit_message_id"
    # Hub may carry a picture to show above the text, as a link preview of this address. The text
    # stays plain (no parse mode), so nothing in it can be read as markup.
    PREVIEW_KEY = "preview_url"
    PREVIEW_URL = %r{\Ahttps://[a-z0-9][a-z0-9.-]{0,120}/[!-~]{0,380}\z}
    MAX_OFFERS = 4
    OFFER_ID = /\A[a-z][a-z0-9_]{0,31}\z/
    OFFER_REF = /\A[0-9]{1,18}\z/
    OFFER_LABELS = { "follow" => "✅ Працюємо" }.freeze
    IDEMPOTENCY_KEY = /\A[0-9a-f]{64}\z/
    JSON_HEADERS = {
      "content-type" => "application/json; charset=utf-8",
      "cache-control" => "no-store"
    }.freeze
    # Telegram's answers that no retry will change: the person blocked the bot or the chat is gone.
    TERMINAL = /bot was blocked|user is deactivated|chat not found|bot can't initiate|PEER_ID_INVALID/i

    Rejected = Class.new(StandardError)

    def initialize(app:, telegram_api:, secret:, logger: $stdout, cards: nil, close_digest: nil, trader_trades: nil, closed_card: nil, bot_username: nil)
      raise ArgumentError, "Prism delivery secret must not be empty" if secret.to_s.empty?

      @app = app
      @telegram = telegram_api
      @secret = secret.to_s
      @logger = logger
      @cards = cards
      @close_digest = close_digest
      # Pages of /trades: their buttons and the page they replace belong to TraderTrades.
      @trader_trades = trader_trades
      # Adds the card's timeline to the close that replaces an unacted opening (LeadWatchAlerts#closed_card_text).
      @closed_card = closed_card
      @bot_username = bot_username
      @sent = {}
      @lock = Mutex.new
    end

    def call(environment)
      request = Rack::Request.new(environment)
      return @app.call(environment) unless request.path_info == PATH
      return error(405, "bot.delivery.method_not_allowed") unless request.post?
      return error(401, "bot.delivery.unauthorized") unless authorized?(request)
      return error(415, "bot.delivery.unsupported_media_type") unless request.media_type == "application/json"

      body = request.body.read(MAX_BODY_BYTES + 1).to_s
      return error(413, "bot.delivery.payload_too_large") if body.bytesize > MAX_BODY_BYTES

      chat_id, text, key, offers, edit, preview = parse(body)
      message_id = deliver(chat_id, text, key, offers, edit, preview)
      [200, JSON_HEADERS, [JSON.generate("status" => "ok", "delivery" => { "idempotency_key" => key, "provider_message_id" => message_id })]]
    rescue JSON::ParserError, Rejected
      error(400, "bot.delivery.invalid_request")
    rescue CloseDigest::OutcomeUnknown
      # Hub does not retry a 400, so a message that may have arrived is not sent twice.
      error(400, "bot.delivery.outcome_unknown")
    rescue TelegramAPI::Error => failure
      telegram_failure(failure)
    end

    private

    def parse(body)
      document = JSON.parse(body)
      raise Rejected unless document.is_a?(Hash) && (KEYS - document.keys).empty? && (document.keys - KEYS - [OFFERS_KEY, EDIT_KEY, PREVIEW_KEY]).empty?

      chat_id = document["chat_id"]
      text = document["text"]
      key = document["idempotency_key"]
      raise Rejected unless chat_id.is_a?(Integer) && chat_id.positive? && document["message_thread_id"].nil?
      raise Rejected unless text.is_a?(String) && !text.strip.empty? && text.length <= MAX_TEXT_CHARS
      raise Rejected unless key.is_a?(String) && IDEMPOTENCY_KEY.match?(key)

      edit = document[EDIT_KEY]
      raise Rejected unless edit.nil? || (edit.is_a?(Integer) && edit.positive?)
      # Only a message this bot keeps as a position card in this chat may be changed, or the /trades page
      # it is replacing right now; never any other.
      raise Rejected if edit && !@cards&.known_message?(chat_id: chat_id, message_id: edit) && !@trader_trades&.expects_edit?(chat_id, edit)

      preview = document[PREVIEW_KEY]
      raise Rejected unless preview.nil? || (preview.is_a?(String) && PREVIEW_URL.match?(preview))

      [chat_id, text, key, offers(document[OFFERS_KEY]), edit, preview && { url: preview, show_above_text: true }]
    end

    # Each offer must be one this bot can draw and a reference it can carry back; anything else refuses the
    # whole delivery, so a button that could never work is never shown.
    def offers(list)
      return [] if list.nil?

      valid = list.is_a?(Array) && list.size <= MAX_OFFERS && list.all? do |offer|
        offer.is_a?(Hash) && offer.keys.sort == %w[id ref] && OFFER_ID.match?(offer["id"].to_s) && OFFER_REF.match?(offer["ref"].to_s) &&
          (OFFER_LABELS.key?(offer["id"]) || (@close_digest && offer["id"] == "close_details" && list.size == 1))
      end
      valid ||= @trader_trades&.draws?(list) && list.size <= MAX_OFFERS && list.all? { |offer| offer.keys.sort == %w[id ref] && OFFER_REF.match?(offer["ref"].to_s) }
      raise Rejected unless valid

      list
    end

    def keyboard(offers)
      return nil if offers.empty?

      { inline_keyboard: [offers.map { |offer| { text: OFFER_LABELS.fetch(offer["id"]), callback_data: "o:#{offer["id"]}:#{offer["ref"]}" } }] }
    end

    # One delivery at a time, so two retries of one key never both send.
    def deliver(chat_id, text, key, offers, edit, preview = nil)
      return deliver_page(chat_id, text, offers, edit) if @trader_trades&.draws?(offers)

      if offers.first&.fetch("id") == "close_details"
        raise Rejected if edit
        return @close_digest.deliver(chat_id, offers.first.fetch("ref"), text)
      end

      # Do not hold the endpoint's global delivery lock while acquiring the card lock.
      # The close relay can already hold the card lock while Hub calls back to edit.
      if !edit && @cards && offers.size == 1 && offers.first["id"] == "follow"
        ref = offers.first.fetch("ref")
        message_id = deliver_opening(chat_id, ref, text, preview)
        return @lock.synchronize do
          @sent.shift while @sent.size >= MAX_REMEMBERED
          @sent[key] = message_id
        end
      end

      # For a claimed close of an unaccepted opening, keep the edit and short
      # notice on the card's durable record rather than the in-memory delivery cache.
      if edit && (ref = @cards&.replacement_ref(chat_id: chat_id, message_id: edit))
        return deliver_replacement(chat_id, ref, edit, text, offers, preview)
      end

      @lock.synchronize do
        known = @sent[key]
        return known if known

        markup = keyboard(offers)
        message_id = if edit
                       # The card stays where it is; an edit without offers takes its buttons away.
                       @telegram.edit_message_text(chat_id: chat_id, message_id: edit, text: text, reply_markup: markup || { inline_keyboard: [] }, **preview_option(preview))
                       edit
                     else
                       message = @telegram.send_message(chat_id: chat_id, text: text, **(markup ? { reply_markup: markup } : {}), **preview_option(preview))
                       message.fetch("message_id")
                     end
        # The card for an opening is the message its offer rides on; the reference is the opening.
        offers.each { |offer| @cards&.remember(chat_id: chat_id, ref: offer.fetch("ref"), message_id: message_id) } unless edit
        @sent.shift while @sent.size >= MAX_REMEMBERED
        @sent[key] = message_id
      end
    end

    # A page Hub delivers when this bot did not ask for it (or no longer waits) is refused, never sent.
    def deliver_page(chat_id, text, offers, edit)
      @trader_trades.deliver(chat_id, text, offers, edit)
    rescue TraderTrades::Unexpected
      raise Rejected
    end

    def deliver_replacement(chat_id, ref, message_id, text, offers, preview)
      # Read Trading Lab before taking the card lock; only the first edit uses it.
      body = @closed_card && !@cards.find(chat_id: chat_id, ref: ref)&.fetch(:close_rendered, nil) ? @closed_card.call(chat_id, ref, text) : text
      @cards.with_card_lock(chat_id, ref) do
        card = @cards.find(chat_id: chat_id, ref: ref)
        return message_id if card[:state] == "done"
        raise Rejected unless card[:state] == "closing" && card[:replacing]

        unless card[:close_rendered]
          locale = card[:locale] || @cards.locale_of(chat_id) || PositionCardLabels::DEFAULT
          help = TradingLegend.keyboard(locale, @bot_username, keys: %w[pnl fees])
          markup = keyboard(offers) || { inline_keyboard: [] }
          markup = { inline_keyboard: markup[:inline_keyboard] + help[:inline_keyboard] } if help
          begin
            @telegram.edit_message_text(chat_id: chat_id, message_id: message_id, text: body,
                                        reply_markup: markup, **preview_option(preview))
          rescue TelegramAPI::Error => error
            # Only a definitive missing card allows the relay to fall back to a
            # full standalone close. An uncertain edit must retry the same card.
            delivery = if error.chat_unavailable?
                         :undeliverable
                       elsif error.message.include?("message to edit not found")
                         :missing
                       end
            @cards.advance(chat_id, ref, from: "closing", to: "unavailable", delivery: delivery) if delivery
            raise
          end
          @cards.annotate(chat_id, ref, close_rendered: true)
        end

        notice = if card[:close_trader]
                   locale = card[:locale] || @cards.locale_of(chat_id) || PositionCardLabels::DEFAULT
                   format(PositionCardLabels.text(locale, :replaced_close), who: card.fetch(:close_trader))
                 else
                   text.strip.lines.first.strip
                 end
        PositionCloseNotice.deliver(cards: @cards, telegram: @telegram, chat_id: chat_id, ref: ref, text: notice[0, 250])
        message_id
      end
    end

    def deliver_opening(chat_id, ref, text, preview = nil)
      @cards.with_card_lock(chat_id, ref) do
        card = @cards.find(chat_id: chat_id, ref: ref)
        unless card
          # The language is the one the person last used on a card in this chat; a first card has none yet.
          locale = @cards.locale_of(chat_id)
          buttons = PositionCardLabels.opening_keyboard(locale, ref)
          if defined?(OkxDemo) && OkxDemo.allowed?(chat_id)
            buttons = { inline_keyboard: buttons.fetch(:inline_keyboard) + [[OkxDemo.button("Увійти · OKX DEMO", "choose:#{ref}")]] }
          end
          message = @telegram.send_message(chat_id: chat_id, text: text, reply_markup: buttons, **preview_option(preview))
          card = @cards.remember(chat_id: chat_id, ref: ref, message_id: message.fetch("message_id"))
          # The card is refreshed later with updates above this text, so it keeps the opening as delivered.
          card = @cards.annotate(chat_id, ref, opening_text: text, **(preview ? { opening_preview: preview } : {})) || card
        end

        card.fetch(:message_id)
      end
    end

    def preview_option(preview)
      preview ? { link_preview_options: preview } : {}
    end

    def telegram_failure(failure)
      message = failure.message.to_s
      if (seconds = message[/retry after (\d+)/i, 1])
        return [429, JSON_HEADERS, [JSON.generate("status" => "error", "error" => { "code" => "bot.telegram.rate_limited", "retry_after_seconds" => Integer(seconds, 10) })]]
      end
      return error(400, "bot.telegram.recipient_unavailable") if TERMINAL.match?(message)

      @logger&.puts("prism delivery: Telegram failed: #{message}")
      error(502, "bot.telegram.unavailable")
    end

    def authorized?(request)
      provided = request.get_header("HTTP_X_PRISM_BOT_DELIVERY_SECRET").to_s
      Rack::Utils.secure_compare(provided, @secret)
    end

    def error(status, code)
      [status, JSON_HEADERS, [JSON.generate("status" => "error", "error" => { "code" => code })]]
    end
  end
end
