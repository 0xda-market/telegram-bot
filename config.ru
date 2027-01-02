# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require "bundler/setup"
require "securerandom"
require_relative "lib/zero_x_da/market/telegram_bot/okx_demo"
require "rack/common_logger"
require_relative "lib/zero_x_da/market/telegram_bot/bot"
require_relative "lib/zero_x_da/market/telegram_bot/position_cards"
require_relative "lib/zero_x_da/market/telegram_bot/bot_stars_payments"
require_relative "lib/zero_x_da/market/telegram_bot/bot_special_checkout"
require_relative "lib/zero_x_da/market/telegram_bot/persistent_runtime"
require_relative "lib/zero_x_da/market/telegram_bot/bot_identity"
require_relative "lib/zero_x_da/market/telegram_bot/command_menu"
require_relative "lib/zero_x_da/market/telegram_bot/payment_command_menu"
require_relative "lib/zero_x_da/market/telegram_bot/mini_app_entry_point"
require_relative "lib/zero_x_da/market/telegram_bot/http_app"
require_relative "lib/zero_x_da/market/telegram_bot/market_api"
require_relative "lib/zero_x_da/market/telegram_bot/market_api_payment_confirmation"
require_relative "lib/zero_x_da/market/telegram_bot/telegram_api"
require_relative "lib/zero_x_da/market/telegram_bot/payment_terms"
require_relative "lib/zero_x_da/market/telegram_bot/telegram_stars_payments"
require_relative "lib/zero_x_da/market/telegram_bot/telegram_mini_app"
require_relative "lib/zero_x_da/market/telegram_bot/telegram_mini_app_payment_terms"
require_relative "lib/zero_x_da/market/telegram_bot/recipient_picker_mini_app"
require_relative "lib/zero_x_da/market/telegram_bot/telegram_recipient_picker"
require_relative "lib/zero_x_da/market/telegram_bot/encoded_resource_identifiers"
require_relative "lib/zero_x_da/market/telegram_bot/telegram_web_app_auth"
require_relative "lib/zero_x_da/market/telegram_bot/telegram_web_app_service"
require_relative "lib/zero_x_da/market/telegram_bot/trading_lab_api"
require_relative "lib/zero_x_da/market/telegram_bot/broker_order_notifier"
require_relative "lib/zero_x_da/market/telegram_bot/broker_order_web_app_service"
require_relative "lib/zero_x_da/market/telegram_bot/broker_order_mini_app"
require_relative "lib/zero_x_da/market/telegram_bot/runtime_event_notifier"
require_relative "lib/zero_x_da/market/telegram_bot/runtime_event_mini_app"
require_relative "lib/zero_x_da/market/telegram_bot/bot_lead_watch"
require_relative "lib/zero_x_da/market/telegram_bot/bot_game"
require_relative "lib/zero_x_da/market/telegram_bot/prism_delivery_endpoint"
require_relative "lib/zero_x_da/market/telegram_bot/prism_delivery_registration"
require_relative "lib/zero_x_da/market/telegram_bot/prism_hub_client"
require_relative "lib/zero_x_da/market/telegram_bot/prism_opening_relay"
require_relative "lib/zero_x_da/market/telegram_bot/bot_aiaiaiai_login"
require_relative "lib/zero_x_da/market/telegram_bot/telegram_sign_in_endpoint"

bot_token = ENV.fetch("TELEGRAM_BOT_TOKEN")
public_url = ENV.fetch("PUBLIC_URL").delete_suffix("/")
deploy_environment = ENV.fetch("DEPLOY_ENV", "development")
stars_payments_enabled = ENV.fetch("TELEGRAM_STARS_PAYMENTS_ENABLED", "0") == "1"
payment_support_text = ENV["TELEGRAM_PAYMENT_SUPPORT_TEXT"].to_s.strip
if stars_payments_enabled && payment_support_text.empty?
  raise "TELEGRAM_PAYMENT_SUPPORT_TEXT is required when Telegram Stars payments are enabled"
end

