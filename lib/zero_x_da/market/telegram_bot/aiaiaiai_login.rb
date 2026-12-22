# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require_relative "namespace"

require_relative "aiaiaiai_login_messages"
require_relative "aiaiaiai_sign_in"
require_relative "market_api"
require_relative "sign_in_transactions"
require_relative "telegram_api"
require_relative "telegram_web_app_auth"

module ZeroXDA::Market::TelegramBot
  # Connects a person's aiaiaiai account to their market user from the chat,
  # so signing in at market.nilx.one with aiaiaiai reaches the same user as
  # this bot.
  #
  # 1. /login (or the deep link /start login) in the person's private chat
  #    makes a one-time transaction and sends AIS's sign-in as a Mini App
  #    button. It names the Telegram account it expects with
  #    `telegram_binding_hint`.
  # 2. AIS returns to /?provider=telegram with the code. The bot takes the
  #    transaction by its state, redeems the code with the PKCE verifier and
  #    verifies the id_token.
  # 3. It links only with proof that the person who signed in is this
  #    Telegram account: AIS's `telegram_binding` (the aiaiaiai account is
  #    linked to it), or Telegram's initData from the Mini App, signed for this
  #    bot and opened after /login. A button sent on to someone else proves
  #    neither, so it cannot attach their aiaiaiai account to this person.
  # 4. Core links the identity to this Telegram account's user. It never
  #    merges two users: an aiaiaiai account that already has its own market
  #    user stays apart, and the person is told so.
  class AiaiaiaiLogin
    PROVIDER = "aiaiaiai"
    # initData must come from a Mini App opened after /login, give or take this much clock skew.
    INIT_DATA_SKEW = 60
    REFUSALS = {
      "identity_linked_elsewhere" => :linked_elsewhere,
      "provider_already_linked" => :other_account_linked,
      "user_not_active" => :inactive
    }.freeze
    # Outcomes the chat is not told about: nothing happened that it does not already know.
    QUIET = %i[expired cancelled failed].freeze

    Screen = Struct.new(:text, :reply_markup, keyword_init: true)
    # What the page after the callback says, in which language (nil: unknown),
    # and the pub_dress of the account it connected, if any.
    Outcome = Data.define(:key, :locale, :dress) do
      def initialize(key:, locale: nil, dress: nil) = super
    end

    def initialize(sign_in:, transactions:, market_api:, telegram_api:, web_app_auth:)
      @sign_in = sign_in
      @transactions = transactions
      @market_api = market_api
      @telegram_api = telegram_api
      @web_app_auth = web_app_auth
    end

    # The invitation for a private chat; the caller has checked that it is one.
    def start(user:, chat:, locale:)
      # The Telegram account's market user must exist before anything is linked to it.
      @market_api.authenticate_telegram(user: user, chat: chat)
      state, record = @transactions.create(telegram_user_id: user.fetch("id"), chat_id: chat.fetch("id"),
                                           locale: locale)
      url = @sign_in.authorization_url(state: state, nonce: record.nonce, verifier: record.verifier,
                                       telegram_user_id: record.telegram_user_id)
      Screen.new(
        text: AiaiaiaiLoginMessages.text(:invite, locale),
        reply_markup: { inline_keyboard: [[{ text: AiaiaiaiLoginMessages.text(:button, locale), web_app: { url: url } }]] }
      )
    end

    # params: the callback's query. Tells the chat the outcome when there is
    # one, and returns what the page should say.
    def complete(params)
      record = @transactions.take(params["state"].to_s)
      return Outcome.new(key: :expired) unless record
      return finish(record, :cancelled) if params.key?("error")

      code = params["code"]
      return finish(record, :failed) unless code.is_a?(String) && !code.empty? && code.bytesize <= 512

      result = @sign_in.exchange(code: code, verifier: record.verifier, nonce: record.nonce,
                                 telegram_user_id: record.telegram_user_id)
      unless same_telegram_account?(result, record)
        warn "aiaiaiai sign-in not linked: no proof that this Telegram account signed in"
        return finish(record, :unverified)
      end

      user = @market_api.link_to_telegram(
        telegram_user_id: record.telegram_user_id, provider: PROVIDER,
        provider_user_id: result.claims.fetch("sub"), provider_data: result.claims.slice("pub_dress")
      )
      OkxDemo.login(record.telegram_user_id, result.claims.fetch("sub")) if defined?(OkxDemo)
      finish(record, user.dig("meta", "linked") == false ? :already_linked : :linked,
             dress: result.claims["pub_dress"])
    rescue AiaiaiaiSignIn::Error => error
      warn "aiaiaiai sign-in failed: #{error.message}"
      finish(record, :unavailable)
    rescue MarketAPI::Error => error
      warn "aiaiaiai link refused: #{error.code}"
      finish(record, REFUSALS.fetch(error.code.to_s, :unavailable))
    end

    private

    def same_telegram_account?(result, record)
      return true if result.claims["telegram_binding"] == true
      return false unless result.telegram_init_data

      session = @web_app_auth.verify(result.telegram_init_data)
      session.user["id"].to_s == record.telegram_user_id.to_s &&
        session.auth_date.to_i >= record.created_at - INIT_DATA_SKEW
    rescue TelegramWebAppAuth::Invalid
      false
    end

    def finish(record, key, dress: nil)
      return Outcome.new(key: key) unless record

      notify(record, key, dress) unless QUIET.include?(key)
      Outcome.new(key: key, locale: record.locale, dress: dress)
    end

    def notify(record, key, dress)
      @telegram_api.send_message(chat_id: record.chat_id,
                                 text: AiaiaiaiLoginMessages.text(key, record.locale, dress: dress))
    rescue TelegramAPI::Error => error
      warn "aiaiaiai sign-in notice failed: #{error.message}"
    end
  end
end
