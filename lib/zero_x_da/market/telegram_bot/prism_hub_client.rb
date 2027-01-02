# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require_relative "namespace"

require "json"
require "net/http"
require "openssl"
require "timeout"
require "uri"

module ZeroXDA::Market::TelegramBot
  # What the Market bot asks of Prism Hub on behalf of one broker: a Hub identity and personal
  # workspace, the bot's own instance there, a private chat bound to Trader Watch, and the delivery
  # of one rendered opening to that chat. Authenticates with the bot's own Hub credential.
  #
  # Failures are told apart by what the caller should do about them:
  # - Unauthorized: this bot's credential is not accepted. Nothing can be delivered; fix it.
  # - Denied: Hub refuses this person or destination (no binding, not a member). Set it up again.
  # - Rejected: the request itself will never succeed as sent (an opening that expired).
  # - Unavailable: this request did not succeed for now. Try it again later.
  # - Unreachable: no connection to Hub at all, so no other request would fare better.
  class PrismHubClient
    # `status` is the HTTP status Hub answered with, or nil when it gave no answer. `code` is Hub's stable
    # error name (`hub.records.offer_closed`), or nil when it gave none.
    class Error < StandardError
      attr_reader :status, :code

      def initialize(message = nil, status: nil, code: nil)
        super(message)
        @status = status
        @code = code
      end
    end
    Unauthorized = Class.new(Error)
    Denied = Class.new(Error)
    Rejected = Class.new(Error)
    Unavailable = Class.new(Error)
    Unreachable = Class.new(Unavailable)
    # The connection never opened. Any later failure belongs to the one request that met it.
    NO_CONNECTION = [Net::OpenTimeout, SocketError, Errno::ECONNREFUSED, Errno::EHOSTUNREACH, Errno::ENETUNREACH].freeze

    PROVIDER = "telegram"
    PROVIDER_SCOPE = "global"
    CHANNEL = "market.trader-watch"

    def initialize(base_url:, token:, transport: PrismHubClient.method(:post))
      base = URI.parse(base_url.to_s)
      unless base.is_a?(URI::HTTPS) && base.hostname && !base.userinfo && !base.query && !base.fragment
        raise ArgumentError, "a trusted HTTPS Hub base URL is required"
      end
      raise ArgumentError, "Market Hub credential required" if token.to_s.strip.empty?

      @base = base
      @token = token.to_s
      @transport = transport
    end

    # The person's personal workspace, created on first use (Hub's actors:onboard).
    def onboard(telegram_user_id:)
      call("/api/v1/actors/onboard", subject(telegram_user_id)).dig("actor", "workspace_id").tap do |workspace|
        raise Unavailable, "Hub returned no workspace" unless workspace.is_a?(String) && !workspace.empty?
      end
    end

    # Makes sure this bot has its own instance in the person's workspace, which binding needs.
    def ensure_bot_instance(telegram_user_id:)
      call("/api/v1/bot-instances/personal/status", subject(telegram_user_id))
      true
    end

    # Points the Trader Watch channel of the person's workspace at their private chat.
    def bind_private_chat(workspace_id:, telegram_user_id:, chat_id:)
      raise ArgumentError, "a private chat id is positive" unless chat_id.is_a?(Integer) && chat_id.positive?

      call("/api/v1/telegram/surfaces/bind",
           subject(telegram_user_id).merge("workspace_id" => workspace_id, "logical_channel" => CHANNEL, "chat_id" => chat_id))
      true
    end

    # Hands one validated opening (see TraderWatchPreview.opening) to Hub for the bound chat.
    # `offers` are actions the person may take on the message, as [{ "id", "ref" }]; Hub hands them back
    # to this bot's delivery endpoint to be drawn.
    # `edit_message_id` asks Hub to change that earlier message of this bot instead of sending a new one.
    def deliver_opening(workspace_id:, opening:, offers: [], edit_message_id: nil)
      artifact_id = opening.dig("artifact", "artifact_id")
      document = opening.merge("workspace_id" => workspace_id)
      document = document.merge("offers" => offers) unless offers.empty?
      document = document.merge("edit_message_id" => edit_message_id) if edit_message_id
      receipt = call("/api/v1/trader-watch/private-delivery", document)
      raise Unavailable, "Hub receipt mismatch" unless receipt == { "status" => "sent", "artifact_id" => artifact_id }

      true
    end

    # Brings one record into Prism (idempotent for the same record). Returns Hub's view of it.
    def issue_record(kind:, subject:, body:, keys:, offers:)
      receipt = call("/api/v1/records", { "kind" => kind, "subject" => subject, "body" => body, "keys" => keys, "offers" => offers })
      unless receipt["kind"] == kind && receipt["subject"] == subject && receipt["version"].is_a?(Integer) && receipt["version"].positive?
        raise Unavailable, "Hub record receipt mismatch"
      end
      receipt
    end

    # Where one of our own records stands (version, status, offers, body, keys), or nil when there is none.
    def read_record(kind:, subject:)
      receipt = call("/api/v1/records/read", { "kind" => kind, "subject" => subject })
      unless receipt["kind"] == kind && receipt["subject"] == subject && receipt["version"].is_a?(Integer) && receipt["body"].is_a?(Hash)
        raise Unavailable, "Hub record receipt mismatch"
      end
      receipt
    rescue Rejected => error
      raise unless error.code == "hub.records.not_found"

      nil
    end

    # Gives one of our records a new body (`superseded`) on top of the version we saw. Raises Rejected
    # (`hub.records.stale_version`) when it moved on meanwhile.
    def supersede_record(kind:, subject:, expected:, body:)
      receipt = call("/api/v1/records/revise", { "kind" => kind, "subject" => subject, "expected" => expected, "event" => "superseded", "body" => body })
      raise Unavailable, "Hub record receipt mismatch" unless receipt["version"].is_a?(Integer) && receipt["version"] > expected

      receipt
    end

    # Reports that a person (an opaque reference of ours) took an offer a record of ours carries. Raises
    # Rejected with code `hub.records.already_acted`, `hub.records.offer_closed` or `hub.records.not_found`.
    def act_record(kind:, subject:, offer:, actor:)
      call("/api/v1/records/act", { "kind" => kind, "subject" => subject, "offer" => offer, "actor" => actor })
    end

    def self.post(uri, token, body)
      request = Net::HTTP::Post.new(uri.request_uri)
      request["authorization"] = "Bearer #{token}"
      request["content-type"] = "application/json"
      request["accept"] = "application/json"
      request.body = body
      response = Net::HTTP.start(uri.hostname, uri.port, use_ssl: true, open_timeout: 3, read_timeout: 15) { |http| http.request(request) }
      [response.code.to_i, response.body.to_s]
    end

    private

    def subject(telegram_user_id)
      { "provider" => PROVIDER, "provider_scope" => PROVIDER_SCOPE, "subject_id" => telegram_user_id.to_s }
    end

    def call(path, body)
      uri = @base.dup.tap { |address| address.path = "#{@base.path.delete_suffix("/")}#{path}" }
      status, raw = @transport.call(uri, @token, JSON.generate(body))
      case status
      when 200 then parse(raw)
      when 401 then raise Unauthorized.new("Hub does not accept the Market credential", status: status)
      when 403 then raise refusal(Denied, "Hub refused the request", status, raw)
      when 400, 404, 409, 413, 415, 422 then raise refusal(Rejected, "Hub rejected the request", status, raw)
      else raise refusal(Unavailable, "Hub answered #{status}", status, raw)
      end
    rescue *NO_CONNECTION => error
      raise Unreachable, "Hub is unreachable (#{error.class})"
    rescue IOError, SystemCallError, Timeout::Error, OpenSSL::SSL::SSLError => error
      raise Unavailable, "Hub gave no answer (#{error.class})"
    end

    def refusal(kind, message, status, raw)
      code = error_code(raw)
      kind.new("#{message} (#{code || "no code"})", status: status, code: code)
    end

    def parse(raw)
      document = JSON.parse(raw)
      raise Unavailable, "Hub returned an unreadable answer" unless document.is_a?(Hash)

      document
    rescue JSON::ParserError
      raise Unavailable, "Hub returned an unreadable answer"
    end

    # Hub's stable error code, never its free text.
    def error_code(raw)
      code = JSON.parse(raw).dig("error", "code")
      code if code.is_a?(String) && code.match?(/\Ahub\.[a-z0-9_.]{1,80}\z/)
    rescue JSON::ParserError, NoMethodError, TypeError
      nil
    end
  end
end