telegram_api = ZeroXDA::Market::TelegramBot::TelegramAPI.new(token: bot_token)
telegram_username = ZeroXDA::Market::TelegramBot::TelegramBotIdentity.resolve(
  configured_username: ENV["TELEGRAM_BOT_USERNAME"],
  telegram_api: telegram_api
)
market_api = ZeroXDA::Market::TelegramBot::MarketAPI.new(
  base_url: ENV.fetch("MARKET_API_URL", "https://zeroxda-market.onrender.com"),
  token: ENV.fetch("MARKET_API_TOKEN")
)
payment_terms = if stars_payments_enabled
                  ZeroXDA::Market::TelegramBot::PaymentTerms.new(public_url: public_url)
                end
payments = if stars_payments_enabled
             ZeroXDA::Market::TelegramBot::TelegramStarsPayments.new(
               telegram_api: telegram_api,
               market_api: market_api,
               signing_secret: ENV.fetch("TELEGRAM_PAYMENT_SIGNING_SECRET"),
               payment_terms: payment_terms
             )
           end
# Special for seeds: 0x1 Identity's partner surface, the 0x1 sign-in page that
# connects a Telegram account, and the key that signs verified customers to
# Market's issuer-order routes. All or nothing; without them Special stays a
# preview.
special_settings = %w[NILX_IDENTITY_URL NILX_PARTNER_TOKEN NILX_LINK_URL CHANNEL_ASSERTION_SECRET]
                   .to_h { |name| [name, ENV[name].to_s.strip] }
special_checkout = if special_settings.values.all?(&:empty?)
                     nil
                   elsif special_settings.values.any?(&:empty?)
                     raise "Special checkout needs #{special_settings.keys.join(", ")} together"
                   else
                     actual_bot = telegram_api.get_me.fetch("username")
                     ZeroXDA::Market::TelegramBot::BotSpecialCheckout.validate_bot!(
                       environment: deploy_environment, actual_bot: actual_bot, configured_bot: telegram_username
                     )
                     market_api.customer_assertions(secret: special_settings.fetch("CHANNEL_ASSERTION_SECRET"))
                     ZeroXDA::Market::TelegramBot::BotSpecialCheckout::Configuration.new(
                       identity: ZeroXDA::Market::TelegramBot::NilxIdentityAPI.new(
                         base_url: special_settings.fetch("NILX_IDENTITY_URL"),
                         token: special_settings.fetch("NILX_PARTNER_TOKEN")
                       ),
                       link_url: special_settings.fetch("NILX_LINK_URL"),
                       confirmation_secret: special_settings.fetch("CHANNEL_ASSERTION_SECRET")
                     )
                   end
lab_origin = ENV["TRADING_LAB_ORIGIN"].to_s.strip
lab_token = ENV["TRADING_LAB_TOKEN"].to_s
raise "TRADING_LAB_ORIGIN and TRADING_LAB_TOKEN must both be present" if lab_origin.empty? != lab_token.empty?
trading_lab_api = unless lab_origin.empty?
                    ZeroXDA::Market::TelegramBot::TradingLabAPI.new(origin: lab_origin, token: lab_token)
                  end
# The same Hub credential the delivery relay uses: it lets a pressed offer button reach Prism.
hub_base_url = ENV["PRISM_HUB_BASE_URL"].to_s.strip
hub_token = ENV["PRISM_MARKET_HUB_TOKEN"].to_s
hub_client = unless hub_base_url.empty? || hub_token.empty?
               ZeroXDA::Market::TelegramBot::PrismHubClient.new(base_url: hub_base_url, token: hub_token)
             end
require_relative "lib/zero_x_da/market/telegram_bot/trading_telegram_api"
trading_telegram = ZeroXDA::Market::TelegramBot::TradingTelegramAPI.new(token: bot_token)
# Which message shows which opening, and how far the person has gone with it.
position_cards = ZeroXDA::Market::TelegramBot::PositionCards.new(
  state_dir: ENV["WATCH_LIST_STATE_DIR"].to_s.empty? ? nil : File.join(ENV["WATCH_LIST_STATE_DIR"], "cards")
)
require_relative "lib/zero_x_da/market/telegram_bot/close_digest"
close_digest = ZeroXDA::Market::TelegramBot::CloseDigest.new(
  telegram: trading_telegram, bot_username: telegram_username,
  directory: ENV["WATCH_LIST_STATE_DIR"].to_s.empty? ? nil : File.join(ENV["WATCH_LIST_STATE_DIR"], "closes")
)
# /trades: rendered through Prism Hub; needs Trading Lab and Hub.
trader_trades = if trading_lab_api && hub_client
                  ZeroXDA::Market::TelegramBot::TraderTrades.new(lab: trading_lab_api, hub: hub_client, telegram: trading_telegram)
                end
