# frozen_string_literal: true
# © 2027 aiaiaiai · aiaiaiai.org

require_relative "copy"

module ZeroXDA
  module TradingGame
    # The screen of a game: what to start it with, how it stands, and its buttons. Every button carries all it needs
    # in its callback, so a screen of any age works and nothing has to be remembered.
    class Panel
      include Wording

      # `cash` in whole dollars, `leverage` as a number, `stake` as the lab's share of the bank ("0.02").
      Choice = Data.define(:cash, :leverage, :stake)
      # The rules of the bank Trading Lab measures itself, so a person's result compares with it.
      DEFAULT = Choice.new(1_000, 3, "0.02")
      CASH = [300, 1_000, 5_000].freeze
      OPEN = 10
      TRADERS = 5
      REASONS = 3

      # g:p shows the screen, g:o sends it as a new message, g:x asks whether to end the game and g:y ends it;
      # g:c and g:s choose and start: g:s:1000:3:0.02.
      CALLBACK = /\Ag:(?:([poxy])|([cs]):(\d{1,7}):(\d):(0\.\d{1,2}))\z/

      # The action of a pressed button, and the choice it carries or nil.
      def self.press(data)
        match = CALLBACK.match(data) or return
        match[1] ? [match[1], nil] : [match[2], Choice.new(Integer(match[3], 10), Integer(match[4], 10), match[5])]
      end

      # `document` is what the lab answers about the person's game.
      def initialize(copy, document, now: Time.now)
        @copy, @game, @choices, @now = copy, document["game"], document.fetch("choices"), now
      end

      def running? = !@game.nil? && @game["ended_at"].nil?

      # Running, and nobody has asked to end it yet.
      def stoppable? = running? && !@game["stopping"]

      # What is chosen before anything is pressed: the rules of the last game, if there was one.
      def choice
        return DEFAULT unless @game

        cash, leverage, stake = @game.fetch("rules").values_at("cash", "leverage", "stake")
        Choice.new(number(cash).to_i, number(leverage).to_i, stake)
      end

      # Without a `choice` it is the one above.
      def text(choice = nil)
        (running? ? standing : offer(offered(choice))).compact.join("\n")
      end

      def keyboard(choice = nil)
        { inline_keyboard: running? ? [[button("refresh", "g:p"), (button("stop", "g:x") if stoppable?)].compact] : choosing(offered(choice)) }
      end

      def confirm_text
        open = @game.dig("bank", "open")
        open.zero? ? say("panel.confirm_empty") : say("panel.confirm", open: @copy.count("open", open))
      end

      def confirm_keyboard = { inline_keyboard: [[button("yes", "g:y", style: "danger"), button("no", "g:p")]] }

      private

      # An old button may carry rules the lab has no more.
      def offered(choice)
        [choice, self.choice].compact.find { |one| @choices.fetch("leverage").include?(one.leverage) && @choices.fetch("stake").key?(one.stake) } || DEFAULT
      end

      def offer(choice)
        brakes = @choices.fetch("brakes").to_h { |name, fall| [name.to_sym, percent(fall)] }
        share = number(choice.stake)
        [say("panel.title"), "", (last if @game), say("panel.about"), "",
         say("panel.chosen", cash: money(choice.cash), share: percent(share), stake: money(choice.cash * share), leverage: choice.leverage),
         choice.leverage == 1 ? say("panel.plain") : say("panel.levered", leverage: choice.leverage, edge: percent(number(1) / choice.leverage)), "",
         say("panel.brakes", **brakes), "",
         playable?(choice) ? say("panel.other") : say("panel.range", least: money(least(choice)), most: money(@choices.fetch("most_cash")))]
      end

      def last
        days = ((Time.iso8601(@game["ended_at"]) - Time.iso8601(@game["started_at"])) / 86_400).ceil
        "#{say('panel.last', result: money(@game.dig('bank', 'result'), sign: true), days: @copy.count('days', days))}\n"
      end

      def choosing(choice)
        cash = CASH.include?(choice.cash) ? CASH : [*CASH, choice.cash].sort
        pick = ->(label, **change) { { text: "#{'✓ ' if choice.with(**change) == choice}#{label}", callback_data: data("c", choice.with(**change)) } }
        [cash.map { |amount| pick.(money(amount), cash: amount) },
         @choices.fetch("stake").keys.map { |stake| pick.(percent(stake), stake: stake) },
         @choices.fetch("leverage").map { |leverage| pick.("×#{leverage}", leverage: leverage) },
         *([[button("start", data("s", choice), style: "primary")]] if playable?(choice))]
      end

      def playable?(choice) = choice.cash.between?(least(choice), @choices.fetch("most_cash"))
      def least(choice) = @choices.fetch("stake").fetch(choice.stake).fetch("least_cash")

      def standing
        bank, rules = @game.values_at("bank", "rules")
        day = ((@now - Time.iso8601(@game["started_at"])) / 86_400).floor + 1
        [say("panel.day", day: day), "", *money_lines(bank), *results, *open_bets, *traders, *skipped(rules), "",
         say("panel.rules", share: percent(rules["stake"]), leverage: number(rules["leverage"]).to_i)]
      end

      def money_lines(bank)
        level = @game["stopping"] ? nil : bank["brake"]
        [say("panel.bank", **worth(bank)),
         (say("panel.peak", peak: money([number(bank["peak"]), number(bank["equity"])].max), left: percent(bank["next_brake"])) if bank["next_brake"]),
         (say("panel.brake.#{level}", until: @game["paused_until"] && @copy.moment(@game["paused_until"])) if level),
         (say("panel.stopping") if @game["stopping"])]
      end

      def results
        record = @game.fetch("record")
        return (["", say("panel.waiting")] if @game["open"].empty? && !@game["stopping"]) if record["closed"].zero?

        win, loss = record.values_at("average_win", "average_loss")
        ["", say("panel.closed", closed: @copy.count("closed", record["closed"]), wins: record["wins"], losses: record["closed"] - record["wins"], result: money(record["result"], sign: true)),
         (say("panel.average", win: money(win, sign: true), loss: money(loss, sign: true)) if win && loss)]
      end

      def open_bets
        listed("panel.open", @game.fetch("open"), OPEN) do |item|
          position, result = item.values_at("position", "result")
          ["#{DOTS[position['side']]} #{coin(position)}", money(position["stake"]), (money(result, sign: true) if result), name(item["trader"])].compact.join(" · ")
        end
      end

      def traders
        listed("panel.traders", @game.fetch("traders"), TRADERS) do |item|
          "#{name(item)}: #{money(item['result'], sign: true)} · #{@copy.count('bets', item['closed'])}"
        end
      end

      # The most frequent reasons by name, all the rest together.
      def skipped(rules)
        counts = @game.fetch("skipped")
        named = counts.except("other").select { |reason, _| @copy.text?("skip.#{reason}") }.sort_by { |reason, count| [-count, reason] }.first(REASONS)
        rest = counts.values.sum - named.sum(&:last)
        listed("panel.skipped", rest.zero? ? named : [*named, ["other", rest]], REASONS + 1) do |reason, count|
          "#{say("skip.#{reason}", most: number(rules['max_trader_leverage']).to_i)}: #{count}"
        end
      end

      def listed(title, items, most)
        return [] if items.empty?

        ["", say(title), *items.first(most).map { |item| yield item }, (say("panel.more", n: items.size - most) if items.size > most)]
      end

      def data(action, choice) = ["g", action, *choice.to_h.values].join(":")
    end
  end
end
