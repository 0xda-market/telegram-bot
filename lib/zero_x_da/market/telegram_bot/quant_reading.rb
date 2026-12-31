# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require "time"
require_relative "namespace"

module ZeroXDA::Market::TelegramBot
  # Trading Lab's document of the BTC paper experiment, as the chat needs it. It follows the rules of the
  # Mini App's screen (`read` in webapp/adapter/quant-board.js), so both say the same about one document.
  # A document it cannot read raises KeyError, TypeError, NoMethodError or ArgumentError.
  class QuantReading
    STEP = 300
    DAY = 86_400
    # This many windows lost in a row mean that the recording is silent.
    SILENT = 3
    VERDICTS = { "too few trades" => :early, "within luck" => :within, "above zero" => :above, "below zero" => :below }.freeze
    # Trading Lab names a reason in English with its digits replaced by N. No reason at all means that
    # the recorder left nothing about the window.
    REASONS = {
      link: /\A(relay disconnected|connection |handshake|closed by peer|protocol error|proxy refused)/,
      feed: /\A(incomplete spot|no index price|missing (or reordered|opening|closing)|late tick)/,
      format: /\A(unexpected frame|frame is not JSON|invalid index update|OKX rejected)/,
      late: /\A(late book|stale book|missed capture interval|late discovery)/,
      market: /\A(HTTP|transport|response is not JSON|invalid response|market |unexpected market|unconfirmed settlement)/
    }.freeze
    Result = Struct.new(:week, :net, :luck, :trades, :kind, keyword_init: true)

    # `missed` leaves out the windows of the present silence. `finished` is the last recorded week.
    attr_reader :first, :recorded, :missed, :lost_in_a_row, :silent_since, :reason, :start_balance, :week, :day, :weeks, :finished

    def initialize(board)
      windows = board.fetch("windows")
      @complete = board.fetch("complete") == true
      @recorded = windows.fetch("recorded")
      return unless recorded?

      @first = windows.fetch("first")
      @lost_in_a_row = windows.fetch("lost_in_a_row")
      @missed = windows.fetch("due") - @recorded - @lost_in_a_row
      @silent_since = Time.iso8601(windows.fetch("last")) + STEP
      @reason = reason_key(board.fetch("gaps").last&.fetch("reason"))
      @start_balance = Float(board.fetch("start_balance"))
      @week = board.fetch("week").fetch("number")
      due = Time.iso8601(@first) + (windows.fetch("due") - 1) * STEP
      @day = ((due - Time.iso8601(board.fetch("week").fetch("ends_at"))) / DAY).floor + 8
      @current = judge(board)
      @weeks = board.fetch("weeks").map { |row| result(row, VERDICTS.fetch(row.fetch("verdict"), :early)) }
      @finished = @weeks.last
    end

    def recorded? = @recorded.positive?

    # Until Trading Lab has scored everything the recorder finished, a gap or a figure means nothing.
    def complete? = @complete

    def silent? = complete? && @lost_in_a_row >= SILENT

    # The verdict of a finished week stands until the next trade, as it does on the card.
    def shown = complete? && @finished && @finished.trades == @current.trades ? @finished : @current

    private

    def result(summary, kind)
      Result.new(week: summary["number"], net: Float(summary.fetch("net_pnl")), luck: summary.fetch("luck"),
                 trades: summary.fetch("trades"), kind: kind)
    end

    def judge(board)
      main = board.fetch("models").fetch(board.fetch("main"))
      now = result(main, nil)
      now.kind = if now.trades < board.fetch("min_trades") then :early
                 elsif now.net > now.luck then :over
                 elsif now.net < -now.luck then :under
                 else :within
                 end
      now
    end

    def reason_key(reason)
      return :absent if reason.nil?

      REASONS.find { |_, pattern| pattern.match?(reason) }&.first || :other
    end
  end
end
