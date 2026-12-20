# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require_relative "namespace"

module ZeroXDA::Market::TelegramBot
  # What an opening card says on its own buttons and after the person stops watching it, in both languages. The
  # delivery endpoint draws the buttons and the card service the rest, so the words live in one place.
  module PositionCardLabels
    DEFAULT = "uk"
    TEXT = {
      "uk" => { entry: "📌 Зайти", replaced_close: "🔀 Трейдер %<who>s закрив",
                watch: "Підписатися", hide: "Сховати", unwatched: "Ви відписалися від позиції.",
                hidden: "Позицію приховано." },
      "en" => { entry: "📌 Enter", replaced_close: "🔀 Trader %<who>s closed",
                watch: "Follow", hide: "Hide", unwatched: "Position unfollowed.", hidden: "Position hidden." }
    }.freeze

    module_function

    # The opening card's buttons, the same at delivery and on every refresh.
    def opening_keyboard(locale, ref)
      { inline_keyboard: [
        [{ text: text(locale, :entry), callback_data: "o:paper_entry:#{ref}" }],
        [{ text: text(locale, :watch), callback_data: "o:watch:#{ref}" }, { text: text(locale, :hide), callback_data: "o:hide:#{ref}" }]
      ] }
    end

    def text(locale, key)
      TEXT.fetch(TEXT.key?(locale) ? locale : DEFAULT).fetch(key)
    end
  end
end
