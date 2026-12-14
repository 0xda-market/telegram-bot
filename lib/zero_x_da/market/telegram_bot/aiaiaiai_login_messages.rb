# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require_relative "namespace"
require_relative "locale"

module ZeroXDA::Market::TelegramBot
  # The words of the chat sign-in with aiaiaiai (AiaiaiaiLogin): the /login
  # invitation in the chat, and one line per outcome, said both in the chat and
  # on the page the Mini App lands on. Other languages fall back to English.
  module AiaiaiaiLoginMessages
    COPY = {
      "en_US" => {
        invite: "Connect your aiaiaiai account to this market account. Then signing in at " \
                "market.nilx.one with aiaiaiai opens the same account as here.\n\n" \
                "The button works once, for 10 minutes.",
        button: "Sign in with aiaiaiai",
        private_only: "Send /login to me in a private chat.",
        back: "Return to Telegram",
        linked: "✅ Your aiaiaiai account%<dress>s is connected. Signing in at market.nilx.one with it " \
                "now opens this market account.",
        already_linked: "✅ This aiaiaiai account is already connected to your market account.",
        linked_elsewhere: "This aiaiaiai account already has its own market account: it has signed in at " \
                          "market.nilx.one before. Nothing was merged, the two accounts stay separate.",
        other_account_linked: "Your market account is already connected to another aiaiaiai account. " \
                              "Nothing was changed.",
        unverified: "Could not confirm that this Telegram account signed in. Open the button from /login " \
                    "inside Telegram and sign in again.",
        inactive: "This market account is not active. Nothing was connected.",
        unavailable: "aiaiaiai or the market did not answer. Nothing was changed; send /login to try again.",
        expired: "This sign-in link has expired or was already used. Send /login to the bot again.",
        cancelled: "Sign-in was not completed. Send /login to the bot to try again.",
        failed: "The sign-in did not finish. Send /login to the bot again."
      },
      "uk_UA" => {
        invite: "Підключи акаунт aiaiaiai до цього акаунту маркету. Тоді вхід через aiaiaiai на " \
                "market.nilx.one відкриватиме той самий акаунт, що й тут.\n\n" \
                "Кнопка діє один раз, 10 хвилин.",
        button: "Увійти через aiaiaiai",
        private_only: "Надішли мені /login в особистому чаті.",
        back: "Повернутися в Telegram",
        linked: "✅ Акаунт aiaiaiai%<dress>s підключено. Вхід з ним на market.nilx.one тепер " \
                "відкриває цей акаунт маркету.",
        already_linked: "✅ Цей акаунт aiaiaiai уже підключено до твого акаунту маркету.",
        linked_elsewhere: "Цей акаунт aiaiaiai вже має власний акаунт маркету: з ним уже входили на " \
                          "market.nilx.one. Ми нічого не об'єднували, акаунти лишаються окремими.",
        other_account_linked: "До твого акаунту маркету вже підключено інший акаунт aiaiaiai. " \
                              "Нічого не змінилося.",
        unverified: "Не вдалося підтвердити, що увійшов саме цей акаунт Telegram. Відкрий кнопку з /login " \
                    "у Telegram і увійди ще раз.",
        inactive: "Цей акаунт маркету неактивний. Нічого не підключено.",
        unavailable: "aiaiaiai або маркет не відповіли. Нічого не змінилося; надішли /login, щоб спробувати ще раз.",
        expired: "Посилання для входу застаріло або вже використане. Надішли боту /login ще раз.",
        cancelled: "Вхід не завершено. Надішли боту /login, щоб спробувати ще раз.",
        failed: "Вхід не завершився. Надішли боту /login ще раз."
      }
    }.freeze

    module_function

    def text(key, locale, dress: nil)
      line = COPY.fetch(Locale.normalize(locale), COPY.fetch(Locale::DEFAULT)).fetch(key)
      return line unless line.include?("%<dress>s")

      format(line, dress: dress.to_s.empty? ? "" : " #{dress}")
    end
  end
end
