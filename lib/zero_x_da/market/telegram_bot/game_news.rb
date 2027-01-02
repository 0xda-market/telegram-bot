# frozen_string_literal: true
# © 2027 aiaiaiai · aiaiaiai.org

require "fileutils"
require "pstore"
require_relative "namespace"
require_relative "market_api"
require_relative "message_delivery"
require_relative "paper_game"
require_relative "trading_lab_api"
require_relative "../../trading_game/news"

module ZeroXDA::Market::TelegramBot
  # Tells people what happened in their paper games. Trading Lab keeps every piece of news until it hears that it was
  # told, so a restart or an outage delays news and loses none.
  #
  # Openings come silently. Of everything that came at once for a person only the first message rings.
  class GameNews
    INTERVAL = 15
    LONGEST_INTERVAL = 300
    # Who plays is read again after this long. Whoever opens the game is known at once.
    PEOPLE_INTERVAL = 300
    # Telegram lets a bot write about one message a second to a chat.
    PACE = 1.1

    Player = Data.define(:chat_id, :language)

    def initialize(trading_lab_api:, market_api:, telegram_api:, directory: nil, clock: -> { Time.now }, pause: ->(seconds) { sleep(seconds) })
      @lab = trading_lab_api
      @market = market_api
      @delivery = MessageDelivery.new(telegram_api, "paper game")
      @clock = clock
      @pause = pause
      @openings = Openings.new(directory)
      @lock = Mutex.new
      @players = {}
      # Told, but not yet confirmed to the lab.
      @told = []
    end

    # A lab that does not answer is asked less and less often.
    def start(interval: INTERVAL)
      Thread.new do
        wait = interval
        loop do
          sleep wait
          tick
          wait = interval
        rescue StandardError => error
          wait = [wait * 2, LONGEST_INTERVAL].min
          warn "paper game news failed (#{error.class})"
        end
      end
      self
    end

    def meet(owner, chat_id, language)
      @lock.synchronize { @players = @players.merge(owner => Player.new(chat_id, language)) }
    end

    def tick
      confirm
      read_players
      players.keys.each_slice(TradingLabAPI::GAME_OWNERS) do |owners|
        until owners.empty?
          news = @lab.game_news(owners: owners)
          # Telegram does not take more for these people now: the next pass tries again.
          owners -= deliver(news)
          break if news.size < TradingLabAPI::GAME_NEWS
        end
      end
    end

    private

    # One message to everybody, then the next one, so that nobody waits for somebody else's pause. Returns the owners
    # whose news has to wait.
    def deliver(news)
      waiting = []
      queues = news.group_by { |item| item["owner"] }.transform_values { |items| messages(items) }
      until queues.empty?
        queues.each do |owner, messages|
          items, rings = messages.shift
          next if items.nil? || tell(players[owner], items, rings)

          waiting << owner
          messages.clear
        end
        queues.reject! { |_, messages| messages.empty? }
        confirm
        @pause.call(PACE)
      end
      waiting
    end

    # A person's news in order, as the items of each message and whether it rings. A bet that was opened and closed
    # in the meantime is told by its result, and the bets a person ended are told by the summary of the game.
    def messages(items)
      closed = items.filter_map { |item| item["position"] if item["kind"] == "closed" }
      untold, told = items.partition { |item| item["kind"] == "opened" ? closed.include?(item["position"]) : item.dig("facts", "left_by") == "player" }
      note(untold)
      groups = told.slice_when { |one, other| [one, other].any? { |item| item["kind"] != "opened" } }.to_a
      loud = groups.find { |group| group.first["kind"] != "opened" }
      groups.map { |group| [group, group.equal?(loud)] }
    end

    # False when it is worth another try.
    def tell(player, items, rings)
      message = compose(player, items, rings)
      sent = message ? @delivery.call(**message) : {}
      return false unless sent

      note(items, sent["message_id"])
      true
    end

    def compose(player, items, rings)
      news = ZeroXDA::TradingGame::News.new(ZeroXDA::TradingGame::Copy.new(player.language))
      opening = @openings.message(items.first["position"]) if items.first["kind"] == "closed"
      { chat_id: player.chat_id, text: news.text(items), reply_markup: news.keyboard(items) { |code| "wv:#{code}" }, link_preview_options: PaperGame::NO_LINK_PREVIEW,
        disable_notification: !rings, reply_parameters: opening && { message_id: opening, allow_sending_without_reply: true } }.compact
    rescue KeyError, TypeError, NoMethodError, ArgumentError => error
      # News this version has no words for must not hold back the rest.
      warn "paper game news was left out (#{error.class})"
      nil
    end

    def note(items, message_id = nil)
      @told.concat(items.map { |item| item.fetch("id") })
      opened, others = items.partition { |item| item["kind"] == "opened" }
      @openings.keep(opened.map { |item| item["position"] }, message_id) if message_id
      @openings.drop(others.filter_map { |item| item["position"] })
    end

    def confirm
      until @told.empty?
        ids = @told.first(TradingLabAPI::GAME_NEWS)
        @lab.game_news_told(ids: ids)
        @told -= ids
      end
    end

    def players = @lock.synchronize { @players }

    def read_players
      now = @clock.call
      return if @read_at && now - @read_at < PEOPLE_INTERVAL

      people = @market.active_users.select { |user| PaperGame.open_to?(user) && user.dig("attributes", "telegram_user_id") }.to_h do |user|
        attributes = user.fetch("attributes")
        [@lab.watch_owner_reference(user.fetch("id")), Player.new(Integer(attributes["telegram_user_id"]), attributes["language_code"])]
      end
      @lock.synchronize { @players = people }
      @read_at = now
    rescue MarketAPI::Error => error
      warn "paper game news keeps the people it knows (#{error.class})"
    end

    # Which message told an opening, so that its result answers it. Survives restarts when a directory is given.
    class Openings
      def initialize(directory)
        @memory = {}
        return unless directory

        FileUtils.mkdir_p(directory, mode: 0o700)
        @store = PStore.new(File.join(directory, "openings.pstore"))
      end

      def message(position) = open { |known| known[position] }

      def keep(positions, message_id)
        open { |known| positions.each { |position| known[position] = message_id } } if positions.any?
      end

      def drop(positions)
        open { |known| positions.each { |position| known.delete(position) } } if positions.any?
      end

      private

      def open
        @store ? @store.transaction { yield(@store[:messages] ||= {}) } : yield(@memory)
      end
    end
    private_constant :Openings
  end
end
