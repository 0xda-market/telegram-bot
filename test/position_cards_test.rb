# frozen_string_literal: true

require_relative "test_helper"
require "tmpdir"
require "zero_x_da/market/telegram_bot/position_cards"

class PositionCardsTest < Minitest::Test
  Cards = ZeroXDA::Market::TelegramBot::PositionCards

  def test_a_card_moves_forward_by_claims_and_survives_a_restart_per_chat
    Dir.mktmpdir do |dir|
      cards = Cards.new(state_dir: dir)
      cards.remember(chat_id: 1, ref: "42", message_id: 55)
      cards.remember(chat_id: 2, ref: "42", message_id: 7)
      assert_equal "following", cards.advance(1, "42", from: "offered", to: "following", owner: "o")[:state]
      assert_nil cards.advance(1, "42", from: "offered", to: "following"), "a step is claimed once"

      restarted = Cards.new(state_dir: dir)
      assert_equal({ message_id: 55, state: "following", owner: "o" }, restarted.find(chat_id: 1, ref: "42"))
      assert_equal "offered", restarted.find(chat_id: 2, ref: 42)[:state], "a reference is the same as a number or a string"
      assert_equal [[1, "42"]], restarted.each_in("following").map { |chat, ref, _| [chat, ref] }
      assert restarted.known_message?(chat_id: 1, message_id: 55)
      refute restarted.known_message?(chat_id: 1, message_id: 7), "another chat's message is not this chat's card"
    end
  end

  def test_a_card_never_moves_back_and_a_retried_delivery_never_resets_it
    cards = Cards.new
    cards.remember(chat_id: 1, ref: "42", message_id: 55)
    cards.advance(1, "42", from: "offered", to: "following")
    assert_equal({ message_id: 55, state: "following" }, cards.remember(chat_id: 1, ref: "42", message_id: 99))
    assert_raises(ArgumentError) { cards.advance(1, "42", from: "following", to: "offered") }
    assert_raises(ArgumentError) { cards.advance(1, "42", from: "following", to: "lost") }
    assert_raises(ArgumentError) { cards.annotate(1, "42", state: "done") }
    assert_equal "x", cards.annotate(1, "42", digest: "x")[:digest]
    assert_nil cards.annotate(1, "nope", digest: "x")
  end

  def test_concurrent_claims_have_one_winner
    cards = Cards.new
    cards.remember(chat_id: 1, ref: "42", message_id: 55)
    winners = 8.times.map { Thread.new { cards.advance(1, "42", from: "offered", to: "done") } }.map(&:value).compact
    assert_equal 1, winners.size
  end

  def test_without_a_directory_cards_live_in_memory
    cards = Cards.new
    cards.remember(chat_id: 3, ref: "1", message_id: 9)
    assert_equal [[3, "1"]], cards.each_in("offered").map { |chat, ref, _| [chat, ref] }
  end
end
