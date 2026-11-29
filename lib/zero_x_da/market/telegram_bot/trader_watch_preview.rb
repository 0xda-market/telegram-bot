# © 2026 aiaiaiai · aiaiaiai.org
# SPDX-License-Identifier: MIT
# frozen_string_literal: true

require_relative "trading_lab_api"

module ZeroXDA::Market::TelegramBot
  class TraderWatchPreview
    FIELDS = %w[schema_version venue trader_code instrument side exchange_opened_at observed_at detection_lag_seconds].freeze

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

    # What one pending opening is allowed to carry across the Market boundary: validated, and rebuilt
    # at both levels so future private feed metadata (the owner reference, extra fields) cannot leave.
    def self.opening(row)
      artifact = row.fetch("artifact")
      id = artifact.fetch("artifact_id")
      payload = artifact.fetch("payload")
      unless id == "trading-lab-lead-opening-#{row.fetch("notification_id")}" &&
          artifact.fetch("artifact_kind") == "trading.lead-opening" &&
          payload.is_a?(Hash) && FIELDS.all? { |field| payload[field].is_a?(String) } &&
          payload["schema_version"] == "trading-lab.lead-opening.v1" && row.fetch("expires_at").is_a?(String)
        raise ArgumentError, "invalid Trading Lab opening"
      end

      { "expires_at" => row.fetch("expires_at"),
        "artifact" => { "artifact_id" => id, "artifact_kind" => "trading.lead-opening", "payload" => payload.slice(*FIELDS) } }
    end

    def render(row)
      opening = self.class.opening(row)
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
