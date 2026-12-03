# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require "pstore"
require "fileutils"

require_relative "namespace"

module ZeroXDA::Market::TelegramBot
  # Which Telegram message shows which trader opening, per chat, and how far the person has gone with it:
  #
  #   offered    the opening card was sent with its button
  #   following  the person said yes: the card shows their plan, is pinned and is kept current
  #   closed     the trader closed: the card asks the person to close their copy; `reply_id` is the short
  #              message that made a sound
  #   done       the person closed their copy: the card is a summary and is no longer pinned
  #
  # This is the interface's own state, kept by the bot that draws the cards. It survives restarts when a
  # directory is given (one PStore per chat); otherwise it lives in memory.
  class PositionCards
    STATES = %w[offered following closed done].freeze

    def initialize(state_dir: nil)
      @state_dir = state_dir
      FileUtils.mkdir_p(@state_dir, mode: 0o700) if @state_dir
      @memory = Hash.new { |hash, chat| hash[chat] = {} }
      @lock = Mutex.new
    end

    def remember(chat_id:, ref:, message_id:)
      update(chat_id, ref) { |card| (card || {}).merge(message_id: Integer(message_id), state: "offered") }
    end

    def find(chat_id:, ref:)
      read(chat_id)[ref.to_s]
    end

    # Changes one card; the block receives the card (nil if unknown) and returns its new form.
    def update(chat_id, ref)
      transaction(chat_id) do |cards|
        card = yield(cards[ref.to_s]&.dup)
        raise ArgumentError, "unknown card state" if card && !STATES.include?(card[:state])

        card ? cards[ref.to_s] = card : cards.delete(ref.to_s)
      end
    end

    # [chat_id, ref, card] for every card in one of `states`.
    def each_in(*states)
      chats.flat_map do |chat_id|
        read(chat_id).filter_map { |ref, card| [chat_id, ref, card] if states.include?(card[:state]) }
      end
    end

    private

    def chats
      return @lock.synchronize { @memory.keys } unless @state_dir

      Dir.glob("cards-*.pstore", base: @state_dir).filter_map do |name|
        Integer(name.delete_prefix("cards-").delete_suffix(".pstore"), 10, exception: false)
      end
    end

    def read(chat_id)
      transaction(chat_id) { |cards| cards.dup }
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
