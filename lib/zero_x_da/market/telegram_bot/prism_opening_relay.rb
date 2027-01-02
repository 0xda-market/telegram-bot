# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require "json"
require "time"

require_relative "namespace"
require_relative "trading_lab_api"
require_relative "trader_watch_preview"
require_relative "prism_hub_client"
require_relative "lead_watch_alerts"
require_relative "position_offer"

module ZeroXDA::Market::TelegramBot
  # Carries Trading Lab's news of a followed lead trader (a fresh opening with its stake, a confirmed close
  # with its result, a losing streak) to the brokers who follow the trader.
  #
  #   Trading Lab (pending openings, owned by an opaque reference)
  #     -> this relay finds which broker the reference is
  #     -> Prism Hub (renders it with Prism Porter and sends it to the broker's private chat)
  #     -> acknowledgement back to Trading Lab.
  #
  # Trading Lab never learns who a broker is and Hub never learns the owner reference. Nothing here
  # places or copies an order: a message states what the trader did and the broker decides.
  #
  # One poller (the bot runs one process). Delivery is at least once, like the feed it reads:
  # an opening is acknowledged only after Hub accepted it, or when it can never be delivered. One
  # that could not be tried (Hub down) stays pending until Trading Lab's delivery window closes.
  #
  # People do not wait for each other: when a delivery to one person fails, their news rests for a while
  # and everyone else's goes on. Only what everyone shares (no connection to Hub, a refused credential)
  # stops a pass.
  class PrismOpeningRelay
    POLL_SECONDS = 15
    BATCH = 20
    BROKERS_TTL_SECONDS = 60
    MAX_BACKOFF_SECONDS = 300
    MAX_CLOSE_EDIT_ATTEMPTS = 8
    ROLES = LeadWatchAlerts::ROLES
    # Schema 2 of Trading Lab's Prism feed: openings with the trader's stake and the quote at the signal,
    # confirmed closes and losing streaks, each with the trader's record.
    SCHEMA = 2
    OPENING_KIND = "trading.lead-opening"

    # Where the bot keeps the counts its probe shows, beside its other state; nil without a state directory.
    def self.tally_path(env)
      directory = env["WATCH_LIST_STATE_DIR"].to_s
      File.join(directory, "relay-deliveries.json") unless directory.empty?
    end

    def initialize(trading_lab_api:, market_api:, hub:, logger: $stdout, cards: nil, close_card: nil, close_digest: nil, tally_path: nil,
                   clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }, now: -> { Time.now.utc })
      @lab = trading_lab_api
      @market = market_api
      @hub = hub
      @cards = cards
      @close_card = close_card
      @close_digest = close_digest
      @logger = logger
      @clock = clock
      @now = now
      @brokers = nil
      @brokers_read_at = nil
      @workspaces = {}
      @resting = {}
      @tally_path = tally_path
      @tally = Hash.new(0)
    end

    # Hands one pass of pending openings to Hub. Returns how many were settled (sent or refused for
    # good). Raises when Hub or Market cannot be used right now, after acknowledging what was settled.
    # A failure that concerns one person is theirs alone: see #rest.
    def deliver_pending
      rows = @lab.prism_watch_openings(limit: BATCH, schema: SCHEMA)
      return 0 if rows.empty?

      brokers = brokers_by_owner
      acks = []
      failure = nil
      rows.each do |row|
        owner = row.fetch("owner_ref")
        next if resting?(owner)

        outcome = settle(row, brokers)
        next unless outcome

        @resting.delete(owner)
        count(outcome)
        acks << { "id" => row.fetch("notification_id"), "outcome" => outcome }
      rescue PrismHubClient::Unreachable, PrismHubClient::Unauthorized => error
        count(probe_name(error))
        failure = error
        break
      rescue StandardError => error
        rest(owner, error)
      end
      @lab.prism_watch_acknowledge(acks) unless acks.empty?
      raise failure if failure

      acks.size
    end

    # Counts only, and nothing changes: what one pass would meet, without delivering or acknowledging
    # anything. It reads the queue and the brokers like a pass does and then asks Hub for the one
    # record an opening needs (an idempotent upsert a pass would make itself), so that a Hub that
    # refuses it shows as the refusing error's class and Hub's stable code. `deliveries` is how the
    # running relay's own deliveries ended since the bot started, counted the same way. No owner,
    # trader, broker, message or id appears in the result.
    def probe(limit: BATCH)
      report = { "deliveries" => tally, "stage" => "queue" }.compact
      rows = @lab.prism_watch_openings(limit: limit, schema: SCHEMA)
      report["rows"] = rows.size
      report["kinds"] = rows.map { |row| row.dig("artifact", "artifact_kind").to_s[/\A[a-z.\-]{1,40}\z/] || "other" }.tally.sort.to_h
      report["stage"] = "brokers"
      brokers = brokers_by_owner
      report["brokers_known"] = brokers.size
      report["no_broker"] = rows.count { |row| !brokers[row.fetch("owner_ref")] }
      report["expired"] = rows.count { |row| expired?(row) }
      report["stage"] = "hub_record"
      row = rows.find { |candidate| brokers[candidate["owner_ref"]] && !expired?(candidate) && candidate.dig("artifact", "artifact_kind") == OPENING_KIND }
      report["hub_record"] = row ? probe_record(row) : "no_opening_to_try"
      report.delete("stage")
      report
    rescue StandardError => error
      report.merge("failed" => probe_name(error))
    end

    # One poller. After a failure the pause doubles up to five minutes, so a Hub or Trading Lab that
    # is down (or not yet upgraded) is not hammered; the first success returns to the normal pace.
    def start(interval: POLL_SECONDS, sleeper: ->(seconds) { sleep(seconds) })
      keep_tally
      Thread.new do
        pause = interval
        loop do
          begin
            deliver_pending
            pause = interval
          rescue StandardError => error
            @logger&.puts("prism opening relay: #{error.class}: #{error.message}")
            pause = [pause * 2, MAX_BACKOFF_SECONDS].min
          end
          sleeper.call(pause)
        end
      end.tap { |thread| thread.report_on_exception = false }
    end

    private

    def resting?(owner)
      @resting.key?(owner) && @clock.call < @resting.fetch(owner).fetch(:until)
    end

    # Leaves one person's news pending and tries them again later, each time after twice as long.
    def rest(owner, error)
      pause = [(@resting.dig(owner, :pause) || POLL_SECONDS) * 2, MAX_BACKOFF_SECONDS].min
      @resting[owner] = { pause: pause, until: @clock.call + pause }
      count(probe_name(error))
      @logger&.puts("prism opening relay: delivery failed #{failure_tokens(error)}")
    end

    # The probe is another process, so the counts are kept in a file. Losing them never costs a delivery.
    def count(ending)
      @tally[ending] += 1
      keep_tally
    end

    def keep_tally
      return unless @tally_path

      draft = "#{@tally_path}.new"
      File.write(draft, JSON.generate(@tally))
      File.rename(draft, @tally_path)
    rescue SystemCallError => error
      @logger&.puts("prism opening relay: counts not kept (#{error.class})")
    end

    def tally
      counts = JSON.parse(File.read(@tally_path)) if @tally_path && File.exist?(@tally_path)
      counts if counts.is_a?(Hash)
    rescue SystemCallError, JSON::ParserError
      nil
    end

    # "sent", "undeliverable", or nil when this row should retry independently.
    # Any other failure is raised: see #deliver_pending for whose it is.
    def settle(row, brokers)
      broker = brokers[row.fetch("owner_ref")]
      return "undeliverable" unless broker

      opening_id = row["opening_notification_id"]
      decision, edit = close_target(broker, opening_id)
      return decision if decision

      opening = TraderWatchPreview.artifact(row)
      # An expired opening is never delivered late.
      return "undeliverable" if opening.dig("artifact", "artifact_kind") == OPENING_KIND && expired?(row)

      remember_close_trader(broker, opening_id, opening.fetch("artifact").fetch("payload")) if edit
      offers = offers_for(row, opening)
      attempts = 0
      begin
        workspace = workspace_for(broker)
        if @close_digest && !edit && opening.dig("artifact", "artifact_kind") == "trading.lead-close"
          ref = row.fetch("notification_id").to_s
          @close_digest.with_close(broker.fetch(:telegram_user_id), ref, opening.dig("artifact", "payload")) do
            deliver(workspace, opening, [{ "id" => "close_details", "ref" => ref }])
          end
        else
          deliver(workspace, opening, offers, edit)
        end
        remember_owner(broker, row) unless offers.empty?
        finish_replacement(broker, opening_id) if edit
        "sent"
      rescue PrismHubClient::Denied
        @workspaces.delete(broker.fetch(:user_id))
        attempts += 1
        retry if attempts < 2
        finish_replacement(broker, opening_id, outcome: "undeliverable") if edit
        "undeliverable"
      end
    rescue PrismHubClient::Unreachable
      raise
    rescue PrismHubClient::Unavailable
      raise unless @cards && opening_id && broker &&
                   @cards.find(chat_id: broker.fetch(:telegram_user_id), ref: opening_id)

      defer_close(broker, opening_id)
    rescue PrismHubClient::Rejected, ArgumentError, KeyError
      "undeliverable"
    end

    # Claim under the per-card lock, then release it before the Hub edit/bind request.
    # The persisted replacing flag keeps a later accept from taking the same opening.
    def close_target(broker, opening_id)
      return [nil, nil] unless @cards && opening_id

      chat_id = broker.fetch(:telegram_user_id)
      @cards.with_card_lock(chat_id, opening_id) do
        card = @cards.find(chat_id: chat_id, ref: opening_id)
        return [nil, nil] unless card
        return ["undeliverable", nil] if card[:close_delivery] == "undeliverable"
        return ["sent", nil] if %w[stopping done].include?(card[:state])
        if card[:state] == "unavailable"
          return [card[:delivery] == :undeliverable ? "undeliverable" : nil, nil]
        end

        if card[:state] == "offered"
          card = @cards.advance(chat_id, opening_id, from: "offered", to: "closing", replacing: true)
        end
        return [nil, card.fetch(:message_id)] if card[:replacing]

        raise PrismHubClient::Unavailable, "Position close handler unavailable" unless @close_card

        case @close_card.call(chat_id, opening_id.to_s)
        when true then ["sent", nil]
        when :undeliverable then ["undeliverable", nil]
        else [nil, nil] # definitely missing message; there is no original to duplicate
        end
      end
    end

    # The card refreshes itself only for the person it was delivered to, so it keeps whose opening it shows.
    def remember_owner(broker, row)
      return unless @cards

      chat_id = broker.fetch(:telegram_user_id)
      ref = row.fetch("notification_id").to_s
      @cards.with_card_lock(chat_id, ref) do
        card = @cards.find(chat_id: chat_id, ref: ref)
        @cards.annotate(chat_id, ref, owner: row.fetch("owner_ref")) if card && card[:owner].nil?
      end
    end

    # The endpoint owns the reply and its receipt. Store the label before Hub asks it to edit.
    def remember_close_trader(broker, opening_id, payload)
      @cards.annotate(broker.fetch(:telegram_user_id), opening_id, close_trader: trader_who(payload))
    end

    # The name the cards show: this owner's label, else the trader's public name, with the code's last four.
    def trader_who(payload)
      code = payload["trader_code"].to_s
      tail = code.empty? ? nil : "…#{code[-4..] || code}"
      name = [payload["owner_label"], payload.dig("trader", "name")].find { |value| value.is_a?(String) && !value.strip.empty? }
      return tail unless name

      tail ? "#{name.strip} (#{tail})" : name.strip
    end

    def finish_replacement(broker, opening_id, outcome: "sent")
      chat_id = broker.fetch(:telegram_user_id)
      @cards.with_card_lock(chat_id, opening_id) do
        @cards.advance(chat_id, opening_id, from: "closing", to: "done", close_delivery: outcome)
      end
    end

    # Do not stall other recipients or turn an ambiguous edit into a second message.
    # Keep the retry budget with the card so restarting the bot does not reset it.
    def defer_close(broker, opening_id)
      chat_id = broker.fetch(:telegram_user_id)
      @cards.with_card_lock(chat_id, opening_id) do
        card = @cards.find(chat_id: chat_id, ref: opening_id)
        return "undeliverable" if card[:close_delivery] == "undeliverable"
        return "sent" if %w[stopping done].include?(card[:state])

        attempts = card.fetch(:close_edit_attempts, 0) + 1
        if attempts >= MAX_CLOSE_EDIT_ATTEMPTS
          @cards.advance(chat_id, opening_id, from: %w[offered following closing], to: "done",
                         close_delivery: "undeliverable", close_edit_attempts: attempts)
          @logger&.puts("prism opening relay: position close edit exhausted")
          "undeliverable"
        else
          @cards.annotate(chat_id, opening_id, close_edit_attempts: attempts)
          nil
        end
      end
    end

    def expired?(row)
      Time.iso8601(row.fetch("expires_at")) <= @now.call
    end

    # Asks Hub for the record an opening's follow button needs. Returns the notification id.
    def issue_offer_record(row, opening)
      payload = opening.dig("artifact", "payload")
      id = Integer(row.fetch("notification_id").to_s, 10)
      @hub.issue_record(
        kind: PositionOffer::RECORD_KIND, subject: PositionOffer.subject(id), keys: [payload.fetch("trader_code")],
        body: payload.slice("trader_code", "instrument", "side"),
        offers: [{ "id" => PositionOffer::FOLLOW, "until" => row.fetch("expires_at") }]
      )
      id
    end

    def probe_record(row)
      issue_offer_record(row, TraderWatchPreview.artifact(row))
      "ok"
    rescue StandardError => error
      probe_name(error)
    end

    # The error's class and, for a Hub refusal, its stable code: never its message.
    def probe_name(error)
      code = error.respond_to?(:code) ? error.code.to_s[/\A[a-z0-9._\-]{1,64}\z/] : nil
      [error.class.name.to_s[/\A[A-Za-z:]{1,60}\z/] || "Error", code].compact.join(" ")
    end

    # Tokens the log summary counts (`http_503 unavailable`), then Hub's stable code. Never the message.
    def failure_tokens(error)
      status = error.respond_to?(:status) ? error.status : nil
      code = error.respond_to?(:code) ? error.code : nil
      ["http_#{status || "none"}", error.class.name.to_s.split("::").last.to_s.downcase, code].compact.join(" ")
    end

    # State deduplicates repeated issues by kind and subject. An opening whose follow record Hub does not
    # take is still news and still a card; the refusal is logged with tokens the log summary counts
    # (`record failed http_503 unavailable`), so it shows without reading a log line.
    def offers_for(row, opening)
      return [] unless opening.dig("artifact", "artifact_kind") == OPENING_KIND

      begin
        issue_offer_record(row, opening)
      rescue PrismHubClient::Unauthorized
        raise
      rescue PrismHubClient::Error => error
        @logger&.puts("prism opening relay: record failed #{failure_tokens(error)}")
      end
      # The card's own buttons (Enter, Follow, Hide) never use Hub's record, so an opening is always a card:
      # without it the opening would arrive with no buttons and its close as a second message.
      [{ "id" => PositionOffer::FOLLOW, "ref" => Integer(row.fetch("notification_id").to_s, 10).to_s }]
    end

    # A person who has never been delivered to is onboarded and bound to their private chat now; the
    # steps are idempotent, and what worked is remembered until Hub refuses it.
    def workspace_for(broker)
      @workspaces[broker.fetch(:user_id)] ||= begin
        telegram_user_id = broker.fetch(:telegram_user_id)
        workspace = @hub.onboard(telegram_user_id: telegram_user_id)
        @hub.ensure_bot_instance(telegram_user_id: telegram_user_id)
        @hub.bind_private_chat(workspace_id: workspace, telegram_user_id: telegram_user_id, chat_id: telegram_user_id)
        workspace
      end
    end

    # owner reference => the active broker or admin it stands for, with a private chat.
    def brokers_by_owner
      now = @clock.call
      return @brokers if @brokers && now - @brokers_read_at < BROKERS_TTL_SECONDS

      @brokers = @market.active_users.each_with_object({}) do |user, found|
        attributes = user.fetch("attributes", {})
        next unless attributes["status"] == "active" && ROLES.include?(attributes["role"])

        telegram_user_id = Integer(attributes["telegram_user_id"].to_s, 10, exception: false)
        chat_id = Integer(attributes["telegram_chat_id"].to_s, 10, exception: false)
        # Hub reaches the person through their private chat, whose id is their Telegram id.
        next unless telegram_user_id&.positive? && chat_id == telegram_user_id

        found[@lab.watch_owner_reference(user.fetch("id"))] = { user_id: user.fetch("id"), telegram_user_id: telegram_user_id }
      end
      @brokers_read_at = now
      @brokers
    end

    # Retry an older rendering with the same position buttons.
    def deliver(workspace, opening, offers, edit = nil)
      extra = offers.empty? ? {} : { offers: offers }
      extra[:edit_message_id] = edit if edit
      @hub.deliver_opening(workspace_id: workspace, opening: opening, **extra)
    rescue PrismHubClient::Rejected
      # A generic Hub refusal does not prove that the card is missing; it might be
      # an older deployment without edit support. Keep that close pending.
      raise PrismHubClient::Unavailable, "Position card edit refused; no duplicate sent" if edit
      older = TraderWatchPreview.older(opening)
      raise unless older

      @hub.deliver_opening(workspace_id: workspace, opening: older, **extra)
    end
  end
end
