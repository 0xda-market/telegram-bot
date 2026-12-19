# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require "pstore"
require "fileutils"
require "monitor"

require_relative "namespace"

module ZeroXDA::Market::TelegramBot
  # Which Telegram message shows which trader opening, per chat, and how far the person has gone with it:
  #
  #   offered    the opening card was sent with its button
  #   following  the person said yes: the card shows their plan (pinned if actionable) or that they only watch
  #   closing    the trader closed and the card is being changed; a close that failed half-way is retried from here
  #   closed     the card asks the person to close their copy
  #   done       nothing more happens: the person closed their copy, they only watched, or the close replaced
  #              a card nobody followed
  #   unavailable Telegram confirmed the message or chat can no longer be edited; never refresh it
  #
  # Advance claims a forward-only state change. Card writers use with_card_lock around
  # the check, Telegram edit, and transition so no delayed writer can overwrite a close.
  #
  # This is the interface's own state, kept by the bot that draws the cards. It survives restarts when a
  # directory is given (one PStore per chat); otherwise it lives in memory.
  class PositionCards
    STATES = %w[offered following stopping closing closed done unavailable].freeze
    CARD_LOCK_COUNT = 64

    def initialize(state_dir: nil)
      @state_dir = state_dir
      FileUtils.mkdir_p(@state_dir, mode: 0o700) if @state_dir
      @memory = Hash.new { |hash, chat| hash[chat] = {} }
      @lock = Mutex.new
      @card_locks = Array.new(CARD_LOCK_COUNT) { Monitor.new }
    end

    # Keep the state check, Telegram edit, and transition in one operation per card.
    # Bounded stripes avoid retaining a lock for every opening. Do not hold the
    # PStore transaction across a Telegram request.
    def with_card_lock(chat_id, ref, &block)
      @card_locks[[Integer(chat_id), ref.to_s].hash % CARD_LOCK_COUNT].synchronize(&block)
    end

    # The message an opening's card is. A card that is already known keeps its message and its state: a
    # retried delivery never sets a followed card back.
    def remember(chat_id:, ref:, message_id:)
      transaction(chat_id) do |cards|
        cards[ref.to_s] ||= { message_id: Integer(message_id), state: "offered" }
        cards[ref.to_s].dup
      end
    end

    def find(chat_id:, ref:)
      transaction(chat_id) { |cards| cards[ref.to_s]&.dup }
    end

    def btc_reply_ref(chat_id, message_id)
      return unless message_id.is_a?(Integer) && message_id.positive?

      transaction(chat_id) { |cards| cards.find { |_, card| card[:message_id] == message_id }&.first }
    end

    def known_message?(chat_id:, message_id:)
      transaction(chat_id) { |cards| cards.each_value.any? { |card| card[:message_id] == message_id } }
    end

    # Find the stable opening reference for a Hub edit of a claimed close.
    def replacement_ref(chat_id:, message_id:)
      transaction(chat_id) do |cards|
        cards.find { |_, card| card[:message_id] == message_id && card[:replacing] && (card[:state] == "closing" || (card[:state] == "done" && card[:close_rendered])) }&.first
      end
    end

    # The language of the newest card in the chat that has one, or nil.
    def locale_of(chat_id)
      transaction(chat_id) { |cards| cards.each_value.filter_map { |card| card[:locale] }.last }
    end

    # Moves the card to `to` if it is in one of `from`, with `attributes`; returns the card as moved, or nil when
    # it is unknown or elsewhere. Only forward moves exist.
    def advance(chat_id, ref, from:, to:, **attributes)
      from = Array(from)
      raise ArgumentError, "unknown card state" unless (from + [to]).all? { |state| STATES.include?(state) }
      raise ArgumentError, "a card only moves forward" unless from.all? { |state| rank(state) < rank(to) }

      transaction(chat_id) do |cards|
        card = cards[ref.to_s]
        next unless card && from.include?(card[:state])

        cards[ref.to_s] = card.merge(attributes).merge(state: to)
        cards[ref.to_s].dup
      end
    end

    # Adds facts to a card without moving it.
    def annotate(chat_id, ref, **attributes)
      raise ArgumentError, "use advance to move a card" if attributes.key?(:state)

      transaction(chat_id) do |cards|
        next unless cards[ref.to_s]

        cards[ref.to_s] = cards[ref.to_s].merge(attributes)
        cards[ref.to_s].dup
      end
    end

    # [chat_id, ref, card] for every card in one of `states`.
    def each_in(*states)
      chats.flat_map do |chat_id|
        transaction(chat_id) { |cards| cards.map { |ref, card| [ref, card.dup] } }
          .filter_map { |ref, card| [chat_id, ref, card] if states.include?(card[:state]) }
      end
    end

    private

    def rank(state) = STATES.index(state)

    def chats
      return @lock.synchronize { @memory.keys } unless @state_dir

      Dir.glob("cards-*.pstore", base: @state_dir).filter_map do |name|
        Integer(name.delete_prefix("cards-").delete_suffix(".pstore"), 10, exception: false)
      end
    end

    def transaction(chat_id)
      chat_id = Integer(chat_id)
      @lock.synchronize do
        return yield(@memory[chat_id]) unless @state_dir

        store = PStore.new(File.join(@state_dir, "cards-#{chat_id}.pstore"))
        store.transaction do
          store[:cards] ||= {}
          yield store[:cards]
        end
      end
    end
  end
end
