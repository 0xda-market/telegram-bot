# frozen_string_literal: true
# © 2027 aiaiaiai · aiaiaiai.org

require_relative "test_helper"
require "zero_x_da/market/telegram_bot/chat_pace"
require "zero_x_da/market/telegram_bot/telegram_api"

class ChatPaceTest < Minitest::Test
  Bot = ZeroXDA::Market::TelegramBot

  def setup
    @time = 100.0
    @pace = Bot::ChatPace.new(clock: -> { @time }, sleeper: ->(seconds) { @time += seconds })
  end

  # What one pass over cards that all changed edits: [ref, when].
  def pass(cards)
    @pace.due(cards).filter_map do |chat_id, ref|
      @pace.breathe(chat_id)
      [ref, @time] if @pace.turn?(chat_id, ref)
    end
  end

  def test_a_chat_with_many_cards_gets_them_all_in_turns_a_second_apart
    cards = (1..40).map { |ref| [1, ref.to_s, {}] }
    passes = Array.new(3) { pass(cards) }
    edits = passes.flatten(1)

    assert_equal [15, 15, 15], passes.map(&:size)
    assert_equal (1..40).map(&:to_s) + %w[1 2 3 4 5], edits.map(&:first), "every card has had its turn before one gets a second"
    assert_equal [1.0], edits.map(&:last).each_cons(2).map { |before, after| after - before }.uniq
  end

  def test_chats_take_turns_so_one_does_not_wait_out_the_other
    order = @pace.due([[1, "a", {}], [1, "b", {}], [1, "c", {}], [2, "d", {}], [2, "e", {}]])

    assert_equal %w[a d b e c], order.map { |_, ref| ref }
    order.each { |chat_id, ref| assert @pace.turn?(chat_id, ref) }
  end

  def test_a_card_has_one_answer_for_a_whole_pass_and_counts_once
    cards = (1..16).map { |ref| [1, ref.to_s, {}] }
    @pace.due(cards)
    3.times { assert @pace.turn?(1, "1") }
    (2..15).each { |ref| assert @pace.turn?(1, ref.to_s) }
    2.times { refute @pace.turn?(1, "16") }

    assert_equal "16", @pace.due(cards).first[1]
    assert @pace.turn?(1, "16")
  end

  def test_a_chat_is_left_alone_for_as_long_as_telegram_asks_also_when_the_refusal_is_wrapped
    refusal = Bot::TelegramAPI::Error.new("Too Many Requests: retry after 35", status: 429, retry_after: 35)
    @pace.heed(1, Bot::TelegramAPI::Error.new("Bad Request", status: 400))
    refute @pace.quiet?(1)
    @pace.heed(1, refusal)
    wrapped = begin
      begin
        raise refusal
      rescue Bot::TelegramAPI::Error
        raise IOError, "pending"
      end
    rescue IOError => error
      error
    end
    @pace.heed(2, wrapped)

    assert_equal [true, true, false], [1, 2, 3].map { |chat_id| @pace.quiet?(chat_id) }
    @time += 35
    assert_equal [false, false], [1, 2].map { |chat_id| @pace.quiet?(chat_id) }
  end
end
