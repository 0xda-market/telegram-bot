# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require_relative "namespace"

require "base64"
require "cgi"
require "openssl"
require "rack"
require_relative "aiaiaiai_login"
require_relative "aiaiaiai_login_messages"
require_relative "bot_identity"
require_relative "locale"

module ZeroXDA::Market::TelegramBot
  # A messenger's sign-in address on market.nilx.one is /bot?provider=<name>;
  # this bot receives it as /?provider=<name>. For Telegram it is two things:
  #
  # - without a state, the way in: it opens this bot on /start login;
  # - with AIS's state (and code or error), the callback of the chat sign-in
  #   (AiaiaiaiLogin). It answers with a short page; inside Telegram the page
  #   closes the Mini App, whose chat has just been told the outcome.
  #
  # Every other provider is unknown here, and every other request is the app's.
  class TelegramSignInEndpoint
    PROVIDER = "telegram"
    STATUS = {
      linked: 200, already_linked: 200, expired: 400, cancelled: 400, failed: 400, unverified: 403,
      inactive: 403, linked_elsewhere: 409, other_account_linked: 409, unavailable: 503
    }.freeze
    # Leaves the code and state out of the address bar and history; inside Telegram, closes the Mini App.
    SCRIPT = "(function(){try{history.replaceState(null,'',location.pathname)}catch(e){}" \
             "var app=window.Telegram&&window.Telegram.WebApp;" \
             "if(app&&app.initData){app.ready();setTimeout(function(){app.close()},1500)}})();"
    STYLE = "body{margin:0;padding:24px;font:17px/1.5 system-ui,sans-serif;max-width:32rem}" \
            "a{display:inline-block;margin-top:16px}"
    POLICY = "default-src 'none'; " \
             "script-src https://telegram.org 'sha256-#{Base64.strict_encode64(OpenSSL::Digest::SHA256.digest(SCRIPT))}'; " \
             "style-src 'sha256-#{Base64.strict_encode64(OpenSSL::Digest::SHA256.digest(STYLE))}'; " \
             "base-uri 'none'; form-action 'none'; frame-ancestors https://web.telegram.org"

    def initialize(app:, login:, bot_username:)
      @app = app
      @login = login
      @bot_username = TelegramBotIdentity.validate!(bot_username)
    end

    def call(environment)
      request = Rack::Request.new(environment)
      return @app.call(environment) unless request.get? && request.path_info == "/"

      params = request.GET
      return @app.call(environment) unless params.key?("provider")
      return not_found unless params["provider"] == PROVIDER
      return open_bot unless params.key?("state")

      page(callback(params), request)
    rescue Rack::BadRequest
      not_found
    end

    private

    def callback(params)
      @login.complete(params)
    rescue StandardError => error
      warn "aiaiaiai sign-in callback failed: #{error.class}"
      AiaiaiaiLogin::Outcome.new(key: :unavailable)
    end

    def open_bot
      [302, { "location" => "https://t.me/#{@bot_username}?start=login", "cache-control" => "no-store",
              "content-length" => "0" }, []]
    end

    def not_found
      [404, { "content-type" => "text/plain; charset=utf-8", "cache-control" => "no-store" }, ["not found\n"]]
    end

    def page(outcome, request)
      locale = outcome.locale || Locale.resolve(request.get_header("HTTP_ACCEPT_LANGUAGE").to_s.split(",").first)
      text = CGI.escapeHTML(AiaiaiaiLoginMessages.text(outcome.key, locale, dress: outcome.dress))
      back = CGI.escapeHTML(AiaiaiaiLoginMessages.text(:back, locale))
      language = Locale.normalize(locale).split("_").first
      html = <<~HTML
        <!doctype html><html lang="#{language}"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>0xda-market</title><style>#{STYLE}</style>
        <script src="https://telegram.org/js/telegram-web-app.js"></script></head>
        <body><p>#{text}</p><a href="https://t.me/#{@bot_username}">#{back}</a><script>#{SCRIPT}</script></body></html>
      HTML
      [STATUS.fetch(outcome.key, 503), {
        "content-type" => "text/html; charset=utf-8", "cache-control" => "no-store",
        "content-security-policy" => POLICY, "referrer-policy" => "no-referrer",
        "x-content-type-options" => "nosniff"
      }, [html]]
    end
  end
end
