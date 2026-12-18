# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require_relative "namespace"

module ZeroXDA::Market::TelegramBot
  # What an opening card says on its own buttons and after the person stops watching it, in both languages. The
  # delivery endpoint draws the buttons and the card service the rest, so the words live in one place.
  module PositionCardLabels
    DEFAULT = "uk"
    TEXT = {
      "uk" => { entry: "📌 Паперовий вхід і закріплення",
                watch: "Підписатися", hide: "Сховати", unwatched: "Ви відписалися від позиції.",
                hidden: "Позицію приховано." },
      "en" => { entry: "📌 Paper entry and pin",
                watch: "Follow", hide: "Hide", unwatched: "Position unfollowed.", hidden: "Position hidden." }
    }.freeze

    module_function

    def text(locale, key)
      TEXT.fetch(TEXT.key?(locale) ? locale : DEFAULT).fetch(key)
    end
  end
end
