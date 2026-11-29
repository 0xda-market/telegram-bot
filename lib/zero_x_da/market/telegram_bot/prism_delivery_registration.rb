# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require_relative "namespace"

require "json"
require "net/http"
require "openssl"
require "timeout"
require "uri"

module ZeroXDA::Market::TelegramBot
  # Tells Prism Hub where this bot receives deliveries, and the secret Hub signs them with.
  #
  # The secret is not configuration: the bot makes a new one every time it starts, keeps it in
  # memory to check incoming deliveries (PrismDeliveryEndpoint) and registers it with Hub
  # (PUT /api/v1/delivery-endpoint, prism-hub#86), which stores it sealed. Nobody provisions it
  # and it appears in no environment file. The only credential involved is the one this bot
  # already uses to call Hub.
  #
  # A restart replaces the secret, so deliveries Hub sends between the restart and the new
  # registration are refused by the bot and retried by Hub. The bot runs as one process; a second
  # instance would replace the first one's registration.
  class PrismDeliveryRegistration
    MAX_BACKOFF_SECONDS = 300

    def initialize(hub_base_url:, token:, public_url:, secret:, logger: $stdout,
                   transport: PrismDeliveryRegistration.method(:put), sleeper: ->(seconds) { sleep(seconds) })
      base = URI.parse(hub_base_url.to_s)
      unless base.is_a?(URI::HTTPS) && base.hostname && !base.userinfo && !base.query && !base.fragment
        raise ArgumentError, "a trusted HTTPS Hub base URL is required"
      end
      raise ArgumentError, "Market Hub credential required" if token.to_s.strip.empty?

      @endpoint = base.dup.tap { |uri| uri.path = "#{base.path.delete_suffix("/")}/api/v1/delivery-endpoint" }
      @token = token.to_s
      @body = JSON.generate(delivery_address(public_url).merge("secret" => secret))
      @logger = logger
      @transport = transport
      @sleeper = sleeper
    end

    # Registers once, retrying with a growing pause until Hub accepts. Returns the thread.
    def start(interval: 15)
      Thread.new do
        pause = interval
        loop do
          if register
            @logger&.puts("prism delivery registration: registered with Hub")
            break
          end
          @sleeper.call(pause)
          pause = [pause * 2, MAX_BACKOFF_SECONDS].min
        end
      end.tap { |thread| thread.report_on_exception = false }
    end

    # One attempt. True when Hub stored the endpoint.
    def register
      status = @transport.call(@endpoint, @token, @body)
      return true if status == 200

      @logger&.puts("prism delivery registration: Hub answered #{status}; will retry")
      false
    rescue IOError, SystemCallError, Timeout::Error, OpenSSL::SSL::SSLError => error
      @logger&.puts("prism delivery registration: #{error.class}; will retry")
      false
    end

    def self.put(uri, token, body)
      request = Net::HTTP::Put.new(uri.request_uri)
      request["authorization"] = "Bearer #{token}"
      request["content-type"] = "application/json"
      request.body = body
      Net::HTTP.start(uri.hostname, uri.port, use_ssl: true, open_timeout: 3, read_timeout: 10) { |http| http.request(request) }.code.to_i
    end

    private

    # The bot's public address is its origin plus the path it is served under.
    def delivery_address(public_url)
      address = URI.parse(public_url.to_s)
      unless address.is_a?(URI::HTTPS) && address.hostname && !address.userinfo && !address.query && !address.fragment
        raise ArgumentError, "PUBLIC_URL must be an HTTPS URL"
      end

      origin = "https://#{address.hostname}#{address.port == 443 ? "" : ":#{address.port}"}"
      { "origin" => origin, "path_prefix" => address.path.delete_suffix("/") }
    end
  end
end
