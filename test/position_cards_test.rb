# frozen_string_literal: true

require_relative "test_helper"
require "tmpdir"
require "zero_x_da/market/telegram_bot/position_cards"

class PositionCardsTest < Minitest::Test
  Cards = ZeroXDA::Market::TelegramBot::PositionCards

  def test_a_card_moves_through_its_states_and_survives_a_restart_per_chat
    Dir.mktmpdir do |dir|
      cards = Cards.new(state_dir: dir)
      cards.remember(chat_id: 1, ref: "42", message_id: 55)
      cards.remember(chat_id: 2, ref: "42", message_id: 7)
      cards.update(1, "42") { |card| card.merge(state: "following", owner: "o") }

      restarted = Cards.new(state_dir: dir)
      assert_equal({ message_id: 55, state: "following", owner: "o" }, restarted.find(chat_id: 1, ref: "42"))
      assert_equal "offered", restarted.find(chat_id: 2, ref: 42)[:state], "a reference is the same as a number or a string"
      assert_equal [[1, "42"]], restarted.each_in("following").map { |chat, ref, _| [chat, ref] }
      assert_raises(ArgumentError) { restarted.update(1, "42") { |card| card.merge(state: "lost") } }
      restarted.update(1, "42") { nil }
      assert_nil restarted.find(chat_id: 1, ref: "42")
    end
  end

  def test_without_a_directory_cards_live_in_memory
    cards = Cards.new
    cards.remember(chat_id: 3, ref: "1", message_id: 9)
    assert_equal [[3, "1"]], cards.each_in("offered").map { |chat, ref, _| [chat, ref] }
  end
end
