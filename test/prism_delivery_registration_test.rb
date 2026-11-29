# frozen_string_literal: true

require_relative "test_helper"
require "stringio"
require "zero_x_da/market/telegram_bot/prism_delivery_registration"

class PrismDeliveryRegistrationTest < Minitest::Test
  Registration = ZeroXDA::Market::TelegramBot::PrismDeliveryRegistration
  SECRET = ("ab" * 32).freeze

  def build(public_url: "https://market.nilx.one/bot", answers: [200], sleeps: [], log: StringIO.new, hub: "https://api.aiaiaiai.org/prism-hub")
    @calls = []
    calls = @calls
    transport = lambda do |uri, token, body|
      calls << [uri.to_s, token, JSON.parse(body)]
      answer = answers.size > 1 ? answers.shift : answers.first
      raise answer if answer.is_a?(Exception)
      answer
    end
    Registration.new(hub_base_url: hub, token: "hub-token", public_url: public_url, secret: SECRET, logger: log,
                     transport: transport, sleeper: ->(seconds) { sleeps << seconds })
  end

  def test_registers_the_bots_origin_and_path_with_the_secret_it_made
    assert build.register

    uri, token, body = @calls.fetch(0)
    assert_equal "https://api.aiaiaiai.org/prism-hub/api/v1/delivery-endpoint", uri
    assert_equal "hub-token", token
    assert_equal({ "origin" => "https://market.nilx.one", "path_prefix" => "/bot", "secret" => SECRET }, body)
  end

  def test_a_public_url_without_a_path_registers_an_empty_prefix_and_a_port_is_kept
    build(public_url: "https://bot.example.org").register

    assert_equal({ "origin" => "https://bot.example.org", "path_prefix" => "" }, @calls.fetch(0)[2].slice("origin", "path_prefix"))
  end

  def test_a_port_in_the_public_url_is_kept
    build(public_url: "https://bot.example.org:8443/").register

    assert_equal({ "origin" => "https://bot.example.org:8443", "path_prefix" => "" }, @calls.fetch(0)[2].slice("origin", "path_prefix"))
  end

  def test_refuses_an_address_hub_would_refuse_before_anything_is_sent
    assert_raises(ArgumentError) { build(public_url: "http://market.nilx.one") }
    assert_raises(ArgumentError) { build(hub: "http://hub.example.org") }
    assert_raises(ArgumentError) { Registration.new(hub_base_url: "https://hub.example.org", token: " ", public_url: "https://a.example.org", secret: SECRET) }
    assert_empty @calls.to_a
  end

  def test_a_refusal_or_an_outage_is_retried_with_a_growing_pause_until_hub_accepts
    sleeps = []
    log = StringIO.new
    thread = build(answers: [503, IOError.new("x"), 401, 200], sleeps: sleeps, log: log).start(interval: 10)
    thread.join(5)

    assert_equal [10, 20, 40], sleeps
    assert_equal 4, @calls.size
    assert_includes log.string, "registered with Hub"
    refute_includes log.string, SECRET
    refute_includes log.string, "hub-token"
  end

  def test_the_pause_never_exceeds_five_minutes
    sleeps = []
    thread = build(answers: [503] * 8 + [200], sleeps: sleeps).start(interval: 100)
    thread.join(5)

    assert_equal [100, 200, 300, 300, 300, 300, 300, 300], sleeps
  end
end
