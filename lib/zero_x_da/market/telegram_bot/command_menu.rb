# frozen_string_literal: true

require_relative "namespace"

require_relative "locale"
require_relative "admin_messages"
require_relative "i18n"
require_relative "status_cards"

module ZeroXDA::Market::TelegramBot
    module CommandMenu
      COPY = {
        "en_US" => {
          play: "🎮 my paper game",
          simulate: "⏱ Replay a paper bank",
          legend: "Trading Lab guide",
          trades: "📜 a trader's trades",
          watch: "👀 follow a trader",
          watch_list: "📋 my subscriptions",
          bank: "💼 paper bank",
          budget: "💵 paper budget",
          start: "🔐 authorization",
          buy: "🛍️ buy",
          status: "👤 account status",
          ready: "✅ readiness",
          servers: "📊 server status",
          users: "👥 active users",
          set_admin: "🔑 assign administrator",
          apply_prices: "📦 apply prices",
          apply_price: "💰 set product price",
          rates: "💱 currency prices (USDT base)",
          set_rate: "⚙️ set currency price"
        },
        "uk_UA" => {
          play: "🎮 моя паперова гра",
          simulate: "⏱ Симуляція банку",
          legend: "Позначки й терміни Trading Lab",
          trades: "📜 угоди трейдера",
          watch: "👀 стежити за трейдером",
          watch_list: "📋 мої підписки",
          bank: "💼 паперовий банк",
          budget: "💵 паперовий бюджет",
          start: "🔐 авторизація",
          buy: "🛍️ купити",
          status: "👤 власний статус",
          ready: "✅ готовність",
          servers: "📊 стан серверів",
          users: "👥 активні користувачі",
          set_admin: "🔑 призначити адміністратора",
          apply_prices: "📦 застосувати ціни",
          apply_price: "💰 встановити ціну продукту",
          rates: "💱 ціни валют відносно USDT",
          set_rate: "⚙️ встановити ціну валюти"
        },
        "ru_RU" => {
          play: "🎮 моя бумажная игра",
          simulate: "⏱ Симуляция банка",
          legend: "Обозначения и термины Trading Lab",
          trades: "📜 сделки трейдера",
          watch: "👀 следить за трейдером",
          watch_list: "📋 мои подписки",
          bank: "💼 бумажный банк",
          budget: "💵 бумажный бюджет",
          start: "🔐 авторизация",
          buy: "🛍️ купить",
          status: "👤 статус аккаунта",
          ready: "✅ готовность",
          servers: "📊 состояние серверов",
          users: "👥 активные пользователи",
          set_admin: "🔑 назначить администратора",
          apply_prices: "📦 применить цены",
          apply_price: "💰 установить цену продукта",
          rates: "💱 цены валют относительно USDT",
          set_rate: "⚙️ установить цену валюты"
        },
        "fr_FR" => {
          play: "🎮 mon jeu fictif",
          simulate: "⏱ Simuler un portefeuille",
          legend: "Guide Trading Lab",
          trades: "📜 trades d'un trader",
          watch: "👀 suivre un trader",
          watch_list: "📋 mes abonnements",
          bank: "💼 banque fictive",
          budget: "💵 budget fictif",
          start: "🔐 autorisation",
          buy: "🛍️ acheter",
          status: "👤 état du compte",
          ready: "✅ disponibilité",
          servers: "📊 état des serveurs",
          users: "👥 utilisateurs actifs",
          set_admin: "🔑 nommer un administrateur",
          apply_prices: "📦 appliquer les prix",
          apply_price: "💰 définir le prix du produit",
          rates: "💱 prix des devises (base USDT)",
          set_rate: "⚙️ définir le prix d’une devise"
        },
        "es_ES" => {
          play: "🎮 mi juego simulado",
          simulate: "⏱ Simular una cartera",
          legend: "Guía de Trading Lab",
          trades: "📜 operaciones de un trader",
          watch: "👀 seguir a un trader",
          watch_list: "📋 mis suscripciones",
          bank: "💼 banco simulado",
          budget: "💵 presupuesto simulado",
          start: "🔐 autorización",
          buy: "🛍️ comprar",
          status: "👤 estado de la cuenta",
          ready: "✅ disponibilidad",
          servers: "📊 estado de los servidores",
          users: "👥 usuarios activos",
          set_admin: "🔑 asignar administrador",
          apply_prices: "📦 aplicar precios",
          apply_price: "💰 establecer precio del producto",
          rates: "💱 precios de monedas (base USDT)",
          set_rate: "⚙️ establecer precio de moneda"
        },
        "de_DE" => {
          play: "🎮 mein Papierspiel",
          simulate: "⏱ Bank simulieren",
          legend: "Trading-Lab-Legende",
          trades: "📜 Trades eines Traders",
          watch: "👀 Trader folgen",
          watch_list: "📋 meine Abos",
          bank: "💼 Papier-Bank",
          budget: "💵 Papier-Budget",
          start: "🔐 Autorisierung",
          buy: "🛍️ kaufen",
          status: "👤 Kontostatus",
          ready: "✅ Bereitschaft",
          servers: "📊 Serverstatus",
          users: "👥 aktive Nutzer",
          set_admin: "🔑 Administrator zuweisen",
          apply_prices: "📦 Preise übernehmen",
          apply_price: "💰 Produktpreis festlegen",
          rates: "💱 Währungspreise (USDT-Basis)",
          set_rate: "⚙️ Währungspreis festlegen"
        }
      }.freeze

      CLIENT_COMMANDS = %i[buy status ready].freeze
      # /watch still works, as the same screen as /watch_list, but is not advertised twice.
      WATCH_COMMANDS = %i[play watch_list trades bank budget simulate legend].freeze
      ADMIN_WORK_COMMANDS = %i[apply_prices apply_price rates set_rate].freeze
      ADMIN_FOOTER_COMMANDS = %i[status servers users set_admin].freeze
      ADMIN_COMMANDS = (ADMIN_WORK_COMMANDS + [:ready] + ADMIN_FOOTER_COMMANDS.drop(1)).freeze
      TRANSIENT_COMMANDS = %w[/status /ready /servers].freeze

      module_function

      def start(locale: Locale::DEFAULT)
        commands_for([:start], locale: locale)
      end

      def client(locale: Locale::DEFAULT)
        commands_for(CLIENT_COMMANDS, locale: locale)
      end

      def admin(locale: Locale::DEFAULT, watch: false)
        commands_for([:buy] + (watch ? WATCH_COMMANDS : []) + ADMIN_WORK_COMMANDS + [:ready] + ADMIN_FOOTER_COMMANDS, locale: locale)
      end

      # Brokers follow lead traders, so with Trader Watch configured their menu adds its commands.
      def broker(locale: Locale::DEFAULT, watch: true)
        commands_for(CLIENT_COMMANDS + (watch ? WATCH_COMMANDS : []), locale: locale)
      end

      # `watch` is whether this bot has Trader Watch at all; without it no menu offers its commands.
      def for_user(user, locale:, watch: false)
        case user.dig("attributes", "role")
        when "admin" then admin(locale: locale, watch: watch)
        when "broker" then broker(locale: locale, watch: watch)
        else client(locale: locale)
        end
      end

      def commands_for(names, locale:)
        copy = COPY.fetch(Locale.normalize(locale), COPY.fetch(Locale::DEFAULT))
        names.map { |name| { command: name.to_s, description: copy.fetch(name) } }
      end
    end

    module CommandMenuLocalization
      include I18n::Helpers

      private

      # BotLeadWatch says yes when Trading Lab is configured; without it /watch has no handler.
      def watch_commands_available?
        false
      end

      def sync_commands(chat_id, user)
        locale = user.dig("attributes", "locale") || @telegram_update_locale || Locale::DEFAULT
        commands = CommandMenu.for_user(user, locale: locale, watch: watch_commands_available?)
        @telegram_api.set_commands(commands, scope: { type: "chat", chat_id: chat_id })
      rescue TelegramAPI::Error => error
        warn "command menu sync failed: #{error.message}"
      end

      def sync_admin_target(target_chat_id, actor_chat_id)
        return if target_chat_id.to_s.empty?

        @telegram_api.set_commands(
          CommandMenu.admin(locale: Locale::DEFAULT),
          scope: { type: "chat", chat_id: target_chat_id }
        )
        return if target_chat_id.to_s == actor_chat_id.to_s

        send_message(target_chat_id, t(:assigned_admin_notice, locale: Locale::DEFAULT))
      rescue TelegramAPI::Error => error
        warn "new admin menu sync failed: #{error.message}"
      end
    end

    module ReadyCommand
      private

      def dispatch_command(command, message, argument)
        return show_ready(message) if command == "/ready"

        super
      end

      def supported_command?(text)
        parse_command(text).first == "/ready" || super
      end

      def show_ready(message)
        chat_id = message.fetch("chat").fetch("id")
        user = authenticate_user(message)
        sync_commands(chat_id, user)
        health = @market_api.health
        core_ready = health.fetch("status", "unknown") == "ok"
        icon = core_ready ? "✅" : "❌"
        state = core_ready ? "ready" : "not ready"

        send_message(
          chat_id,
          "#{icon} #{state}\n#{icon} Market core\n✅ Client bot"
        )
      end
    end

    module TransientUserCommands
      def handle(update)
        message = update["message"]
        command = transient_command(message)
        super
      ensure
        schedule_incoming_command_deletion(message) if command
      end

      private

      def transient_command(message)
        return unless message

        command = message["text"].to_s.match(%r{\A(/\w+)(?:@\w+)?(?:\s|\z)})&.[](1)&.downcase
        command if CommandMenu::TRANSIENT_COMMANDS.include?(command)
      end

      def schedule_incoming_command_deletion(message)
        chat_id = message&.dig("chat", "id")
        message_id = message&.fetch("message_id", nil)
        return unless chat_id && message_id

        schedule_message_deletion(chat_id, { "message_id" => message_id })
      end
    end

    module TelegramUpdateLocale
      def handle(update)
        language_code = update.dig("message", "from", "language_code") ||
                        update.dig("callback_query", "from", "language_code")
        @telegram_update_locale = Locale.resolve(language_code)
        super
      ensure
        @telegram_update_locale = nil
      end
    end

    Bot.prepend(CommandMenuLocalization)
    Bot.prepend(ReadyCommand)
    Bot.prepend(TransientUserCommands)
    Bot.prepend(TelegramUpdateLocale)
end
