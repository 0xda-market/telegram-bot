# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require_relative "namespace"

require "base64"
require "json"
require "net/http"
require "openssl"
require "uri"

module ZeroXDA::Market::TelegramBot
  # The aiaiaiai AIS sign-in of 0xda-market from the chat: OIDC code + PKCE
  # as the public client `0xda-market`, with AIS's Telegram chat login
  # (scope `telegram_binding`, aiaiaiai-org/4x-ais docs/runtime.md). The
  # id_token is EdDSA, checked against the issuer's JWKS.
  class AiaiaiaiSignIn
    ISSUER = "https://auth.aiaiaiai.org"
    CLIENT_ID = "0xda-market"
    # The market entry on AIS: the path pins the client.
    ENTRY_PATH = "/market"
    # The client's `telegram_binding_redirect_uri` in the AIS registry, the only
    # redirect that may ask for `telegram_binding`. market.nilx.one hands
    # /bot?provider=telegram to this bot as /?provider=telegram.
    REDIRECT_URI = "https://market.nilx.one/bot?provider=telegram"
    SCOPE = "openid pub_dress telegram_binding"
    HINT_DOMAIN = "ais-telegram-binding-hint-v1"
    JWKS_TTL = 600
    CLOCK_SKEW = 60

    class Error < StandardError; end

    # claims: the verified id_token. telegram_init_data: Telegram's initData of
    # the Mini App the person signed in from, unverified (AIS holds no bot token).
    Result = Data.define(:claims, :telegram_init_data)

    # Names the Telegram account this sign-in expects without disclosing it:
    # base64url(SHA-256("ais-telegram-binding-hint-v1" 0x00 nonce 0x00 id)).
    def self.binding_hint(nonce:, telegram_user_id:)
      digest = OpenSSL::Digest::SHA256.digest("#{HINT_DOMAIN}\0#{nonce}\0#{Integer(telegram_user_id.to_s, 10)}")
      Base64.urlsafe_encode64(digest, padding: false)
    end

    def initialize(issuer: ISSUER, http: nil, clock: -> { Time.now })
      @issuer = issuer
      @http = http || method(:default_http)
      @clock = clock
      @keys = nil
      @keys_at = nil
      @keys_lock = Mutex.new
    end

    def authorization_url(state:, nonce:, verifier:, telegram_user_id:)
      query = URI.encode_www_form(
        response_type: "code", redirect_uri: REDIRECT_URI, scope: SCOPE, state: state, nonce: nonce,
        code_challenge: Base64.urlsafe_encode64(OpenSSL::Digest::SHA256.digest(verifier), padding: false),
        code_challenge_method: "S256",
        telegram_binding_hint: self.class.binding_hint(nonce: nonce, telegram_user_id: telegram_user_id)
      )
      "#{@issuer}#{ENTRY_PATH}?#{query}"
    end

    # Redeems the code with the PKCE verifier and the same hint: AIS adds
    # `telegram_binding: true` only when both match the sign-in.
    def exchange(code:, verifier:, nonce:, telegram_user_id:)
      form = URI.encode_www_form(
        grant_type: "authorization_code", code: code, redirect_uri: REDIRECT_URI, code_verifier: verifier,
        client_id: CLIENT_ID,
        telegram_binding_hint: self.class.binding_hint(nonce: nonce, telegram_user_id: telegram_user_id)
      )
      status, body = @http.call(:post, "#{@issuer}/token", form)
      raise Error, "token exchange failed (#{status})" unless status == 200

      document = JSON.parse(body)
      raise Error, "token response is not an object" unless document.is_a?(Hash)

      token = document["id_token"]
      raise Error, "no id_token" unless token.is_a?(String)

      init_data = document["telegram_init_data"]
      Result.new(claims: verify(token, nonce: nonce),
                 telegram_init_data: init_data.is_a?(String) && !init_data.empty? ? init_data : nil)
    rescue JSON::ParserError
      raise Error, "token response is not JSON"
    end

    def verify(token, nonce:)
      header64, claims64, signature64 = token.split(".", -1)
      raise Error, "malformed id_token" unless signature64 && token.count(".") == 2

      header = JSON.parse(decode(header64))
      raise Error, "unexpected algorithm" unless header.is_a?(Hash) && header["alg"] == "EdDSA"

      key = key_for(header["kid"])
      raise Error, "bad id_token signature" unless key.verify(nil, decode(signature64), "#{header64}.#{claims64}")

      claims = JSON.parse(decode(claims64))
      raise Error, "malformed id_token" unless claims.is_a?(Hash)

      check(claims, nonce)
      claims
    rescue JSON::ParserError, ArgumentError, OpenSSL::PKey::PKeyError
      raise Error, "malformed id_token"
    end

    private

    def check(claims, nonce)
      now = @clock.call.to_i
      checks = {
        "issuer" => claims["iss"] == @issuer,
        "audience" => Array(claims["aud"]) == [CLIENT_ID],
        "expiry" => claims["exp"].is_a?(Integer) && claims["exp"] > now - CLOCK_SKEW,
        "issued at" => claims["iat"].is_a?(Integer) && claims["iat"] <= now + CLOCK_SKEW,
        "nonce" => claims["nonce"].is_a?(String) && OpenSSL.secure_compare(claims["nonce"], nonce),
        "subject" => claims["sub"].is_a?(String) && !claims["sub"].empty?
      }
      failed = checks.reject { |_, ok| ok }.keys
      raise Error, "id_token #{failed.join(', ')} rejected" unless failed.empty?
    end

    def key_for(kid)
      key = jwks[kid]
      return key if key

      # A rotated key: read the set once more before refusing.
      @keys_lock.synchronize { @keys = nil }
      jwks.fetch(kid) { raise Error, "unknown signing key" }
    end

    def jwks
      @keys_lock.synchronize do
        now = @clock.call.to_i
        return @keys if @keys && now - @keys_at < JWKS_TTL

        status, body = @http.call(:get, "#{@issuer}/.well-known/jwks.json", nil)
        raise Error, "jwks unavailable (#{status})" unless status == 200

        @keys = JSON.parse(body).fetch("keys").each_with_object({}) do |jwk, keys|
          next unless jwk.is_a?(Hash) && jwk["kty"] == "OKP" && jwk["crv"] == "Ed25519"

          raw = decode(jwk.fetch("x"))
          keys[jwk["kid"]] = OpenSSL::PKey.new_raw_public_key("ED25519", raw) if raw.bytesize == 32
        end
        @keys_at = now
        @keys
      end
    rescue JSON::ParserError, KeyError, NoMethodError, TypeError
      raise Error, "jwks unreadable"
    end

    def decode(part)
      value = part.to_s
      Base64.urlsafe_decode64(value + ("=" * ((4 - (value.length % 4)) % 4)))
    end

    def default_http(verb, url, form)
      uri = URI(url)
      Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", open_timeout: 5, read_timeout: 10) do |http|
        request = verb == :post ? Net::HTTP::Post.new(uri) : Net::HTTP::Get.new(uri)
        if form
          request["content-type"] = "application/x-www-form-urlencoded"
          request.body = form
        end
        response = http.request(request)
        [response.code.to_i, response.body.to_s]
      end
    rescue IOError, SocketError, SystemCallError, Timeout::Error, OpenSSL::SSL::SSLError, Net::HTTPBadResponse,
           Net::ProtocolError => error
      raise Error, "issuer unreachable (#{error.class})"
    end
  end
end
