# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require_relative "test_helper"
require "base64"
require "fileutils"
require "json"
require "openssl"
require "rack/mock"
require "securerandom"
require "tmpdir"
require "uri"
require "zero_x_da/market/telegram_bot/bot_aiaiaiai_login"
require "zero_x_da/market/telegram_bot/telegram_sign_in_endpoint"

module AiaiaiaiLoginFixtures
  TB = ZeroXDA::Market::TelegramBot
  NOW = Time.utc(2026, 12, 14, 12, 0, 0)
  BOT_TOKEN = "123456:market-bot-token"

  # AIS as the bot meets it: the /market page signs the person in and redirects
  # with a code; /token redeems it once against the PKCE verifier; the JWKS
  # holds a real Ed25519 key. `binding_for` is the Telegram account AIS has
  # linked to the aiaiaiai account that signs in (none by default).
  class FakeIssuer
    attr_accessor :binding_for, :init_data, :token_status, :claims_override, :sign_with
    attr_reader :token_forms

    def initialize
      @key = OpenSSL::PKey.generate_key("ED25519")
      @codes = {}
      @token_forms = []
      @token_status = 200
      @claims_override = {}
    end

    # The person signs in on the page the button opened. Returns the code and state AIS redirects with.
    def sign_in(url, sub: "pairwise-sub", pub_dress: "0x1abc")
      request = URI.decode_www_form(URI(url).query).to_h
      code = SecureRandom.hex(8)
      @codes[code] = request.merge("sub" => sub, "pub_dress" => pub_dress)
      [code, request.fetch("state")]
    end

    def call(verb, url, form)
      case [verb, URI(url).path]
      in [:get, "/.well-known/jwks.json"]
        x = Base64.urlsafe_encode64(@key.raw_public_key, padding: false)
        [200, JSON.generate(keys: [{ kty: "OKP", crv: "Ed25519", kid: "k1", alg: "EdDSA", x: x }])]
      in [:post, "/token"] then token(URI.decode_www_form(form).to_h)
      else [404, "{}"]
      end
    end

    private

    def token(form)
      @token_forms << form
      return [token_status, "{}"] unless token_status == 200

      request = @codes.delete(form["code"])
      challenge = Base64.urlsafe_encode64(OpenSSL::Digest::SHA256.digest(form["code_verifier"].to_s), padding: false)
      unless request && challenge == request["code_challenge"] && form["redirect_uri"] == request["redirect_uri"] &&
             form["client_id"] == "0xda-market"
        return [400, '{"error":"invalid_grant"}']
      end

      claims = { "iss" => "https://auth.aiaiaiai.org", "sub" => request["sub"], "aud" => "0xda-market",
                 "exp" => NOW.to_i + 300, "iat" => NOW.to_i, "nonce" => request["nonce"],
                 "pub_dress" => request["pub_dress"] }
      claims["telegram_binding"] = true if bound?(request, form)
      body = { "access_token" => "opaque", "token_type" => "Bearer", "id_token" => jwt(claims.merge(claims_override)) }
      body["telegram_init_data"] = init_data if init_data
      [200, JSON.generate(body)]
    end

    # AIS answers one bit: is the linked account the one the hint names, and did the exchange repeat the hint?
    def bound?(request, form)
      return false unless binding_for

      expected = TB::AiaiaiaiSignIn.binding_hint(nonce: request["nonce"], telegram_user_id: binding_for)
      request["telegram_binding_hint"] == expected && form["telegram_binding_hint"] == expected
    end

    def jwt(claims)
      header = b64(JSON.generate(alg: "EdDSA", typ: "JWT", kid: "k1"))
      payload = b64(JSON.generate(claims))
      "#{header}.#{payload}.#{b64((sign_with || @key).sign(nil, "#{header}.#{payload}"))}"
    end

    def b64(value) = Base64.urlsafe_encode64(value, padding: false)
  end

  class LinkingMarket < FakeMarketAPI
    attr_accessor :link_error, :linked
    attr_reader :links

    def initialize
      super
      @links = []
      @linked = true
    end

    def link_to_telegram(**arguments)
      @links << arguments
      raise link_error if link_error

      { "id" => ACTOR_USER_ID, "meta" => { "linked" => linked } }
    end
  end

  # Telegram's initData of a Mini App opened by this bot (or, with `token:`, by another bot).
  def init_data(user_id:, auth_date: NOW.to_i, token: BOT_TOKEN)
    fields = { "auth_date" => auth_date.to_s, "query_id" => "AAH-login",
               "user" => JSON.generate("id" => user_id, "first_name" => "Sasha", "language_code" => "uk") }
    secret = OpenSSL::HMAC.digest("SHA256", "WebAppData", token)
    fields["hash"] = OpenSSL::HMAC.hexdigest("SHA256", secret, fields.sort.map { |key, value| "#{key}=#{value}" }.join("\n"))
    URI.encode_www_form(fields)
  end
