# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require_relative "namespace"
require_relative "locale"

module ZeroXDA::Market::TelegramBot
  # The words of the chat sign-in with aiaiaiai (AiaiaiaiLogin): the /login
  # invitation in the chat, and one line per outcome, said both in the chat and
  # on the page the Mini App lands on. Every supported locale has every line;
  # an unsupported language gets English.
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
      },
      "ru_RU" => {
        invite: "Подключи аккаунт aiaiaiai к этому аккаунту маркета. Тогда вход через aiaiaiai на " \
                "market.nilx.one будет открывать тот же аккаунт, что и здесь.\n\n" \
                "Кнопка действует один раз, 10 минут.",
        button: "Войти через aiaiaiai",
        private_only: "Отправь мне /login в личном чате.",
        back: "Вернуться в Telegram",
        linked: "✅ Аккаунт aiaiaiai%<dress>s подключён. Вход с ним на market.nilx.one теперь " \
                "открывает этот аккаунт маркета.",
        already_linked: "✅ Этот аккаунт aiaiaiai уже подключён к твоему аккаунту маркета.",
        linked_elsewhere: "У этого аккаунта aiaiaiai уже есть свой аккаунт маркета: с ним уже входили на " \
                          "market.nilx.one. Мы ничего не объединяли, аккаунты остаются отдельными.",
        other_account_linked: "К твоему аккаунту маркета уже подключён другой аккаунт aiaiaiai. " \
                              "Ничего не изменилось.",
        unverified: "Не удалось подтвердить, что вошёл именно этот аккаунт Telegram. Открой кнопку из /login " \
                    "в Telegram и войди ещё раз.",
        inactive: "Этот аккаунт маркета неактивен. Ничего не подключено.",
        unavailable: "aiaiaiai или маркет не ответили. Ничего не изменилось; отправь /login, чтобы попробовать ещё раз.",
        expired: "Ссылка для входа устарела или уже использована. Отправь боту /login ещё раз.",
        cancelled: "Вход не завершён. Отправь боту /login, чтобы попробовать ещё раз.",
        failed: "Вход не завершился. Отправь боту /login ещё раз."
      },
      "fr_FR" => {
        invite: "Connectez votre compte aiaiaiai à ce compte du marché. Ensuite, la connexion avec aiaiaiai sur " \
                "market.nilx.one ouvrira le même compte qu’ici.\n\n" \
                "Le bouton fonctionne une seule fois, pendant 10 minutes.",
        button: "Se connecter avec aiaiaiai",
        private_only: "Envoyez-moi /login dans une conversation privée.",
        back: "Revenir à Telegram",
        linked: "✅ Votre compte aiaiaiai%<dress>s est connecté. Se connecter avec lui sur market.nilx.one " \
                "ouvre désormais ce compte du marché.",
        already_linked: "✅ Ce compte aiaiaiai est déjà connecté à votre compte du marché.",
        linked_elsewhere: "Ce compte aiaiaiai a déjà son propre compte du marché : il s’est déjà connecté sur " \
                          "market.nilx.one. Rien n’a été fusionné, les deux comptes restent séparés.",
        other_account_linked: "Votre compte du marché est déjà connecté à un autre compte aiaiaiai. " \
                              "Rien n’a changé.",
        unverified: "Impossible de confirmer que ce compte Telegram s’est connecté. Ouvrez le bouton de /login " \
                    "dans Telegram et reconnectez-vous.",
        inactive: "Ce compte du marché n’est pas actif. Rien n’a été connecté.",
        unavailable: "aiaiaiai ou le marché n’a pas répondu. Rien n’a changé ; envoyez /login pour réessayer.",
        expired: "Ce lien de connexion a expiré ou a déjà été utilisé. Envoyez de nouveau /login au bot.",
        cancelled: "La connexion n’a pas été terminée. Envoyez /login au bot pour réessayer.",
        failed: "La connexion n’a pas abouti. Envoyez de nouveau /login au bot."
      },
      "es_ES" => {
        invite: "Conecta tu cuenta de aiaiaiai a esta cuenta del mercado. Así, al iniciar sesión con aiaiaiai en " \
                "market.nilx.one se abrirá la misma cuenta que aquí.\n\n" \
                "El botón funciona una sola vez, durante 10 minutos.",
        button: "Iniciar sesión con aiaiaiai",
        private_only: "Envíame /login en un chat privado.",
        back: "Volver a Telegram",
        linked: "✅ Tu cuenta de aiaiaiai%<dress>s está conectada. Iniciar sesión con ella en market.nilx.one " \
                "ahora abre esta cuenta del mercado.",
        already_linked: "✅ Esta cuenta de aiaiaiai ya está conectada a tu cuenta del mercado.",
        linked_elsewhere: "Esta cuenta de aiaiaiai ya tiene su propia cuenta del mercado: ya se inició sesión con ella " \
                          "en market.nilx.one. No se ha fusionado nada; las dos cuentas siguen separadas.",
        other_account_linked: "Tu cuenta del mercado ya está conectada a otra cuenta de aiaiaiai. " \
                              "No se ha cambiado nada.",
        unverified: "No se pudo confirmar que esta cuenta de Telegram inició sesión. Abre el botón de /login " \
                    "dentro de Telegram e inicia sesión de nuevo.",
        inactive: "Esta cuenta del mercado no está activa. No se ha conectado nada.",
        unavailable: "aiaiaiai o el mercado no respondieron. No se ha cambiado nada; envía /login para intentarlo " \
                     "de nuevo.",
        expired: "Este enlace de inicio de sesión ha caducado o ya se usó. Envía /login al bot de nuevo.",
        cancelled: "El inicio de sesión no se completó. Envía /login al bot para intentarlo de nuevo.",
        failed: "El inicio de sesión no terminó. Envía /login al bot de nuevo."
      },
      "de_DE" => {
        invite: "Verbinde dein aiaiaiai-Konto mit diesem Marktkonto. Dann öffnet die Anmeldung mit aiaiaiai auf " \
                "market.nilx.one dasselbe Konto wie hier.\n\n" \
                "Die Schaltfläche funktioniert einmal, 10 Minuten lang.",
        button: "Mit aiaiaiai anmelden",
        private_only: "Sende mir /login in einem privaten Chat.",
        back: "Zurück zu Telegram",
        linked: "✅ Dein aiaiaiai-Konto%<dress>s ist verbunden. Die Anmeldung damit auf market.nilx.one " \
                "öffnet jetzt dieses Marktkonto.",
        already_linked: "✅ Dieses aiaiaiai-Konto ist bereits mit deinem Marktkonto verbunden.",
        linked_elsewhere: "Dieses aiaiaiai-Konto hat bereits ein eigenes Marktkonto: Damit wurde sich schon auf " \
                          "market.nilx.one angemeldet. Nichts wurde zusammengeführt, die beiden Konten bleiben getrennt.",
        other_account_linked: "Dein Marktkonto ist bereits mit einem anderen aiaiaiai-Konto verbunden. " \
                              "Nichts wurde geändert.",
        unverified: "Es konnte nicht bestätigt werden, dass sich dieses Telegram-Konto angemeldet hat. Öffne die " \
                    "Schaltfläche aus /login in Telegram und melde dich erneut an.",
        inactive: "Dieses Marktkonto ist nicht aktiv. Nichts wurde verbunden.",
        unavailable: "aiaiaiai oder der Markt hat nicht geantwortet. Nichts wurde geändert; sende /login, um es " \
                     "erneut zu versuchen.",
        expired: "Dieser Anmeldelink ist abgelaufen oder wurde bereits verwendet. Sende dem Bot erneut /login.",
        cancelled: "Die Anmeldung wurde nicht abgeschlossen. Sende dem Bot /login, um es erneut zu versuchen.",
        failed: "Die Anmeldung wurde nicht beendet. Sende dem Bot erneut /login."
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
