# © 2026 aiaiaiai · aiaiaiai.org
# SPDX-License-Identifier: MIT
# frozen_string_literal: true

require_relative "trading_lab_api"

module ZeroXDA::Market::TelegramBot
  class TraderWatchPreview
    # What each kind of Trading Lab news may carry across the Market boundary. A shape is a Hash of
    # field => type: :string, :nullable (a string or nil), :integer, :strings (a list of strings) or
    # a nested shape, or Optional(shape) for a nested shape that may be null. The payload is rebuilt
    # from it, so extra private feed metadata cannot leave.
    Optional = Struct.new(:shape)
    # A field an older producer may leave out: kept when present, never invented when absent.
    MayOmit = Struct.new(:type)
    # A list of 1..max items of a nested shape.
    ListOf = Struct.new(:shape, :max)
    # The trader a card is about, as Trading Lab's entity (tied to no venue), and the name this owner
    # gave the trader. Every kind may carry both.
    TRADER = { "id" => :string, "name" => :nullable, "avatar" => :nullable,
               "identities" => ListOf.new({ "venue" => :string, "code" => :string }.freeze, 16) }.freeze
    WHO = { "trader" => MayOmit.new(Optional.new(TRADER)), "owner_label" => MayOmit.new(:nullable) }.freeze
    RECORD = { "verdict" => :string, "trades_measured" => :integer, "min_trades" => :integer, "hit_rate" => :nullable,
               "hit_rate_lower_bound" => :nullable, "average_return" => :nullable }.freeze
    STAKE = { "leverage" => :nullable, "margin" => :nullable, "size" => :nullable, "open_price" => :nullable }.freeze
    QUOTE = { "status" => :string, "last" => :nullable, "bid" => :nullable, "ask" => :nullable, "entry_price" => :nullable,
              "entry_slippage_bps" => :nullable, "exchange_updated_at" => :nullable, "fetched_at" => :nullable }.freeze
    OPENING_V1 = %w[schema_version venue trader_code instrument side exchange_opened_at observed_at detection_lag_seconds]
                 .to_h { |field| [field, :string] }.freeze
    OPENING_V2 = OPENING_V1.merge("stake" => STAKE, "quote" => QUOTE, "trader_record" => RECORD).freeze
    CLOSE_V1 = {
      "schema_version" => :string, "venue" => :string, "trader_code" => :string, "instrument" => :string, "side" => :string,
      "stake" => STAKE, "close_price" => :nullable, "exchange_opened_at" => :nullable, "exchange_closed_at" => :string,
      "observed_at" => :string, "held_seconds" => :nullable, "trader_return" => :nullable, "trader_return_levered" => :nullable,
      "follower_return" => :nullable, "follower_unmeasured_reason" => :nullable, "trader_record" => RECORD
    }.freeze
    # v2: the price when the opening reached this owner, or null when it never did.
    CLOSE_V2 = CLOSE_V1.merge("at_delivery" => Optional.new({ "mark_price" => :string, "observed_at" => :string }.freeze)).freeze
    LOSS_STREAK_V1 = {
      "schema_version" => :string, "venue" => :string, "trader_code" => :string, "losses" => :integer,
      "last_closed_at" => :string, "pnl_ratios" => :strings, "observed_at" => :string, "trader_record" => RECORD
    }.freeze
    KINDS = {
      "trading.lead-opening" => { id: "trading-lab-lead-opening-",
                                  schemas: { "trading-lab.lead-opening.v1" => OPENING_V1.merge(WHO),
                                             "trading-lab.lead-opening.v2" => OPENING_V2.merge(WHO) } },
      "trading.lead-close" => { id: "trading-lab-lead-close-", schemas: { "trading-lab.lead-close.v1" => CLOSE_V1.merge(WHO),
                                                                                         "trading-lab.lead-close.v2" => CLOSE_V2.merge(WHO) } },
      "trading.lead-loss-streak" => { id: "trading-lab-lead-loss-streak-", schemas: { "trading-lab.lead-loss-streak.v1" => LOSS_STREAK_V1.merge(WHO) } }
    }.freeze

    def initialize(hub_base_url:, token:)
      base = URI.parse(hub_base_url)
      unless base.is_a?(URI::HTTPS) && base.hostname && !base.userinfo && !base.query && !base.fragment
        raise ArgumentError, "a trusted HTTPS Hub base URL is required"
      end
      raise ArgumentError, "Market Hub credential required" if token.to_s.strip.empty?

      base.path = "#{base.path.delete_suffix("/")}/api/v1/trader-watch/preview"
      @endpoint = base
      @token = token
    end

    # What one pending item is allowed to carry across the Market boundary: validated, and rebuilt at
    # both levels so future private feed metadata (the owner reference, extra fields) cannot leave.
    def self.artifact(row)
      artifact = row.fetch("artifact")
      kind = KINDS.fetch(artifact.fetch("artifact_kind")) { raise ArgumentError, "invalid Trading Lab news" }
      id = artifact.fetch("artifact_id")
      payload = artifact.fetch("payload")
      shape = payload.is_a?(Hash) ? kind.fetch(:schemas)[payload["schema_version"]] : nil
      unless shape && id == "#{kind.fetch(:id)}#{row.fetch("notification_id")}" && row.fetch("expires_at").is_a?(String)
        raise ArgumentError, "invalid Trading Lab news"
      end

      { "expires_at" => row.fetch("expires_at"),
        "artifact" => { "artifact_id" => id, "artifact_kind" => artifact.fetch("artifact_kind"), "payload" => rebuild(payload, shape) } }
    end

    class << self
      alias_method :opening, :artifact
    end

    # The original form of a v2 card, for a Hub that does not accept v2 yet: an opening without the
    # stake, the quote and the record; a close without the price at delivery. Nil for anything else.
    OLDER = {
      ["trading.lead-opening", "trading-lab.lead-opening.v2"] => ["trading-lab.lead-opening.v1", OPENING_V1],
      ["trading.lead-close", "trading-lab.lead-close.v2"] => ["trading-lab.lead-close.v1", CLOSE_V1]
    }.freeze

    def self.older(artifact)
      document = artifact.fetch("artifact")
      payload = document.fetch("payload")
      schema, shape = OLDER[[document["artifact_kind"], payload["schema_version"]]]
      return nil unless schema

      older = payload.slice(*shape.keys).merge("schema_version" => schema)
      artifact.merge("artifact" => document.merge("payload" => older))
    end

    def self.rebuild(value, shape)
      required = shape.reject { |_, type| type.is_a?(MayOmit) }.keys
      raise ArgumentError, "invalid Trading Lab news" unless value.is_a?(Hash) && required.all? { |field| value.key?(field) }

      shape.select { |field, _| value.key?(field) }.to_h { |field, type| [field, scalar(value.fetch(field), type)] }
    end

    def self.scalar(value, type)
      valid = case type
              when :string then value.is_a?(String)
              when :nullable then value.nil? || value.is_a?(String)
              when :integer then value.is_a?(Integer)
              when :strings then value.is_a?(Array) && value.all?(String)
              end
      return value if valid
      return rebuild(value, type) if type.is_a?(Hash)
      return value.nil? ? nil : rebuild(value, type.shape) if type.is_a?(Optional)
      return scalar(value, type.type) if type.is_a?(MayOmit)
      return value.map { |item| rebuild(item, type.shape) } if type.is_a?(ListOf) && value.is_a?(Array) && (1..type.max).cover?(value.size)

      raise ArgumentError, "invalid Trading Lab news"
    end

    def render(row)
      opening = self.class.artifact(row)
      id = opening.dig("artifact", "artifact_id")
      request = Net::HTTP::Post.new(@endpoint.request_uri)
      request["authorization"] = "Bearer #{@token}"
      request["content-type"] = "application/json"
      request.body = JSON.generate(opening)
      response = Net::HTTP.start(@endpoint.hostname, @endpoint.port, use_ssl: true, open_timeout: 3, read_timeout: 15) do |http|
        http.request(request)
      end
      raise IOError, "Hub preview unsuccessful (#{response.code})" unless response.code == "200"

      receipt = JSON.parse(response.body)
      raise IOError, "Hub preview receipt mismatch" unless receipt == {"status" => "rendered", "artifact_id" => id}
    end
  end
end
