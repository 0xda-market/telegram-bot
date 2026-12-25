# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org
# SPDX-License-Identifier: MIT

require "openssl"
require_relative "namespace"

module ZeroXDA::Market::TelegramBot
  # Channel-only amount selection. The caller owns currency, bounds, quoting and
  # execution. Custom replies carry an expiring, actor-bound context, not funds.
  class AmountPicker
    TTL = 600
    AMOUNT = /\A\d{1,9}(?:[.,]\d{1,2})?\z/
    ROUTE = /\A[a-z][a-z0-9_]{0,15}\z/
    REFERENCE = /\A[1-9]\d{0,17}\z/

    def initialize(route:, presets:, minimum:, maximum:, secret:, clock: -> { Time.now.to_i })
      raise ArgumentError unless ROUTE.match?(route) && !secret.to_s.empty?

      @route, @presets, @minimum, @maximum, @secret, @clock = route, presets, minimum, maximum, secret, clock
      raise ArgumentError unless @minimum.positive? && @minimum <= @maximum &&
                                 presets.all? { |value| normalize(value) }
    end

    # Exact cents, never binary floating-point.
    def normalize(raw)
      value = raw.to_s.strip
      return unless AMOUNT.match?(value)

      whole, fraction = value.tr(",", ".").split(".", 2)
      cents = whole.to_i * 100 + fraction.to_s.ljust(2, "0").to_i
      return unless (@minimum..@maximum).cover?(cents)

      units, remainder = cents.divmod(100)
      remainder.zero? ? units.to_s : format("%d.%02d", units, remainder).sub(/0\z/, "")
    end

    def keyboard(ref:, other:, cancel:)
      raise ArgumentError unless REFERENCE.match?(ref.to_s)

      { inline_keyboard: [
        @presets.map { |value| button(value.to_s, "preview:#{ref}:#{normalize(value)}") },
        [button(other, "amount:#{ref}"), button(cancel, "cancel_amount:#{ref}")]
      ] }
    end

    def request(ref:, actor:, text:, placeholder:)
      raise ArgumentError unless REFERENCE.match?(ref.to_s)

      expires = @clock.call + TTL
      tag = "#{@route}:#{ref}:#{expires}"
      { text: "#{text}\n\n[#{tag}:#{signature(actor, tag)}]",
        reply_markup: { force_reply: true, selective: true, input_field_placeholder: placeholder } }
    end

    # Only a private reply to a bot prompt can match. The HMAC binds the
    # workflow, actor, reference and expiry across bot restarts.
    def reply_reference(message)
      reply = message["reply_to_message"]
      actor = message.dig("from", "id")
      return unless actor && message.dig("chat", "type") == "private" && message.dig("chat", "id") == actor
      return unless reply&.dig("from", "is_bot") == true

      match = /\[#{Regexp.escape(@route)}:([1-9]\d{0,17}):(\d{1,12}):([a-f0-9]{32})\]\z/.match(reply["text"].to_s)
      return unless match && (@clock.call..(@clock.call + TTL)).cover?(match[2].to_i)

      tag = "#{@route}:#{match[1]}:#{match[2]}"
      return unless OpenSSL.fixed_length_secure_compare(signature(actor, tag), match[3])

      match[1]
    end

    private

    def button(text, action)
      { text: text, callback_data: "#{@route}:#{action}" }
    end

    def signature(actor, tag)
      OpenSSL::HMAC.hexdigest("SHA256", @secret, "telegram-amount-picker:v1:#{actor}:#{tag}")[0, 32]
    end
  end
end