end

class AiaiaiaiLoginTest < Minitest::Test
  include AiaiaiaiLoginFixtures

  def setup
    @now = NOW
    clock = -> { @now }
    @issuer = FakeIssuer.new
    @market = LinkingMarket.new
    @telegram = FakeTelegramAPI.new
    @directory = Dir.mktmpdir
    @login = TB::AiaiaiaiLogin.new(
      sign_in: TB::AiaiaiaiSignIn.new(http: @issuer, clock: clock),
      transactions: TB::SignInTransactions.new(directory: @directory, clock: clock),
      market_api: @market, telegram_api: @telegram,
      web_app_auth: TB::TelegramWebAppAuth.new(bot_token: BOT_TOKEN, max_age_seconds: 1200, clock: clock)
    )
    @bot = TB::Bot.new(market_api: @market, telegram_api: @telegram, aiaiaiai_login: @login,
                       status_message_ttl: 0, server_start_notice_delay: 30)
    app = ->(_environment) { [200, { "content-type" => "text/plain" }, ["the bot's own app"]] }
    @http = Rack::MockRequest.new(
      TB::TelegramSignInEndpoint.new(app: app, login: @login, bot_username: "zeroxda_market_bot")
    )
  end

  def teardown
    FileUtils.remove_entry(@directory)
  end

  def test_login_sends_the_ais_sign_in_as_a_mini_app_naming_this_telegram_account
    invitation = invite

    assert_includes invitation.fetch(:text), "Кнопка діє один раз, 10 хвилин."
    button = invitation.dig(:reply_markup, :inline_keyboard, 0, 0)
    assert_equal "Увійти через aiaiaiai", button.fetch(:text)
    url = URI(button.dig(:web_app, :url))
    assert_equal %w[https auth.aiaiaiai.org /market], [url.scheme, url.host, url.path]
    query = URI.decode_www_form(url.query).to_h
    assert_equal({ "response_type" => "code", "redirect_uri" => "https://market.nilx.one/bot?provider=telegram",
                   "scope" => "openid pub_dress telegram_binding", "code_challenge_method" => "S256" },
                 query.slice("response_type", "redirect_uri", "scope", "code_challenge_method"))
    assert_equal [43, 43, 43], query.values_at("state", "nonce", "code_challenge").map(&:length)
    # AIS's formula (aiaiaiai-org/4x-ais docs/runtime.md), for the sender of /login.
    hint = OpenSSL::Digest::SHA256.digest("ais-telegram-binding-hint-v1\0" + query.fetch("nonce") + "\0" + "77")
    assert_equal Base64.urlsafe_encode64(hint, padding: false), query.fetch("telegram_binding_hint")
    assert_equal [77], @market.requests.map { |request| request.dig(:user, "id") }, "the market user exists first"
    refute_includes Dir.children(@directory).join, query.fetch("state"), "the state is not a file name"
  end

  def test_aiaiaiai_binding_links_the_account_and_tells_the_chat
    @issuer.binding_for = 77

    page = complete_sign_in

    assert_equal 200, page.status
    assert_equal [{ telegram_user_id: 77, provider: "aiaiaiai", provider_user_id: "pairwise-sub",
                    provider_data: { "pub_dress" => "0x1abc" } }], @market.links
    notice = @telegram.messages.last
    assert_equal 77, notice.fetch(:chat_id)
    assert_includes notice.fetch(:text), "Акаунт aiaiaiai 0x1abc підключено"
    assert_includes page.body, "Акаунт aiaiaiai 0x1abc підключено"
    assert_includes page.body, %(href="https://t.me/zeroxda_market_bot")
    assert_equal @issuer.token_forms.last.fetch("telegram_binding_hint"),
                 TB::AiaiaiaiSignIn.binding_hint(nonce: nonce_of_last_invite, telegram_user_id: 77)
  end

  def test_initdata_from_the_mini_app_proves_the_account_when_ais_has_no_telegram_link
    @issuer.init_data = init_data(user_id: 77, auth_date: NOW.to_i + 5)

    page = complete_sign_in

    assert_equal 200, page.status
    assert_equal ["pairwise-sub"], @market.links.map { |link| link.fetch(:provider_user_id) }
  end

  def test_nothing_is_linked_without_proof_that_this_telegram_account_signed_in
    {
      "no proof at all" => -> {},
      "AIS links another Telegram account" => -> { @issuer.binding_for = 78 },
      "initData of another person" => -> { @issuer.init_data = init_data(user_id: 78) },
      "initData from before /login" => -> { @issuer.init_data = init_data(user_id: 77, auth_date: NOW.to_i - 600) },
      "initData of another bot" => -> { @issuer.init_data = init_data(user_id: 77, token: "999:other-bot") },
      "initData that is not Telegram's" => -> { @issuer.init_data = "user=%7B%22id%22%3A77%7D&hash=00" }
    }.each do |case_name, arrange|
      @issuer.binding_for = nil
      @issuer.init_data = nil
      arrange.call

      page = complete_sign_in

      assert_equal 403, page.status, case_name
      assert_empty @market.links, case_name
      assert_includes @telegram.messages.last.fetch(:text), "Не вдалося підтвердити", case_name
    end
  end

  def test_core_never_merges_and_the_person_is_told_why
    @issuer.binding_for = 77
    {
      "identity_linked_elsewhere" => [409, "Ми нічого не об'єднували"],
      "provider_already_linked" => [409, "вже підключено інший акаунт aiaiaiai"],
      "user_not_active" => [403, "неактивний"],
      "market_api_error" => [503, "не відповіли"]
    }.each do |code, (status, words)|
      @market.link_error = TB::MarketAPI::Error.new("refused", code: code, status: status)

      page = complete_sign_in

      assert_equal status, page.status, code
      assert_includes @telegram.messages.last.fetch(:text), words, code
      assert_includes page.body, CGI.escapeHTML(words), code
    end
  end

  def test_an_account_already_connected_to_this_person_says_so
    @issuer.binding_for = 77
    @market.linked = false

    page = complete_sign_in

    assert_equal 200, page.status
    assert_includes @telegram.messages.last.fetch(:text), "уже підключено до твого акаунту маркету"
  end

  def test_a_transaction_is_spent_once_and_lives_ten_minutes
    @issuer.binding_for = 77
    code, state = @issuer.sign_in(invite_url)
    assert_equal 200, callback(code: code, state: state).status
    # A spent state has no transaction to name the language; the browser does.
    replay = callback(code: code, state: state, language: "uk-UA,uk;q=0.9")
    assert_equal 400, replay.status
    assert_includes replay.body, "застаріло або вже використане"
    assert_equal 1, @issuer.token_forms.length, "a spent state never reaches the issuer"

    code, state = @issuer.sign_in(invite_url)
    @now = NOW + 601
    assert_equal 400, callback(code: code, state: state).status
    assert_equal 1, @issuer.token_forms.length
    assert_equal 1, @market.links.length
  end

  def test_a_cancelled_sign_in_spends_the_transaction_quietly
    code, state = @issuer.sign_in(invite_url)
    sent = @telegram.messages.length

    assert_equal 400, callback(error: "access_denied", state: state).status
    assert_equal sent, @telegram.messages.length
    assert_equal 400, callback(code: code, state: state).status
    assert_empty @issuer.token_forms
  end

  def test_an_issuer_failure_or_a_bad_token_changes_nothing
    @issuer.binding_for = 77
    {
      "the issuer is down" => -> { @issuer.token_status = 503 },
      "another audience" => -> { @issuer.claims_override = { "aud" => "0x1" } },
      "another issuer" => -> { @issuer.claims_override = { "iss" => "https://evil.example" } },
      "another nonce" => -> { @issuer.claims_override = { "nonce" => "replayed" } },
      "an expired token" => -> { @issuer.claims_override = { "exp" => NOW.to_i - 120 } },
      "a foreign signature" => -> { @issuer.sign_with = OpenSSL::PKey.generate_key("ED25519") }
    }.each do |case_name, arrange|
      @issuer.token_status = 200
      @issuer.claims_override = {}
      @issuer.sign_with = nil
      arrange.call

      page = complete_sign_in

      assert_equal 503, page.status, case_name
      assert_empty @market.links, case_name
      assert_includes @telegram.messages.last.fetch(:text), "Нічого не змінилося", case_name
    end
  end

  def test_the_page_never_repeats_the_code_and_closes_the_mini_app_under_a_strict_policy
    @issuer.binding_for = 77
    code, state = @issuer.sign_in(invite_url)

    page = callback(code: code, state: state)

    refute_includes page.body, code
    refute_includes page.body, state
    assert_equal "no-referrer", page.headers["referrer-policy"]
    assert_equal "no-store", page.headers["cache-control"]
    policy = page.headers["content-security-policy"]
    assert_includes policy, "default-src 'none'"
    assert_includes policy, "frame-ancestors https://web.telegram.org"
    script = page.body[%r{<script>(.*)</script>}m, 1]
    assert_includes policy, "'sha256-#{Base64.strict_encode64(OpenSSL::Digest::SHA256.digest(script))}'"
    style = page.body[%r{<style>(.*)</style>}m, 1]
    assert_includes policy, "'sha256-#{Base64.strict_encode64(OpenSSL::Digest::SHA256.digest(style))}'"
  end

  def test_the_address_without_a_state_opens_the_bot_and_everything_else_is_the_apps
    opened = @http.get("/?provider=telegram")
    assert_equal [302, "https://t.me/zeroxda_market_bot?start=login"], [opened.status, opened.headers["location"]]
    assert_equal 404, @http.get("/?provider=whatsapp").status
    assert_equal 404, @http.get("/?provider[]=telegram").status
    ["/", "/health", "/?start=1"].each { |path| assert_equal "the bot's own app", @http.get(path).body, path }
    assert_equal "the bot's own app", @http.post("/?provider=telegram&state=x").body
  end

  def test_an_unknown_state_says_so_in_the_browsers_language
    page = @http.get("/?provider=telegram&state=#{'a' * 43}&code=c", "HTTP_ACCEPT_LANGUAGE" => "en-GB,en;q=0.8")

    assert_equal 400, page.status
    assert_includes page.body, "This sign-in link has expired or was already used."
    assert_empty @telegram.messages
  end

  def test_login_is_for_a_private_chat
    @bot.handle(update("/login", chat_id: -100_500, chat_type: "supergroup"))

    assert_equal "Надішли мені /login в особистому чаті.", @telegram.messages.last.fetch(:text)
    assert_nil @telegram.messages.last[:reply_markup]
    assert_empty Dir.children(@directory)
  end

  def test_the_deep_link_starts_the_same_sign_in
    @bot.handle(update("/start login"))

    url = @telegram.messages.last.dig(:reply_markup, :inline_keyboard, 0, 0, :web_app, :url)
    assert url.start_with?("https://auth.aiaiaiai.org/market?")
  end

  def test_without_the_sign_in_login_is_not_a_command
    bot = TB::Bot.new(market_api: @market, telegram_api: @telegram, status_message_ttl: 0)

    bot.handle(update("/login"))

    assert(@telegram.messages.none? { |sent| sent.dig(:reply_markup, :inline_keyboard, 0, 0, :web_app) })
  end

  private

  def update(text, user_id: 77, chat_id: user_id, chat_type: "private", language_code: "uk")
    { "message" => { "message_id" => 10, "text" => text,
                     "from" => { "id" => user_id, "first_name" => "Sasha", "language_code" => language_code },
                     "chat" => { "id" => chat_id, "type" => chat_type } } }
  end

  def invite
    @bot.handle(update("/login"))
    @telegram.messages.last
  end

  def invite_url = invite.dig(:reply_markup, :inline_keyboard, 0, 0, :web_app, :url)

  def nonce_of_last_invite
    url = @telegram.messages.reverse.find { |sent| sent.dig(:reply_markup, :inline_keyboard, 0, 0, :web_app) }
                   .dig(:reply_markup, :inline_keyboard, 0, 0, :web_app, :url)
    URI.decode_www_form(URI(url).query).to_h.fetch("nonce")
  end

  # AIS redirects to market.nilx.one/bot?provider=telegram&code=…&state=…; the bot receives /?provider=telegram&….
  def callback(language: nil, **query)
    @http.get("/?#{URI.encode_www_form({ provider: 'telegram' }.merge(query))}",
              language ? { "HTTP_ACCEPT_LANGUAGE" => language } : {})
  end

  # Signs in through the button and returns the page; whatever the outcome, the log never holds the code or state.
  def complete_sign_in
    code, state = @issuer.sign_in(invite_url)
    page = nil
    _, log = capture_io { page = callback(code: code, state: state) }
    [code, state].each { |secret| refute_includes log, secret }
    page
  end