# Trader Watch subscription controls for the Market bot.
lead_watch = if trading_lab_api
               ZeroXDA::Market::TelegramBot::LeadWatchAlerts.new(
                 trading_lab_api: trading_lab_api, market_api: market_api, telegram_api: trading_telegram,
                 web_app_url: "#{public_url}/webapp/", list_state_dir: ENV["WATCH_LIST_STATE_DIR"], hub: hub_client,
                 close_digest: close_digest, trader_trades: trader_trades, cards: position_cards, bot_username: telegram_username
               )
             end
lead_watch&.start_bank_refresh
lead_watch&.start_card_refresh
# News of the BTC paper experiment for administrators who turned them on in the Mini App.
require_relative "lib/zero_x_da/market/telegram_bot/quant_alerts"
quant_alerts = if trading_lab_api
                 ZeroXDA::Market::TelegramBot::QuantAlerts.new(
                   trading_lab_api: trading_lab_api, market_api: market_api, telegram_api: trading_telegram,
                   web_app_url: "#{public_url}/webapp/",
                   directory: ENV["WATCH_LIST_STATE_DIR"].to_s.empty? ? nil : File.join(ENV["WATCH_LIST_STATE_DIR"], "quant")
                 ).start
               end
# A person's own paper game: /play and the news of it, in TradingGame's words.
game = if trading_lab_api
         game_news = ZeroXDA::Market::TelegramBot::GameNews.new(
           trading_lab_api: trading_lab_api, market_api: market_api, telegram_api: trading_telegram,
           directory: ENV["WATCH_LIST_STATE_DIR"].to_s.empty? ? nil : File.join(ENV["WATCH_LIST_STATE_DIR"], "game")
         ).start
         ZeroXDA::Market::TelegramBot::PaperGame.new(
           trading_lab_api: trading_lab_api, market_api: market_api, telegram_api: trading_telegram, news: game_news
         )
       end
# Sign in with aiaiaiai from the chat (/login): it connects the person's aiaiaiai account to their
# market user. AIS registers its callback, market.nilx.one/bot?provider=telegram, for the production
# bot alone. Its one-time transactions keep to the bot's state volume beside the watch lists.
aiaiaiai_login = if deploy_environment == "production"
                   state_dir = ENV["WATCH_LIST_STATE_DIR"].to_s
                   ZeroXDA::Market::TelegramBot::AiaiaiaiLogin.new(
                     sign_in: ZeroXDA::Market::TelegramBot::AiaiaiaiSignIn.new,
                     transactions: ZeroXDA::Market::TelegramBot::SignInTransactions.new(
                       directory: state_dir.empty? ? nil : File.join(state_dir, "sign-in")
                     ),
                     market_api: market_api,
                     telegram_api: telegram_api,
                     web_app_auth: ZeroXDA::Market::TelegramBot::TelegramWebAppAuth.new(
                       bot_token: bot_token, max_age_seconds: 2 * ZeroXDA::Market::TelegramBot::SignInTransactions::TTL
                     )
                   )
                 end
bot = ZeroXDA::Market::TelegramBot::Bot.new(
  aiaiaiai_login: aiaiaiai_login,
  lead_watch: lead_watch, trading_telegram: trading_telegram, game: game,
  special_checkout: special_checkout,
  market_api: market_api,
  telegram_api: telegram_api,
  web_app_url: "#{public_url}/webapp/",
  payments: payments,
  payment_terms: payment_terms,
  payment_support_text: payment_support_text
)
if trading_lab_api && ZeroXDA::Market::TelegramBot::OkxDemo.configured?
  bot.instance_variable_set(:@demo_lab, trading_lab_api)
  bot.extend(ZeroXDA::Market::TelegramBot::OkxDemo::Commands)
  ZeroXDA::Market::TelegramBot::OkxDemo.poll(telegram_api)
