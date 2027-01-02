# frozen_string_literal: true

require_relative "test_helper"
require "stringio"
require "tmpdir"
require "zero_x_da/market/telegram_bot/prism_opening_relay"
require "zero_x_da/market/telegram_bot/prism_delivery_endpoint"
require "zero_x_da/market/telegram_bot/position_cards"

class PrismOpeningRelayTest < Minitest::Test
  # The fixture rows expire at 2026-11-29T08:15:00Z (openings) and 08:16:10Z (closes, streaks).
  BEFORE_EXPIRY = Time.utc(2026, 11, 29, 8, 0)

  Bot = ZeroXDA::Market::TelegramBot
  Hub = Bot::PrismHubClient

  OWNER = ->(user_id) { Digest::SHA256.hexdigest("owner:#{user_id}") }

  class FakeLab
    attr_reader :acks, :schemas
    attr_accessor :rows, :failure

    def initialize(rows)
      @rows = rows
      @acks = []
      @schemas = []
    end

    def watch_owner_reference(user_id) = OWNER.call(user_id)

    def prism_watch_openings(limit:, schema: 1)
      raise @failure if @failure
      @schemas << schema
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
    attr_reader :calls, :issued, :offered
    attr_accessor :on_deliver, :issue_failure

    def initialize
      @calls = []
      @issued = []
      @offered = []
      @on_deliver = ->(_workspace, _opening) { true }
    end

    def issue_record(**document)
      raise @issue_failure if @issue_failure

      @issued << document
      {}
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

    def edits = (@edits ||= [])

    def deliver_opening(workspace_id:, opening:, offers: [], edit_message_id: nil)
      @calls << [:deliver, workspace_id, opening.dig("artifact", "artifact_id")]
      @offered << offers
      edits << edit_message_id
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

  def relay(rows: [row(1)], users: [user("u-1")], hub: FakeHub.new, log: StringIO.new, tally_path: nil)
    @lab = FakeLab.new(rows)
    @market = FakeMarket.new(users)
    @hub = hub
    @log = log
    @time = 0
    Bot::PrismOpeningRelay.new(trading_lab_api: @lab, market_api: @market, hub: @hub, logger: log, tally_path: tally_path,
                               clock: -> { @time }, now: -> { @now || BEFORE_EXPIRY })
  end

  def test_a_fresh_opening_reaches_the_broker_who_follows_and_is_acknowledged_as_sent
    subject = relay

    assert_equal 1, subject.deliver_pending
    assert_equal [{ "id" => 1, "outcome" => "sent" }], @lab.acks
    assert_equal [[:onboard, 42], [:instance, 42], [:bind, "personal-42", 42, 42], [:deliver, "personal-42", "trading-lab-lead-opening-1"]], @hub.calls
  end

  STAKE = { "leverage" => "10.0", "margin" => "20.0", "size" => "2.0", "open_price" => "100.0" }.freeze
  RECORD = { "verdict" => "mixed", "trades_measured" => 25, "min_trades" => 20, "hit_rate" => "0.6", "hit_rate_lower_bound" => "0.41",
             "average_return" => "0.002" }.freeze

  def close_row(id)
    payload = { "schema_version" => "trading-lab.lead-close.v1", "venue" => "OKX", "trader_code" => "FE701D3CB0AC0E8F",
                "instrument" => "BTC-USDT-SWAP", "side" => "long", "stake" => STAKE, "close_price" => "112.0",
                "exchange_opened_at" => "2026-11-29T08:00:00.000Z", "exchange_closed_at" => "2026-11-29T08:01:05.000Z",
                "observed_at" => "2026-11-29T08:01:10.000000Z", "held_seconds" => "65", "trader_return" => "0.12",
                "trader_return_levered" => "1.2", "follower_return" => nil, "follower_unmeasured_reason" => "not_seen_opening",
                "trader_record" => RECORD }
    { "notification_id" => id, "owner_ref" => OWNER.call("u-1"), "expires_at" => "2026-11-29T08:16:10Z",
      "artifact" => { "artifact_id" => "trading-lab-lead-close-#{id}", "artifact_kind" => "trading.lead-close", "payload" => payload } }
  end

  def streak_row(id)
    payload = { "schema_version" => "trading-lab.lead-loss-streak.v1", "venue" => "OKX", "trader_code" => "FE701D3CB0AC0E8F",
                "losses" => 2, "last_closed_at" => "2026-11-29T08:01:05.000Z", "pnl_ratios" => %w[-0.2 -0.1],
                "observed_at" => "2026-11-29T08:01:10.000000Z", "trader_record" => RECORD }
    { "notification_id" => id, "owner_ref" => OWNER.call("u-1"), "expires_at" => "2026-11-29T08:16:10Z",
      "artifact" => { "artifact_id" => "trading-lab-lead-loss-streak-#{id}", "artifact_kind" => "trading.lead-loss-streak", "payload" => payload } }
  end

  def test_a_probe_counts_what_a_pass_would_meet_and_changes_nothing
    stranger = row(2, owner_user: "u-9", "expires_at" => "2026-11-29T07:00:00Z")
    subject = relay(rows: [row(1), stranger, close_row(3)])
    report = subject.probe

    assert_equal({ "rows" => 3, "kinds" => { "trading.lead-close" => 1, "trading.lead-opening" => 2 }, "brokers_known" => 1, "no_broker" => 1,
                   "expired" => 1, "hub_record" => "ok" }, report)
    assert_empty @lab.acks
    assert_empty @hub.calls
    assert_equal 1, @hub.issued.size
    refute_includes JSON.generate(report), OWNER.call("u-1")
  end

  def test_a_probe_names_a_refusing_hub_by_class_and_code_never_by_message
    refusal = Hub::Rejected.new("secret detail 8812", code: "hub.records.offer_closed")
    subject = relay(hub: FakeHub.new.tap { |hub| hub.issue_failure = refusal })
    report = subject.probe

    assert_equal "Hub::Rejected hub.records.offer_closed".sub("Hub::", "ZeroXDA::Market::TelegramBot::PrismHubClient::"), report["hub_record"]
    refute_includes JSON.generate(report), "secret"
  end

  def test_a_probe_that_cannot_read_a_stage_names_the_stage_and_the_error_class
    subject = relay
    @lab.failure = Hub::Unavailable.new("secret detail")
    report = subject.probe

    assert_equal "queue", report["stage"]
    assert_equal "ZeroXDA::Market::TelegramBot::PrismHubClient::Unavailable", report["failed"]
    refute_includes JSON.generate(report), "secret"
  end

  def test_the_relay_asks_for_schema_2_and_carries_closes_and_streaks_like_openings
    subject = relay(rows: [row(1), close_row(2), streak_row(3)])
    delivered = []
    @hub.on_deliver = ->(_workspace, opening) { delivered << opening.dig("artifact", "artifact_kind") }

    assert_equal 3, subject.deliver_pending
    assert_equal [2], @lab.schemas
    assert_equal %w[trading.lead-opening trading.lead-close trading.lead-loss-streak], delivered
    assert_equal [[1, "sent"], [2, "sent"], [3, "sent"]], @lab.acks.map { |ack| ack.values_at("id", "outcome") }
  end

  def test_a_close_carries_only_its_own_fields_to_hub
    leaky = close_row(2)
    leaky["artifact"]["payload"] = leaky["artifact"]["payload"].merge("owner_ref" => "secret", "stake" => STAKE.merge("note" => "secret"),
                                                                      "trader_record" => RECORD.merge("note" => "secret"))
    seen = nil
    subject = relay(rows: [leaky])
    @hub.on_deliver = ->(_workspace, opening) { seen = opening }
    subject.deliver_pending

    refute_includes JSON.generate(seen), "secret"
    assert_equal STAKE, seen.dig("artifact", "payload", "stake")
    assert_equal RECORD, seen.dig("artifact", "payload", "trader_record")
  end

  def opening_v2_row(id)
    row(id).tap do |item|
      item["artifact"]["payload"] = item["artifact"]["payload"].merge(
        "schema_version" => "trading-lab.lead-opening.v2", "stake" => STAKE, "trader_record" => RECORD,
        "quote" => { "status" => "missing", "last" => nil, "bid" => nil, "ask" => nil, "entry_price" => nil, "entry_slippage_bps" => nil,
                     "exchange_updated_at" => nil, "fetched_at" => nil }
      )
    end
  end

  # A Hub that has not been updated refuses v2 and the news Porter has no card for.
  def old_hub
    FakeHub.new.tap do |hub|
      hub.on_deliver = lambda do |_workspace, opening|
        payload = opening.dig("artifact", "payload")
        raise Hub::Rejected, "Hub rejected the request (hub.trader_watch.invalid)" unless payload["schema_version"] == "trading-lab.lead-opening.v1"
        true
      end
    end
  end

  def test_an_opening_an_old_hub_refuses_is_sent_in_its_original_form
    seen = []
    hub = old_hub
    delivering = hub.on_deliver
    hub.on_deliver = ->(workspace, opening) { seen << opening.dig("artifact", "payload"); delivering.call(workspace, opening) }
    subject = relay(rows: [opening_v2_row(1)], hub: hub)

    assert_equal 1, subject.deliver_pending
    assert_equal [{ "id" => 1, "outcome" => "sent" }], @lab.acks
    assert_equal %w[trading-lab.lead-opening.v2 trading-lab.lead-opening.v1], seen.map { |payload| payload["schema_version"] }
    assert_equal %w[schema_version venue trader_code instrument side exchange_opened_at observed_at detection_lag_seconds].sort, seen.last.keys.sort
  end

  def test_news_without_an_older_form_stays_refused_by_an_old_hub
    subject = relay(rows: [close_row(2), streak_row(3)], hub: old_hub)
    subject.deliver_pending

    assert_equal [[2, "undeliverable"], [3, "undeliverable"]], @lab.acks.map { |ack| ack.values_at("id", "outcome") }
  end

  def test_an_opening_refused_in_both_forms_is_undeliverable
    hub = FakeHub.new
    hub.on_deliver = ->(_workspace, _opening) { raise Hub::Rejected, "Hub rejected the request (hub.trader_watch.expired)" }
    relay(rows: [opening_v2_row(1)], hub: hub).deliver_pending

    assert_equal [{ "id" => 1, "outcome" => "undeliverable" }], @lab.acks
  end

  def test_news_that_does_not_fit_its_kind_is_undeliverable
    wrong_id = close_row(4).tap { |item| item["artifact"]["artifact_id"] = "trading-lab-lead-opening-4" }
    wrong_schema = streak_row(5).tap { |item| item["artifact"]["payload"]["schema_version"] = "trading-lab.lead-close.v1" }
    missing = close_row(6).tap { |item| item["artifact"]["payload"].delete("trader_record") }
    wrong_type = streak_row(7).tap { |item| item["artifact"]["payload"]["losses"] = "2" }
    unknown = close_row(8).tap { |item| item["artifact"]["artifact_kind"] = "trading.lead-anything" }
    subject = relay(rows: [wrong_id, wrong_schema, missing, wrong_type, unknown])
    subject.deliver_pending

    assert_equal [4, 5, 6, 7, 8].map { |id| [id, "undeliverable"] }, @lab.acks.map { |ack| ack.values_at("id", "outcome") }
    assert_empty(@hub.calls.select { |call| call.first == :deliver })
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
    @hub.on_deliver = ->(_workspace, opening) { opening.dig("artifact", "artifact_id").end_with?("-2") ? raise(Hub::Unreachable, "down") : true }

    assert_raises(Hub::Unreachable) { subject.deliver_pending }

    assert_equal [{ "id" => 1, "outcome" => "sent" }], @lab.acks, "the second is left pending and the third is not tried"
    assert_equal 2, @hub.calls.count { |call| call.first == :deliver }
  end

  # Two people follow the same trader and Hub cannot serve the first one.
  def two_people(failure, rows:, **options)
    relay(rows: rows, users: [user("u-1", telegram: 42), user("u-2", telegram: 43)], **options).tap do
      @hub.on_deliver = ->(workspace, _opening) { workspace == "personal-43" ? raise(failure) : true }
    end
  end

  def tried(workspace) = @hub.calls.count { |call| call.first == :deliver && call[1] == workspace }

  def test_a_person_hub_cannot_serve_never_holds_up_the_others
    subject = two_people(Hub::Unavailable.new("secret 43", status: 503, code: "hub.bot.delivery.rejected"),
                         rows: [row(1, owner_user: "u-2"), row(2), row(3, owner_user: "u-2"), close_row(4)])

    assert_equal 2, subject.deliver_pending, "the pass succeeds, so the poller keeps its pace"
    assert_equal [{ "id" => 2, "outcome" => "sent" }, { "id" => 4, "outcome" => "sent" }], @lab.acks
    assert_equal 1, tried("personal-43"), "their other news is not tried in the same pass"
    assert_includes @log.string, "delivery failed http_503 unavailable hub.bot.delivery.rejected"
    refute_includes @log.string, "43"
  end

  def test_a_person_hub_cannot_serve_is_tried_again_each_time_after_twice_as_long
    subject = two_people(Hub::Unavailable.new("down", status: 503), rows: [row(1, owner_user: "u-2")])
    tries = (0..1000).step(15).select do |second|
      @time = second
      before = tried("personal-43")
      subject.deliver_pending
      tried("personal-43") > before
    end
    assert_equal [0, 30, 90, 210, 450, 750], tries
    assert_empty @lab.acks, "the news stays pending until Trading Lab's window closes"

    @time += 300
    @hub.on_deliver = ->(_workspace, _opening) { true }
    assert_equal 1, subject.deliver_pending

    @hub.on_deliver = ->(_workspace, _opening) { raise Hub::Unavailable.new("down", status: 503) }
    2.times { subject.deliver_pending; @time += 30 }
    assert_equal 9, tried("personal-43"), "after a delivery that worked the pause starts from the beginning"
  end

  def test_an_error_nobody_expected_is_one_persons_too_and_keeps_the_others_receipts
    subject = two_people(NoMethodError.new("secret 43"), rows: [row(1), row(2, owner_user: "u-2"), close_row(3)])

    assert_equal 2, subject.deliver_pending
    assert_equal [1, 3], @lab.acks.map { |ack| ack["id"] }
    assert_includes @log.string, "delivery failed http_none nomethoderror"
    refute_includes @log.string, "43"
  end

  def test_the_probe_shows_how_the_running_relay_ended_its_deliveries
    Dir.mktmpdir do |directory|
      path = Bot::PrismOpeningRelay.tally_path("WATCH_LIST_STATE_DIR" => directory)
      running = two_people(Hub::Unavailable.new("secret 43", status: 503, code: "hub.internal"),
                           rows: [row(1, owner_user: "u-2"), row(2), close_row(3)], tally_path: path)
      running.deliver_pending
      report = relay(rows: [], tally_path: path).probe

      assert_equal({ "sent" => 2, "ZeroXDA::Market::TelegramBot::PrismHubClient::Unavailable hub.internal" => 1 }, report["deliveries"])
      refute_match(/43|#{OWNER.call("u-2")}/, JSON.generate(report))
      thread = relay(rows: [], tally_path: path).start(sleeper: ->(_) { Thread.stop })
      thread.kill
      assert_empty relay(rows: [], tally_path: path).probe["deliveries"], "a restarted bot counts anew"

      File.write(path, "{")
      refute relay(rows: [], tally_path: path).probe.key?("deliveries")
      missing = relay(tally_path: File.join(directory, "gone", "tally.json"))
      assert_equal 1, missing.deliver_pending, "counts that cannot be kept never cost a delivery"
    end
    assert_nil Bot::PrismOpeningRelay.tally_path({})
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
    @lab.define_singleton_method(:prism_watch_openings) { |limit:, schema:| failures.shift ? raise(Bot::TradingLabAPI::Error, "down") : [] }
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
  def v2_row(id)
    payload = row(id).dig("artifact", "payload").merge(
      "schema_version" => "trading-lab.lead-opening.v2", "stake" => STAKE,
      "quote" => { "status" => "fresh", "last" => "100.1", "bid" => "100.0", "ask" => "100.2", "entry_price" => "100.2", "entry_slippage_bps" => "10",
                   "exchange_updated_at" => "2026-11-29T08:00:03Z", "fetched_at" => "2026-11-29T08:00:04Z" },
      "trader_record" => RECORD
    )
    row(id).merge("artifact" => row(id)["artifact"].merge("payload" => payload))
  end

  def test_an_opening_becomes_a_record_with_a_follow_offer_and_the_message_carries_its_reference
    subject = relay(rows: [v2_row(7)])
    subject.deliver_pending

    assert_equal [{ kind: "market.position-opening", subject: "opening-7", keys: ["FE701D3CB0AC0E8F"],
                    body: { "trader_code" => "FE701D3CB0AC0E8F", "instrument" => "BTC-USDT-SWAP", "side" => "long" },
                    offers: [{ "id" => "follow", "until" => "2026-11-29T08:15:00Z" }] }], @hub.issued
    assert_equal [[{ "id" => "follow", "ref" => "7" }]], @hub.offered
    assert_equal [{ "id" => 7, "outcome" => "sent" }], @lab.acks
  end

  def test_an_opening_whose_record_hub_refuses_is_still_a_card_and_the_refusal_is_logged
    [[Hub::Rejected.new("invalid", code: "hub.records.request.invalid", status: 422), "http_422 rejected hub.records.request.invalid"],
     [Hub::Denied.new("records denied", status: 403), "http_403 denied"],
     [Hub::Unavailable.new("down", status: 503), "http_503 unavailable"],
     [Hub::Unavailable.new("unreachable"), "http_none unavailable"]].each do |failure, logged|
      logs = StringIO.new
      subject = relay(rows: [row(1), v2_row(7), streak_row(3)], hub: FakeHub.new.tap { |hub| hub.issue_failure = failure }, log: logs)
      assert_equal 3, subject.deliver_pending
      assert_equal [1, 7, 3].map { |id| { "id" => id, "outcome" => "sent" } }, @lab.acks
      assert_equal [[{ "id" => "follow", "ref" => "1" }], [{ "id" => "follow", "ref" => "7" }], []], @hub.offered,
                   "the card's own buttons never use Hub's record, so an opening stays a card without it"
      assert_includes logs.string, "record failed #{logged}"
      refute_includes logs.string, "records denied"
    end
  end

  def test_an_opening_that_expired_before_its_turn_is_dropped_not_sent_late
    subject = relay(rows: [v2_row(7)])
    @now = Time.utc(2026, 11, 29, 9, 0)
    assert_equal 1, subject.deliver_pending
    assert_equal [{ "id" => 7, "outcome" => "undeliverable" }], @lab.acks
    assert_empty @hub.offered
  end

  def test_a_hub_refusing_buttons_never_receives_a_buttonless_opening
    hub = FakeHub.new
    hub.on_deliver = ->(_workspace, _opening) { raise Hub::Rejected, "unknown offers" }
    relay(rows: [v2_row(7)], hub: hub).deliver_pending
    assert_equal [[{ "id" => "follow", "ref" => "7" }]] * 2, hub.offered
    assert_equal [{ "id" => 7, "outcome" => "undeliverable" }], @lab.acks
  end

  def test_an_unauthorized_credential_stops_the_pass_even_while_issuing_a_record
    hub = FakeHub.new
    hub.issue_failure = Hub::Unauthorized.new("no")
    subject = relay(rows: [v2_row(7)], hub: hub)

    assert_raises(Hub::Unauthorized) { subject.deliver_pending }
    assert_empty @lab.acks
  end
  def close_relay(cards, rows, closer)
    @lab = FakeLab.new(rows)
    @market = FakeMarket.new([user("u-1")])
    @hub = FakeHub.new
    Bot::PrismOpeningRelay.new(trading_lab_api: @lab, market_api: @market, hub: @hub, logger: StringIO.new, cards: cards,
                               close_card: closer, clock: -> { 0 }, now: -> { @now || BEFORE_EXPIRY })
  end

  def followed_cards
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 42, ref: "5", message_id: 9)
    cards.advance(42, "5", from: "offered", to: "following")
    cards
  end

  def delivered = @hub.calls.select { |call| call.first == :deliver }.map(&:last)

  def test_a_close_shown_on_its_card_is_acknowledged_only_then_and_not_sent_again
    shown = []
    subject = close_relay(followed_cards, [close_row(2).merge("opening_notification_id" => "5"), close_row(3).merge("opening_notification_id" => "6")],
                          ->(chat, ref) { shown << [chat, ref] && true })
    subject.deliver_pending

    assert_equal [[42, "5"]], shown
    assert_equal [{ "id" => 2, "outcome" => "sent" }, { "id" => 3, "outcome" => "sent" }], @lab.acks
    assert_equal ["trading-lab-lead-close-3"], delivered, "only the close without a followed card is sent as a message"
  end

  def test_a_blocked_position_chat_is_acknowledged_without_sending_again
    subject = close_relay(followed_cards, [close_row(2).merge("opening_notification_id" => "5")], ->(_chat, _ref) { :undeliverable })

    assert_equal 1, subject.deliver_pending
    assert_empty delivered
    assert_equal [{ "id" => 2, "outcome" => "undeliverable" }], @lab.acks
  end

  def test_a_card_that_cannot_show_the_close_falls_back_to_a_message
    subject = close_relay(followed_cards, [close_row(2).merge("opening_notification_id" => "5")], ->(_chat, _ref) { false })
    subject.deliver_pending
    assert_equal ["trading-lab-lead-close-2"], delivered
    assert_equal [{ "id" => 2, "outcome" => "sent" }], @lab.acks
  end

  def test_without_a_handler_a_known_followed_close_waits_instead_of_duplicating
    subject = close_relay(followed_cards, [close_row(2).merge("opening_notification_id" => "5")], nil)

    assert_equal 0, subject.deliver_pending
    assert_empty delivered
    assert_empty @lab.acks
  end
  def test_the_close_of_an_opening_nobody_copied_replaces_its_card
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 42, ref: "5", message_id: 9)
    @lab = FakeLab.new([close_row(2).merge("opening_notification_id" => "5"), close_row(3)])
    @market = FakeMarket.new([user("u-1")])
    @hub = FakeHub.new
    subject = Bot::PrismOpeningRelay.new(trading_lab_api: @lab, market_api: @market, hub: @hub, logger: StringIO.new, cards: cards, clock: -> { 0 })

    subject.deliver_pending

    assert_equal [9, nil], @hub.edits, "the known card is changed; a close without one is sent anew"
  end

  def test_a_delivered_opening_card_learns_whose_opening_it_shows
    cards = Bot::PositionCards.new
    @lab = FakeLab.new([row(7)])
    @market = FakeMarket.new([user("u-1")])
    @hub = FakeHub.new
    @hub.on_deliver = ->(_workspace, _opening) { cards.remember(chat_id: 42, ref: "7", message_id: 70) }
    Bot::PrismOpeningRelay.new(trading_lab_api: @lab, market_api: @market, hub: @hub, logger: StringIO.new, cards: cards,
                               clock: -> { 0 }, now: -> { BEFORE_EXPIRY }).deliver_pending

    assert_equal OWNER.call("u-1"), cards.find(chat_id: 42, ref: "7")[:owner]
  end

  def test_a_replaced_card_gets_one_trader_named_reply_through_the_delivery_endpoint
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 42, ref: "5", message_id: 9)
    edits = []
    replies = []
    telegram = Object.new
    telegram.define_singleton_method(:edit_message_text) { |**message| edits << message }
    telegram.define_singleton_method(:send_reply) do |**message|
      replies << message
      { "message_id" => 10 }
    end
    endpoint = Bot::PrismDeliveryEndpoint.new(app: ->(_env) { [404, {}, []] }, telegram_api: telegram,
                                              secret: "test-secret", cards: cards, logger: nil)
    client = Rack::MockRequest.new(endpoint)
    labelled = close_row(2).merge("opening_notification_id" => "5")
    labelled["artifact"]["payload"]["owner_label"] = "hay***@naver.com"
    @lab = FakeLab.new([labelled])
    @market = FakeMarket.new([user("u-1")])
    @hub = FakeHub.new
    @hub.on_deliver = lambda do |_workspace, _opening|
      response = client.post("/api/v1/delivery", "CONTENT_TYPE" => "application/json",
                             "HTTP_X_PRISM_BOT_DELIVERY_SECRET" => "test-secret",
                             input: JSON.generate("chat_id" => 42, "message_thread_id" => nil, "idempotency_key" => "a" * 64,
                                                  "edit_message_id" => @hub.edits.last, "text" => "⏹ LONG BTC · трейдер закрив"))
      assert_equal 200, response.status
    end
    subject = Bot::PrismOpeningRelay.new(trading_lab_api: @lab, market_api: @market, hub: @hub,
                                         logger: StringIO.new, cards: cards, clock: -> { 0 })
    assert_equal 1, subject.deliver_pending
    assert_equal 1, subject.deliver_pending, "a repeated close gets acknowledged without another delivery"

    assert_equal [9], edits.map { |edit| edit.fetch(:message_id) }
    assert_equal [{ chat_id: 42, reply_to_message_id: 9, text: "🔀 Трейдер hay***@naver.com (…0E8F) закрив" }], replies
    assert_equal :sent, cards.find(chat_id: 42, ref: "5")[:close_notice]
  end

  def test_a_hub_that_refuses_an_edit_does_not_send_a_duplicate
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 42, ref: "5", message_id: 9)
    @lab = FakeLab.new([close_row(2).merge("opening_notification_id" => "5")])
    @market = FakeMarket.new([user("u-1")])
    hub = FakeHub.new
    hub.on_deliver = ->(_workspace, _opening) { raise Hub::Rejected, "unknown edit_message_id" if hub.edits.last }
    subject = Bot::PrismOpeningRelay.new(trading_lab_api: @lab, market_api: @market, hub: hub, logger: StringIO.new, cards: cards, clock: -> { 0 })

    assert_equal 0, subject.deliver_pending
    assert_equal [9], hub.edits
    assert_empty @lab.acks
    assert_equal "closing", cards.find(chat_id: 42, ref: "5")[:state]
  end
  def test_a_replaced_card_ends_done_and_a_yes_pressed_after_it_changes_nothing
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 42, ref: "5", message_id: 9)
    subject = close_relay(cards, [close_row(2).merge("opening_notification_id" => "5")], ->(_chat, _ref) { flunk "not a followed card" })
    subject.deliver_pending

    assert_equal [9], @hub.edits
    assert_equal "done", cards.find(chat_id: 42, ref: "5")[:state]
    assert_nil cards.advance(42, "5", from: "offered", to: "following"), "the press finds the card taken"
  end

  def test_a_yes_that_claimed_the_card_first_keeps_it_and_the_close_goes_to_its_card
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 42, ref: "5", message_id: 9)
    cards.advance(42, "5", from: "offered", to: "following")
    shown = []
    subject = close_relay(cards, [close_row(2).merge("opening_notification_id" => "5")], ->(chat, ref) { shown << [chat, ref] && true })
    subject.deliver_pending

    assert_equal [[42, "5"]], shown
    assert_empty @hub.edits, "the followed card is not replaced by the generic close"
  end

  def test_concurrent_yes_and_close_never_both_take_the_card
    10.times do
      cards = Bot::PositionCards.new
      cards.remember(chat_id: 42, ref: "5", message_id: 9)
      subject = close_relay(cards, [close_row(2).merge("opening_notification_id" => "5")], ->(_chat, _ref) { true })
      press = Thread.new { cards.with_card_lock(42, "5") { cards.advance(42, "5", from: "offered", to: "following") } }
      relay = Thread.new { subject.deliver_pending }
      [press, relay].each(&:join)
      followed = !press.value.nil?
      assert_equal(followed ? [] : [9], @hub.edits, "exactly one of them took the card")
    end
  end

  def test_an_unclear_failure_retries_the_same_edit_and_never_sends_a_second_message
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 42, ref: "5", message_id: 9)
    subject = close_relay(cards, [close_row(2).merge("opening_notification_id" => "5")], nil)
    failures = [Hub::Unavailable.new("timeout")]
    @hub.on_deliver = ->(_workspace, _opening) { raise failures.shift if failures.any? }

    assert_equal 0, subject.deliver_pending
    assert_empty @lab.acks, "nothing is acknowledged while unclear"
    assert_equal "closing", cards.find(chat_id: 42, ref: "5")[:state]
    subject.deliver_pending
    assert_equal [9, 9], @hub.edits, "the retry edits the same card; no new message"
    assert_equal [{ "id" => 2, "outcome" => "sent" }], @lab.acks
    assert_equal "done", cards.find(chat_id: 42, ref: "5")[:state]
  end
  def test_a_refused_known_card_does_not_stall_later_rows_and_exhausts_without_a_duplicate
    cards = Bot::PositionCards.new
    cards.remember(chat_id: 42, ref: "5", message_id: 9)
    failed = close_row(2).merge("opening_notification_id" => "5")
    subject = close_relay(cards, [failed, close_row(3)], nil)
    @hub.on_deliver = ->(_workspace, _opening) { raise Hub::Rejected, "cannot edit" if @hub.edits.last }

    assert_equal 1, subject.deliver_pending
    assert_equal [{ "id" => 3, "outcome" => "sent" }], @lab.acks
    assert_equal [9, nil], @hub.edits
    @lab.rows = [failed]
    (Bot::PrismOpeningRelay::MAX_CLOSE_EDIT_ATTEMPTS - 2).times { assert_equal 0, subject.deliver_pending }
    assert_equal 1, subject.deliver_pending
    assert_equal({ "id" => 2, "outcome" => "undeliverable" }, @lab.acks.last)
    assert_equal "done", cards.find(chat_id: 42, ref: "5")[:state]
    assert_equal [9] * Bot::PrismOpeningRelay::MAX_CLOSE_EDIT_ATTEMPTS, @hub.edits.compact
    assert_equal 1, @hub.edits.count(nil), "only the unrelated close was sent as a new message"
  end

  def test_terminal_followed_card_does_not_call_hub
    subject = close_relay(followed_cards, [close_row(2).merge("opening_notification_id" => "5")],
                          ->(_chat, _ref) { :undeliverable })
    assert_equal 1, subject.deliver_pending
    assert_equal [{ "id" => 2, "outcome" => "undeliverable" }], @lab.acks
    assert_empty delivered
  end

end
