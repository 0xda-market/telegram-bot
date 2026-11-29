# frozen_string_literal: true

require_relative "test_helper"
require "stringio"
require "zero_x_da/market/telegram_bot/prism_opening_relay"

class PrismOpeningRelayTest < Minitest::Test
  Bot = ZeroXDA::Market::TelegramBot
  Hub = Bot::PrismHubClient

  OWNER = ->(user_id) { Digest::SHA256.hexdigest("owner:#{user_id}") }

  class FakeLab
    attr_reader :acks
    attr_accessor :rows, :failure

    def initialize(rows)
      @rows = rows
      @acks = []
    end

    def watch_owner_reference(user_id) = OWNER.call(user_id)

    def prism_watch_openings(limit:)
      raise @failure if @failure
      @rows.first(limit)
    end

    def prism_watch_acknowledge(acks)
      @acks.concat(acks)
      acks.size
    end
  end

  class FakeMarket
    attr_reader :reads
    attr_accessor :users, :failure

    def initialize(users)
      @users = users
      @reads = 0
    end

    def active_users
      @reads += 1
      raise @failure if @failure
      @users
    end
  end

  # Records what Hub was asked; answers can be scripted per step.
  class FakeHub
    attr_reader :calls
    attr_accessor :on_deliver

    def initialize
      @calls = []
      @on_deliver = ->(_workspace, _opening) { true }
    end

    def onboard(telegram_user_id:)
      @calls << [:onboard, telegram_user_id]
      "personal-#{telegram_user_id}"
    end

    def ensure_bot_instance(telegram_user_id:)
      @calls << [:instance, telegram_user_id]
      true
    end

    def bind_private_chat(workspace_id:, telegram_user_id:, chat_id:)
      @calls << [:bind, workspace_id, telegram_user_id, chat_id]
      true
    end

    def deliver_opening(workspace_id:, opening:)
      @calls << [:deliver, workspace_id, opening.dig("artifact", "artifact_id")]
      @on_deliver.call(workspace_id, opening)
    end
  end

  def row(id, owner_user: "u-1", **overrides)
    payload = { "schema_version" => "trading-lab.lead-opening.v1", "venue" => "OKX", "trader_code" => "FE701D3CB0AC0E8F",
                "instrument" => "BTC-USDT-SWAP", "side" => "long", "exchange_opened_at" => "2026-11-29T08:00:00Z",
                "observed_at" => "2026-11-29T08:00:03Z", "detection_lag_seconds" => "3" }
    { "notification_id" => id, "owner_ref" => OWNER.call(owner_user), "expires_at" => "2026-11-29T08:15:00Z",
      "artifact" => { "artifact_id" => "trading-lab-lead-opening-#{id}", "artifact_kind" => "trading.lead-opening", "payload" => payload } }
      .merge(overrides)
  end

  def user(id, telegram: 42, role: "broker", status: "active", chat: telegram)
    { "id" => id, "attributes" => { "status" => status, "role" => role, "telegram_user_id" => telegram.to_s, "telegram_chat_id" => chat.to_s } }
  end

  def relay(rows: [row(1)], users: [user("u-1")], hub: FakeHub.new, log: StringIO.new)
    @lab = FakeLab.new(rows)
    @market = FakeMarket.new(users)
    @hub = hub
    @log = log
    @time = 0
    Bot::PrismOpeningRelay.new(trading_lab_api: @lab, market_api: @market, hub: @hub, logger: log, clock: -> { @time })
  end

  def test_a_fresh_opening_reaches_the_broker_who_follows_and_is_acknowledged_as_sent
    subject = relay

    assert_equal 1, subject.deliver_pending
    assert_equal [{ "id" => 1, "outcome" => "sent" }], @lab.acks
    assert_equal [[:onboard, 42], [:instance, 42], [:bind, "personal-42", 42, 42], [:deliver, "personal-42", "trading-lab-lead-opening-1"]], @hub.calls
  end

  def test_the_broker_is_set_up_once_and_the_next_opening_goes_straight_through
    subject = relay(rows: [row(1), row(2)])

    subject.deliver_pending
    assert_equal %i[onboard instance bind deliver deliver], @hub.calls.map(&:first)
    @lab.rows = [row(3)]
    subject.deliver_pending
    assert_equal %i[onboard instance bind deliver deliver deliver], @hub.calls.map(&:first)
  end

  def test_only_what_the_opening_may_carry_is_sent_to_hub
    subject = relay(rows: [row(1, "artifact" => row(1)["artifact"].merge("note" => "private", "payload" => row(1)["artifact"]["payload"].merge("owner_ref" => "secret")))])
    seen = nil
    @hub.on_deliver = ->(_workspace, opening) { seen = opening }
    subject.deliver_pending

    refute_includes JSON.generate(seen), "secret"
    refute_includes JSON.generate(seen), "private"
    refute_includes JSON.generate(seen), OWNER.call("u-1")
  end

  def test_an_owner_who_is_not_an_active_broker_with_a_private_chat_is_undeliverable
    [[], [user("u-1", role: "client")], [user("u-1", status: "blocked")], [user("u-1", chat: 99)], [user("u-1", telegram: "abc", chat: "abc")],
     [user("u-9")]].each do |users|
      subject = relay(users: users)
      subject.deliver_pending
      assert_equal [{ "id" => 1, "outcome" => "undeliverable" }], @lab.acks, users.inspect
      assert_empty @hub.calls
    end
  end

  def test_an_admin_is_a_broker_too
    relay(users: [user("u-1", role: "admin")]).deliver_pending

    assert_equal [{ "id" => 1, "outcome" => "sent" }], @lab.acks
  end

  def test_an_invalid_opening_is_undeliverable_and_never_reaches_hub
    subject = relay(rows: [row(1, "expires_at" => nil), row(2, "artifact" => { "artifact_id" => "other", "artifact_kind" => "x", "payload" => {} })])

    subject.deliver_pending

    assert_equal %w[undeliverable undeliverable], @lab.acks.map { |ack| ack["outcome"] }
    assert_empty @hub.calls
  end

  def test_a_refused_binding_is_set_up_again_once_and_then_given_up
    subject = relay
    @hub.on_deliver = ->(_workspace, _opening) { raise Hub::Denied, "no binding" }

    subject.deliver_pending

    assert_equal [{ "id" => 1, "outcome" => "undeliverable" }], @lab.acks
    assert_equal %i[onboard instance bind deliver onboard instance bind deliver], @hub.calls.map(&:first)
  end

  def test_a_binding_that_hub_refuses_once_recovers_on_the_second_try
    subject = relay
    attempts = 0
    @hub.on_deliver = ->(_workspace, _opening) { (attempts += 1) == 1 ? raise(Hub::Denied, "stale") : true }

    subject.deliver_pending

    assert_equal [{ "id" => 1, "outcome" => "sent" }], @lab.acks
  end

  def test_an_opening_hub_rejects_for_good_is_undeliverable
    subject = relay
    @hub.on_deliver = ->(_workspace, _opening) { raise Hub::Rejected, "expired" }

    subject.deliver_pending

    assert_equal [{ "id" => 1, "outcome" => "undeliverable" }], @lab.acks
  end

  def test_when_hub_is_down_what_was_settled_is_acknowledged_the_rest_stays_pending_and_the_pass_fails
    subject = relay(rows: [row(1), row(2), row(3)])
    @hub.on_deliver = ->(_workspace, opening) { opening.dig("artifact", "artifact_id").end_with?("-2") ? raise(Hub::Unavailable, "down") : true }

    assert_raises(Hub::Unavailable) { subject.deliver_pending }

    assert_equal [{ "id" => 1, "outcome" => "sent" }], @lab.acks, "the second is left pending and the third is not tried"
    assert_equal 2, @hub.calls.count { |call| call.first == :deliver }
  end

  def test_a_credential_hub_does_not_accept_leaves_everything_pending
    subject = relay
    @hub.on_deliver = ->(_workspace, _opening) { raise Hub::Unauthorized, "no" }

    assert_raises(Hub::Unauthorized) { subject.deliver_pending }
    assert_empty @lab.acks
  end

  def test_when_trading_lab_or_market_cannot_be_read_nothing_is_acknowledged
    subject = relay
    @lab.failure = Bot::TradingLabAPI::Error.new("down")
    assert_raises(Bot::TradingLabAPI::Error) { subject.deliver_pending }

    subject = relay
    @market.failure = RuntimeError.new("market down")
    assert_raises(RuntimeError) { subject.deliver_pending }
    assert_empty @lab.acks, "an unknown owner is never mistaken for a missing one when Market is unreadable"
  end

  def test_the_list_of_brokers_is_read_once_a_minute_not_once_a_pass
    subject = relay

    subject.deliver_pending
    subject.deliver_pending
    assert_equal 1, @market.reads
    @time = 61
    subject.deliver_pending
    assert_equal 2, @market.reads
  end

  def test_nothing_pending_costs_no_market_read
    subject = relay(rows: [])

    assert_equal 0, subject.deliver_pending
    assert_equal 0, @market.reads
    assert_empty @lab.acks
  end

  def test_the_poller_backs_off_after_failures_and_recovers
    pauses = Queue.new
    subject = relay
    failures = [true, true, false]
    @lab.define_singleton_method(:prism_watch_openings) { |limit:| failures.shift ? raise(Bot::TradingLabAPI::Error, "down") : [] }
    thread = subject.start(interval: 15, sleeper: ->(seconds) { pauses << seconds; Thread.stop if pauses.size >= 4 })
    Timeout.timeout(2) { sleep 0.01 until pauses.size >= 4 }
    thread.kill

    assert_equal [30, 60, 15, 15], Array.new(4) { pauses.pop }
  end

  def test_the_log_names_no_person_and_carries_no_opening
    subject = relay
    @hub.on_deliver = ->(_workspace, _opening) { raise Hub::Unavailable, "down" }
    thread = subject.start(interval: 15, sleeper: ->(_) { Thread.stop })
    Timeout.timeout(2) { sleep 0.01 while @log.string.empty? }
    thread.kill

    refute_includes @log.string, "42"
    refute_includes @log.string, "u-1"
    refute_includes @log.string, "FE701D3CB0AC0E8F"
  end
end
