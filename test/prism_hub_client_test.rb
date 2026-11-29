# frozen_string_literal: true

require_relative "test_helper"
require "zero_x_da/market/telegram_bot/prism_hub_client"

class PrismHubClientTest < Minitest::Test
  Hub = ZeroXDA::Market::TelegramBot::PrismHubClient
  OPENING = { "expires_at" => "2026-11-29T08:15:00Z",
              "artifact" => { "artifact_id" => "trading-lab-lead-opening-7", "artifact_kind" => "trading.lead-opening", "payload" => { "side" => "long" } } }.freeze

  def build(answers)
    @calls = []
    calls = @calls
    transport = lambda do |uri, token, body|
      calls << [uri.to_s, token, JSON.parse(body)]
      answer = answers.size > 1 ? answers.shift : answers.first
      raise answer if answer.is_a?(Exception)
      answer
    end
    Hub.new(base_url: "https://api.aiaiaiai.org/prism-hub", token: "hub-token", transport: transport)
  end

  def ok(document) = [200, JSON.generate(document)]

  def test_onboards_a_person_and_returns_their_workspace
    hub = build([ok("actor" => { "identity" => { "type" => "x", "id" => "0x1" }, "workspace_id" => "personal-1", "role" => "owner" })])

    assert_equal "personal-1", hub.onboard(telegram_user_id: 42)
    uri, token, body = @calls.fetch(0)
    assert_equal "https://api.aiaiaiai.org/prism-hub/api/v1/actors/onboard", uri
    assert_equal "hub-token", token
    assert_equal({ "provider" => "telegram", "provider_scope" => "global", "subject_id" => "42" }, body)
  end

  def test_the_bot_instance_and_the_binding_name_the_person_and_the_trader_watch_channel
    hub = build([ok("bot_instance" => { "status" => "active" }), ok("binding" => { "id" => "b" })])

    assert hub.ensure_bot_instance(telegram_user_id: 42)
    assert hub.bind_private_chat(workspace_id: "personal-1", telegram_user_id: 42, chat_id: 42)

    assert_equal "https://api.aiaiaiai.org/prism-hub/api/v1/bot-instances/personal/status", @calls.fetch(0)[0]
    uri, _token, body = @calls.fetch(1)
    assert_equal "https://api.aiaiaiai.org/prism-hub/api/v1/telegram/surfaces/bind", uri
    assert_equal({ "provider" => "telegram", "provider_scope" => "global", "subject_id" => "42", "workspace_id" => "personal-1",
                   "logical_channel" => "market.trader-watch", "chat_id" => 42 }, body)
    assert_raises(ArgumentError) { hub.bind_private_chat(workspace_id: "w", telegram_user_id: 42, chat_id: -100) }
  end

  def test_delivers_one_opening_and_requires_the_matching_receipt
    hub = build([ok("status" => "sent", "artifact_id" => "trading-lab-lead-opening-7"), ok("status" => "sent", "artifact_id" => "other")])

    assert hub.deliver_opening(workspace_id: "personal-1", opening: OPENING)
    uri, _token, body = @calls.fetch(0)
    assert_equal "https://api.aiaiaiai.org/prism-hub/api/v1/trader-watch/private-delivery", uri
    assert_equal OPENING.merge("workspace_id" => "personal-1"), body
    assert_raises(Hub::Unavailable) { hub.deliver_opening(workspace_id: "personal-1", opening: OPENING) }
  end

  def test_each_failure_is_told_apart_by_what_the_caller_should_do
    {
      401 => Hub::Unauthorized, 403 => Hub::Denied, 422 => Hub::Rejected, 404 => Hub::Rejected, 409 => Hub::Rejected,
      429 => Hub::Unavailable, 500 => Hub::Unavailable, 503 => Hub::Unavailable
    }.each do |status, error|
      hub = build([[status, JSON.generate("error" => { "code" => "hub.trader_watch.denied", "message" => "free text" })]])
      raised = assert_raises(error, status.to_s) { hub.onboard(telegram_user_id: 1) }
      refute_includes raised.message, "free text", "Hub's free text is never passed on"
    end
    assert_raises(Hub::Unavailable) { build([IOError.new("down")]).onboard(telegram_user_id: 1) }
    assert_raises(Hub::Unavailable) { build([[200, "not json"]]).onboard(telegram_user_id: 1) }
    assert_raises(Hub::Unavailable) { build([ok("actor" => {})]).onboard(telegram_user_id: 1) }
  end

  def test_refuses_an_untrusted_hub_address_or_a_missing_credential
    assert_raises(ArgumentError) { Hub.new(base_url: "http://hub.example.org", token: "t") }
    assert_raises(ArgumentError) { Hub.new(base_url: "https://u:p@hub.example.org", token: "t") }
    assert_raises(ArgumentError) { Hub.new(base_url: "https://hub.example.org", token: " ") }
  end
end