end

class SignInTransactionsTest < Minitest::Test
  TB = ZeroXDA::Market::TelegramBot

  def setup
    @now = Time.utc(2026, 12, 14, 12, 0, 0)
    @directory = Dir.mktmpdir
  end

  def teardown
    FileUtils.remove_entry(@directory)
  end

  def test_a_transaction_survives_a_restart_and_is_taken_once
    state, record = store.create(telegram_user_id: 77, chat_id: "77", locale: "uk_UA")

    taken = store.take(state)

    assert_equal record, taken
    assert_equal [77, 77, "uk_UA"], [taken.telegram_user_id, taken.chat_id, taken.locale]
    assert_nil store.take(state)
    assert_empty Dir.children(@directory)
  end

  def test_files_are_private_and_never_named_by_the_state
    state, = store.create(telegram_user_id: 77, chat_id: 77, locale: "en_US")

    entries = Dir.children(@directory)
    assert_equal 1, entries.length
    entry = entries.first
    assert_equal 0o600, File.stat(File.join(@directory, entry)).mode & 0o777
    assert_equal 0o700, File.stat(@directory).mode & 0o777
    refute_includes entry, state
    refute_includes File.read(File.join(@directory, entry)), state
  end

  def test_concurrent_callbacks_with_one_state_get_one_transaction
    transactions = store
    state, = transactions.create(telegram_user_id: 77, chat_id: 77, locale: "en_US")

    taken = Array.new(8) { Thread.new { transactions.take(state) } }.map(&:value)

    assert_equal 1, taken.compact.length
  end

  def test_an_expired_transaction_is_refused_and_swept
    old, = store.create(telegram_user_id: 77, chat_id: 77, locale: "en_US")
    @now += 601
    fresh, = store.create(telegram_user_id: 78, chat_id: 78, locale: "en_US")

    assert_equal 1, Dir.children(@directory).length, "creating sweeps what has expired"
    assert_nil store.take(old)
    assert_equal 78, store.take(fresh).telegram_user_id
  end

  def test_anything_but_a_state_is_refused_without_touching_the_disk
    store.create(telegram_user_id: 77, chat_id: 77, locale: "en_US")

    ["", "short", "../../etc/passwd", "a" * 44, nil, ["a" * 43]].each { |value| assert_nil store.take(value) }
    assert_equal 1, Dir.children(@directory).length
  end

  def test_without_a_directory_transactions_live_in_the_process
    transactions = TB::SignInTransactions.new(clock: -> { @now })
    state, record = transactions.create(telegram_user_id: 77, chat_id: 77, locale: "en_US")

    assert_equal record, transactions.take(state)
    assert_nil transactions.take(state)
  end

  private

  def store = TB::SignInTransactions.new(directory: @directory, clock: -> { @now })
end
