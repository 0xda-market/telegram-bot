# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require "cgi"
require "fileutils"
require "monitor"
require "net/http"
require "securerandom"
require "openssl"
require "pstore"
require_relative "namespace"
require_relative "quant_messages"
require_relative "telegram_api"
require_relative "trading_lab_api"

module ZeroXDA::Market::TelegramBot
  # Writes to an administrator who asked for it in the Mini App when the BTC paper experiment changes:
  # its recording went silent, it is back, or a week is recorded. Every five minutes it reads the document
  # that the screen shows. It sends nothing else, and no message twice.
  #
  # The bot keeps what each person knows by their Telegram ID, which is also the ID of the private chat:
  #
  #   first   the experiment's first window; another one means another experiment
  #   week    the last recorded week they know of
  #   silent  the windows recorded and missed before the silence they know of, or nil
  #
  # This survives restarts when a directory is given; otherwise it lives in memory.
  class QuantAlerts
    INTERVAL = 300
    # Telegram never got such a request. After any other failure without an answer it may have.
    UNSENT = [Net::OpenTimeout, Errno::ECONNREFUSED, Errno::EHOSTUNREACH, Errno::ENETUNREACH].freeze

    def initialize(trading_lab_api:, market_api:, telegram_api:, web_app_url:, directory: nil, clock: -> { Time.now })
      @lab = trading_lab_api
      @market = market_api
      @telegram = telegram_api
      @web_app_url = web_app_url
      @clock = clock
      @lock = Mutex.new
      @recipients = {}
      @memory = {}
      return unless directory

      FileUtils.mkdir_p(directory, mode: 0o700)
      @store = PStore.new(File.join(directory, "alerts.pstore"))
      @store.ultra_safe = true
    end

    def start(interval: INTERVAL)
      Thread.new do
        loop do
          sleep interval
          tick
        rescue StandardError => error
          warn "BTC experiment alerts failed (#{error.class})"
        end
      end
      self
    end

    def enabled?(id) = people { |known| known.key?(Integer(id)) }

    # What the person sees on the screen now is no news. When Trading Lab cannot be read, the next pass
    # takes this starting point.
    def choose(id, enabled)
      id = Integer(id)
      recipient(id).synchronize do
        if enabled
          reading = current
          baseline = reading ? starting_point(reading) : {}
          people { |known| known[id] ||= baseline.merge(subscription: SecureRandom.uuid) }
        else
          people { |known| known.delete(id) }
        end
      end
      enabled
    end

    def tick
      known = people(&:dup)
      return if known.empty? || !(reading = current)

      admins = nil
      known.each do |id, person|
        unless person[:first] == reading.first
          learn(id, person, starting_point(reading))
          next
        end

        news(reading, person).each do |kind, lesson, summary|
          admins ||= active_admins
          break unless (admin = admins[id])

          locale = QuantMessages.locale_of(admin.dig("attributes", "language_code"))
          text, markup = compose(kind, reading, person, locale, summary)
          # Serialize only this recipient with opt-out. A new subscription has its own baseline.
          person = recipient(id).synchronize do
            next unless people { |live| live[id] == person }
            next unless tell(id, text, markup)

            learn(id, person, lesson)
          end
          break unless person
        end
      rescue StandardError => error
        warn "BTC experiment alert failed (#{error.class})"
      end
    end

    private

    # Trading Lab's document, or nil while it proves nothing.
    def current
      board = @lab.quant_board
      return unless board.fetch("scan_fresh", false) == true

      reading = QuantReading.new(board)
      reading if reading.recorded? && reading.complete?
    rescue TradingLabAPI::Error, KeyError, TypeError, NoMethodError, ArgumentError => error
      warn "BTC experiment document failed (#{error.class})"
      nil
    end

    def starting_point(reading)
      { first: reading.first, week: reading.finished&.week.to_i, silent: (silence(reading) if reading.silent?) }
    end

    def silence(reading) = { recorded: reading.recorded, missed: reading.missed }

    # What the person does not know yet, and what they know once they are told.
    def news(reading, person)
      told = person[:silent]
      # As many windows are recorded again as it takes to call a silence, so an unsteady link does not chatter.
      back = told && !reading.silent? && reading.recorded - told[:recorded] >= QuantReading::SILENT
      events = []
      events << [:silent, { silent: silence(reading) }] if reading.silent? && !told
      events << [:resumed, { silent: nil }] if back
      reading.weeks.each do |summary|
        events << [:week, { week: summary.week }, summary] if summary.week > person[:week]
      end
      events
    end

    def compose(kind, reading, person, locale, summary)
      case kind
      when :silent then QuantMessages.silent(reading, locale, now: @clock.call)
      when :resumed then QuantMessages.resumed(reading.missed - person[:silent][:missed], locale)
      when :week
        [QuantMessages.week(reading, locale, last: summary), { inline_keyboard: [[QuantMessages.button(@web_app_url, locale, :open)]] }]
      end
    end

    # True once the person was told, as far as the bot can know.
    def tell(id, text, markup)
      send_message(id, text, markup)
      true
    rescue TelegramAPI::Error => error
      warn "BTC experiment message failed (#{error.class}, #{error.status || 'no answer'})"
      # Telegram asks to wait with 429 and has its own trouble with 5xx. A closed chat stays closed.
      later = error.status ? error.status == 429 || error.status >= 500 : UNSENT.any? { |kind| error.cause.is_a?(kind) }
      !later
    rescue OpenSSL::SSL::SSLError => error
      warn "BTC experiment message failed (#{error.class})"
      # A handshake fails before the message leaves. Later on only the answer is missing.
      !error.message.start_with?("SSL_connect")
    end

    def send_message(id, text, markup)
      @telegram.send_message(chat_id: id, text: text, reply_markup: markup, parse_mode: "HTML")
    rescue TelegramAPI::Error => error
      raise unless error.message.include?("can't parse entities")

      # The words are complete without the markup.
      warn "Telegram refused the markup of a BTC experiment message"
      @telegram.send_message(chat_id: id, text: CGI.unescapeHTML(text.gsub(/<[^>]+>/, "")), reply_markup: markup)
    end

    def active_admins
      @market.active_users.select { |user| user.dig("attributes", "role") == "admin" && user.dig("attributes", "status") == "active" }
             .to_h { |user| [user.dig("attributes", "telegram_user_id").to_i, user] }
    end

    # A choice taken back in the meantime stays taken back.
    def learn(id, person, lesson)
      people { |known| known[id] = person.merge(lesson) if known[id] == person }
    end

    def recipient(id)
      @lock.synchronize { @recipients[id] ||= Monitor.new }
    end

    def people
      @lock.synchronize { @store ? @store.transaction { yield(@store[:people] ||= {}) } : yield(@memory) }
    end
  end
end
