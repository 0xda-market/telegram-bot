# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require "openssl"
require_relative "telegram_api"
require_relative "trading_legend"

module ZeroXDA::Market::TelegramBot
  # Only Trading Lab gets this transport. Prism artifacts and stored cards stay Unicode.
  class TradingTelegramAPI < TelegramAPI
    SYMBOLS = (TradingLegend::UK.scan(/\X/).grep(/\p{Extended_Pictographic}/) +
               (0x1F550..0x1F55B).map { |code| code.chr(Encoding::UTF_8) })
              .map { |glyph| glyph.delete("\uFE0F") }.uniq.freeze

    # Pin the actual animated dots, not the first matching fallback in a pack
    # (KorysnostiIcons also includes brand logos with these same Unicode glyphs).
    STATUS_ICONS = {
      "🟢" => "5357186659047714464",
      "🔴" => "5357099110434350881",
      "🔀" => "5355169308613812907",
      "✅" => "5442811002506716493",
      "❌" => "5440381017384822513",
      "🔗" => "5411131310846518149",
      "ℹ" => "5415705360822446110"
    }.freeze

    def send_btc_widget(chat_id, html, data, caption)
      post("sendWidget", { chat_id: chat_id, html: html, chat_data: data, caption: caption, disable_notification: true })
    end

    def update_btc_widget(chat_id, message_id, data, caption)
      target = { chat_id: chat_id, message_id: message_id }
      post("editMessageWidgetData", target.merge(chat_data: data))
      post("editMessageCaption", target.merge(caption: caption))
    rescue Error => error
      # The data already changed; an identical caption is not a failure.
      raise unless error.message.match?(/message is not modified/i)

      true
    end

    def initialize(token:, pack: ENV.fetch("TRADING_LAB_EMOJI_PACK", "RestrictedEmoji"))
      super(token: token)
      @pack = pack.strip
      @lock = Mutex.new
      @icons = {}.freeze
      @refresh_at = 0
    end

    private

    def post_text(method, payload)
      payload = mark_link_buttons(payload)
      icons = catalog
      return super(method, payload) if icons.empty?

      decorated = decorate(payload, icons)
      return super(method, payload) if decorated == payload

      begin
        super(method, decorated)
      rescue Error => error
        # Only a definite rejection can safely be retried. Never replay ambiguous sends.
        raise unless error.status == 400 && error.message.match?(/emoji|premium|can't parse entities|document_invalid/i)

        warn "Trading Lab emoji rejected, using Unicode for 10 minutes"
        @lock.synchronize { cache({}, 600) }
        super(method, payload)
      end
    end

    def mark_link_buttons(payload)
      markup = payload[:reply_markup]
      return payload unless markup.is_a?(Hash) && markup[:inline_keyboard]

      rows = markup[:inline_keyboard].map do |row|
        row.map do |button|
          next button unless button[:url] || button[:web_app]
          next button if button[:text].to_s.match?(/\A(?:🔗|ℹ️?)/)

          button.merge(text: "🔗 #{button[:text]}")
        end
      end
      payload.merge(reply_markup: markup.merge(inline_keyboard: rows))
    end

    def catalog
      return @icons if @pack.empty? || monotonic < @refresh_at
      return @icons unless @lock.try_lock

      begin
        return @icons if monotonic < @refresh_at

        pack = post("getStickerSet", { name: @pack }, open_timeout: 1, read_timeout: 2)
        icons = {}
        if pack.is_a?(Hash) && pack["sticker_type"] == "custom_emoji"
          Array(pack["stickers"]).each do |item|
            next unless item.is_a?(Hash) && (item["is_animated"] || item["is_video"])

            glyph = item["emoji"].to_s.delete("\uFE0F")
            id = item["custom_emoji_id"].to_s
            icons[glyph] ||= id if SYMBOLS.include?(glyph) && /\A[1-9]\d{0,19}\z/.match?(id)
          end
        end
        warn "Trading Lab emoji pack has no matching animations" if icons.empty?
        cache(icons.merge(STATUS_ICONS), icons.empty? ? 600 : 86_400)
      rescue Error, SocketError, OpenSSL::SSL::SSLError => error
        warn "Trading Lab emoji lookup failed (#{error.class})"
        cache(@icons, 600)
      ensure
        @lock.unlock
      end
    end

    def monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    def cache(icons, seconds)
      @refresh_at = monotonic + seconds
      @icons = icons.freeze
    end

    def decorate(payload, icons)
      result = payload.dup
      text = payload.fetch(:text)
      case payload[:parse_mode]
      when nil
        offset = 0
        entities = []
        text.scan(/\X/) do |glyph|
          length = glyph.encode(Encoding::UTF_16LE).bytesize / 2
          id = icons[glyph.delete("\uFE0F")]
          if id
            entities << { type: "custom_emoji", offset: offset, length: length, custom_emoji_id: id }
          end
          offset += length
        end
        result[:entities] = entities unless entities.empty?
      when "HTML"
        # Watch lists contain escaped labels and trusted anchor tags. Leave attributes intact.
        result[:text] = text.gsub(/<[^>]*>|\X/) do |glyph|
          id = icons[glyph.delete("\uFE0F")]
          id ? %(<tg-emoji emoji-id="#{id}">#{glyph}</tg-emoji>) : glyph
        end
      end

      markup = payload[:reply_markup]
      if markup.is_a?(Hash) && markup[:inline_keyboard]
        rows = markup[:inline_keyboard].map do |row|
          row.map do |button|
            label = button[:text].to_s
            match = /\A(\X)\s+(.+)\z/m.match(label)
            id = match && icons[match[1].delete("\uFE0F")]
            next button unless id && !button[:icon_custom_emoji_id]

            button.merge(text: match[2], icon_custom_emoji_id: id)
          end
        end
        result[:reply_markup] = markup.merge(inline_keyboard: rows)
      end
      result
    end
  end
end
