# frozen_string_literal: true
# © 2027 aiaiaiai · aiaiaiai.org

require_relative "namespace"

module ZeroXDA::Market::TelegramBot
  # How often the bot may touch up what a chat already shows, such as the live price on a card. Telegram
  # takes about one message a second in one chat, edits included. Beyond that it refuses everything there,
  # news too, and says how long to wait (https://core.telegram.org/bots/faq). So live numbers give way first:
  # a pass edits a few cards of a chat, the longest untouched first, and leaves a chat alone while Telegram
  # asks for it.
  class ChatPace
    PER_PASS = 15
    SPACING = 1.0

    def initialize(clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }, sleeper: ->(seconds) { sleep(seconds) })
      @clock = clock
      @sleeper = sleeper
      @edited = {}
      @edited_in = {}
      @quiet = {}
      start_pass
    end

    # Starts a pass: the [chat_id, ref, …] cards in the order they are due, one of every chat in turn.
    def due(cards)
      start_pass
      @edited = @edited.slice(*cards.map { |chat_id, ref| [chat_id, ref] })
      ranked = cards.group_by(&:first).values.flat_map do |own|
        own.sort_by.with_index { |(chat_id, ref), index| [@edited.fetch([chat_id, ref], -Float::INFINITY), index] }.each_with_index.to_a
      end
      ranked.sort_by.with_index { |(_, rank), index| [rank, index] }.map(&:first)
    end

    # Waits until a second has passed since the last edit in this chat.
    def breathe(chat_id)
      pause = @edited_in.fetch(chat_id, -SPACING) + SPACING - @clock.call
      @sleeper.call(pause) if pause.positive?
    end

    # Whether this card may be edited in this pass, once and for the whole pass. Ask only when the card has
    # something new to show: a yes is counted.
    def turn?(chat_id, ref)
      @turns.fetch([chat_id, ref]) do |card|
        next @turns[card] = false unless @left[chat_id].positive?

        @left[chat_id] -= 1
        @edited[card] = @edited_in[chat_id] = @clock.call
        @turns[card] = true
      end
    end

    def quiet?(chat_id) = @clock.call < @quiet.fetch(chat_id, -Float::INFINITY)

    # Remembers how long Telegram asked to leave this chat alone, when that is what the error says.
    def heed(chat_id, error)
      seconds = [error, error.cause].filter_map { |known| known.retry_after if known.respond_to?(:retry_after) }.first
      @quiet[chat_id] = @clock.call + seconds if seconds
    end

    private

    def start_pass
      @left = Hash.new(PER_PASS)
      @turns = {}
    end
  end
end