end
bot.extend(ZeroXDA::Market::TelegramBot::PersistentRuntime)
web_app_auth = ZeroXDA::Market::TelegramBot::TelegramWebAppAuth.new(
  bot_token: bot_token,
  max_age_seconds: Integer(ENV.fetch("TELEGRAM_WEBAPP_AUTH_MAX_AGE_SECONDS", "3600"))
)
recipient_picker = ZeroXDA::Market::TelegramBot::TelegramRecipientPicker.new(
  telegram_api: telegram_api
)
broker_order_notifier = ZeroXDA::Market::TelegramBot::BrokerOrderNotifier.new(
  market_api: market_api,
  telegram_api: telegram_api
)
require_relative "lib/zero_x_da/market/telegram_bot/live_spot"
live_spot = if deploy_environment == "production" && trading_lab_api && ENV["OKX_LIVE_ENABLED"] == "yes"
              ZeroXDA::Market::TelegramBot::LiveSpot.new(
                chat: ENV.fetch("OKX_LIVE_CHAT"), socket: ENV.fetch("OKX_LIVE_SOCKET"),
                telegram: trading_telegram, market: market_api
              ).start
            end
web_app_service = ZeroXDA::Market::TelegramBot::TelegramWebAppService.new(
  market_api: market_api,
  authentication: web_app_auth,
  environment: deploy_environment,
  trading_lab_api: trading_lab_api,
  quant_alerts: quant_alerts,
  live_spot: live_spot,
  special_checkout: special_checkout,
  recipient_picker: recipient_picker,
  broker_order_notifier: broker_order_notifier,
  payments: payments,
  payment_terms: payment_terms
)
mini_app = ZeroXDA::Market::TelegramBot::TelegramMiniApp.new(
  service: web_app_service,
  root: File.expand_path("webapp", __dir__),
  production_core: deploy_environment == "production",
  payment_terms: payment_terms
)
runtime_event_notifier = ZeroXDA::Market::TelegramBot::RuntimeEventNotifier.new(
  market_api: market_api,
  telegram_api: telegram_api
)
mini_app = ZeroXDA::Market::TelegramBot::RuntimeEventMiniApp.new(
  app: mini_app,
  authentication: web_app_auth,
  notifier: runtime_event_notifier,
  environment: deploy_environment
)

use ZeroXDA::Market::TelegramBot::OkxCallback
use Rack::CommonLogger, $stdout

bot_app = ZeroXDA::Market::TelegramBot::TelegramBotHTTPApp.new(
  bot: bot,
  webhook_secret: ENV.fetch("TELEGRAM_WEBHOOK_SECRET"),
  telegram_username: telegram_username,
  mini_app: mini_app,
  update_observer: recipient_picker,
  payment_handler: payments
)
if aiaiaiai_login
  bot_app = ZeroXDA::Market::TelegramBot::TelegramSignInEndpoint.new(
    app: bot_app, login: aiaiaiai_login, bot_username: telegram_username
  )
end
# Prism Hub hands Trader Watch messages to this bot (POST /api/v1/delivery). The bot makes the secret
# Hub signs them with itself, keeps it in memory and registers it with Hub, using the credential it
# already has for Hub: nothing is provisioned. Without that credential the route does not exist.
if hub_client
  delivery_secret = SecureRandom.hex(32)
  bot_app = ZeroXDA::Market::TelegramBot::PrismDeliveryEndpoint.new(
    app: bot_app, telegram_api: trading_telegram, secret: delivery_secret, close_digest: close_digest, cards: position_cards,
    trader_trades: trader_trades, closed_card: lead_watch&.method(:closed_card_text), bot_username: telegram_username
  )
  ZeroXDA::Market::TelegramBot::PrismDeliveryRegistration.new(
    hub_base_url: hub_base_url, token: hub_token, public_url: public_url, secret: delivery_secret
  ).start
  # Carries fresh openings of the traders brokers follow from Trading Lab to Prism Hub, which sends
  # them to each broker's private chat. It needs Trading Lab as well as Hub.
  if trading_lab_api
    ZeroXDA::Market::TelegramBot::PrismOpeningRelay.new(
      trading_lab_api: trading_lab_api, market_api: market_api,
      hub: hub_client, close_digest: close_digest, cards: position_cards,
      close_card: lead_watch && ->(chat_id, ref) { lead_watch.close_living_card(chat_id, ref) }
    ).start
  end
end

run bot_app
