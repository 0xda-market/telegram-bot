# frozen_string_literal: true
# © 2027 aiaiaiai · aiaiaiai.org

require_relative "copy"

module ZeroXDA
  module TradingGame
    # What the lab's news of a game says to the person who plays it. The lab gives the facts and the cause of every
    # result; here they become words.
    class News
      include Wording

      KINDS = %w[opened closed brake week finished].freeze
      # From what the trader did to what the copy paid.
      PARTS = %w[trader added price stake entry exit fees funding].freeze
      # A smaller move than this is none.
      FLAT = BigDecimal("0.0005")
      # The first loss above this share of the bank is not called small, and below that one it has no name.
      SMALL = BigDecimal("0.01")
      LEAST = BigDecimal("0.0001")
      # The next brake is worth a word this close to it.
      NEAR = BigDecimal("0.02")
      # A streak and the sum of one trader are told at these lengths and not every time.
      ROUND = [3, 5, 10, 20, 50, 100].freeze

      def initialize(copy)
        @copy = copy
      end

      # One message for one piece of news, or for several openings at once.
      def text(items)
        facts, kind = items.first.values_at("facts", "kind")
        raise ArgumentError, "unknown news" unless KINDS.include?(kind)

        lines = case kind
                when "opened" then opened(items.map { |item| item.fetch("facts") })
                when "closed" then closed(facts, items.first["position"].to_i)
                else send(kind, facts)
                end
        lines.compact.join("\n")
      end

      # The buttons under that message, or nil. The block turns a trader's code into the callback that shows him.
      def keyboard(items)
        facts, kind = items.first.values_at("facts", "kind")
        return if kind == "opened"

        trader = facts["trader"] || facts["traders"]&.first&.then { |best| best if number(best["result"]).positive? }
        row = [(button("trader", yield(trader["code"]), trader: nickname(trader)) if trader),
               kind == "finished" ? button("again", "g:o", style: "primary") : button("panel", "g:o")]
        { inline_keyboard: [row.compact] }
      end

      private

      def opened(all)
        return [say("opened.many", n: all.size), *all.map { |facts| row(facts) }] if all.size > 1

        facts = all.first
        position, trader, leverage = facts.values_at("position", "trader", "leverage")
        gap = facts["entry_gap"] && number(facts["entry_gap"])
        title = say("opened.#{position['side']}", coin: coin(position), stake: money(position["stake"]))
        ["#{title}#{", ×#{number(leverage).to_i}" if number(leverage) > 1}",
         [say("opened.after", trader: name(trader), price: @copy.price(position["entry_price"])),
          (say(gap.positive? ? "opened.worse" : "opened.better", gap: percent(gap.abs)) if gap && gap.abs >= FLAT),
          (say("opened.cut") if position["cut"])].compact.join(" ")]
      end

      def row(facts)
        position = facts.fetch("position")
        "#{DOTS[position['side']]} #{coin(position)} · #{money(position['stake'])} · #{name(facts['trader'])}"
      end

      def closed(facts, variant)
        position, outcome, bank = facts.values_at("position", "outcome", "bank")
        result = number(outcome["result"])
        mark = if outcome["liquidated"] then "🔥" elsif result.round(2).zero? then "➖" else result.positive? ? "✅" : "❌" end
        notes = notes(facts, result)
        ["#{mark} <b>#{coin(position)}: #{money(result, sign: true)}</b>", [why(facts, variant), share(facts)].compact.join(" "), "",
         *notes, ("" if notes.any?), say("closed.bank", **worth(bank)), breakdown(facts)]
      end

      def why(facts, variant)
        position, trader, outcome, leverage = facts.values_at("position", "trader", "outcome", "leverage")
        moved, parts = number(outcome["moved"]), outcome.fetch("parts")
        gap = ->(key) { percent(number(outcome[key]).abs) if outcome[key] }
        say("why.#{reason(outcome)}", variant: variant, bet: bet(position, moved), trader: name(trader), coin: coin(position), move: percent(moved.abs),
                                      leverage: number(leverage).to_i, stake: money(position["stake"]), entry_gap: gap.("entry_gap"), exit_gap: gap.("exit_gap"),
                                      trader_return: outcome["trader_return"] && percent(outcome["trader_return"], sign: true),
                                      fees: money(number(parts["fees"] || 0).abs), funding: money(number(parts["funding"] || 0).abs))
      end

      # The cause, the direction of the result and, where the two fared differently, how the trader did.
      def reason(outcome)
        cause = outcome.fetch("cause")
        return cause if cause == "stake"
        return "#{cause}_win" if number(outcome["result"]).positive?
        return "#{cause}_loss" unless %w[added entry exit].include?(cause)

        "#{cause}_loss_#{number(outcome['trader_return']).positive? ? 'won' : 'lost'}"
      end

      def bet(position, moved)
        way = if moved.abs < FLAT then "flat" else moved.positive? ? "up" : "down" end
        say("bet.#{position['side']}_#{way}", coin: coin(position), move: percent(moved.abs))
      end

      def share(facts)
        outcome, leverage = facts["outcome"], number(facts["leverage"]).to_i
        return if outcome["liquidated"]

        say(leverage > 1 ? "closed.levered" : "closed.plain", leverage: leverage, on_stake: percent(outcome["on_stake"], sign: true), stake: money(facts.dig("position", "stake")))
      end

      # What is worth a word next to the result itself, two things at most.
      def notes(facts, result)
        record, bank = facts.values_at("record", "bank")
        lost, streak, left = !result.positive?, record["in_a_row"], bank["next_brake"] && number(bank["next_brake"])
        [lesson(record, result, bank),
         (say("closed.high") if facts["new_high"]),
         (say("closed.cut") if lost && facts.dig("position", "cut")),
         (say("closed.#{lost ? 'losses' : 'wins'}", streak: @copy.count(lost ? "losses" : "wins", streak.abs)) if ROUND.include?(streak.abs)),
         (say("closed.near", left: percent(left)) if lost && left && left <= NEAR),
         regular(facts["trader"], record["trader"])].compact.first(2)
      end

      # One step from playing to knowing, each at the result it belongs to.
      def lesson(record, result, bank)
        closed, wins = record.values_at("closed", "wins")
        if result.positive?
          return say("closed.first_win") if wins == 1
        elsif closed - wins == 1
          share = result.abs / number(bank["start"])
          return say(share > SMALL ? "closed.first_big_loss" : "closed.first_loss", share: percent([share, LEAST].max))
        end
        { 5 => "five", 10 => "ten" }[closed]&.then { |name| say("closed.#{name}") }
      end

      def regular(trader, sum)
        return unless ROUND.include?(sum["closed"])

        say("closed.trader", trader: name(trader), bets: @copy.count("bets", sum["closed"]), wins: sum["wins"], result: money(sum["result"], sign: true))
      end

      def breakdown(facts)
        position, trader, outcome = facts.values_at("position", "trader", "outcome")
        prices = ->(key, from, to) { say("parts.#{key}", entry: @copy.price(from), exit: @copy.price(to)) if from && to }
        closed_at = Time.iso8601(position["entered_at"]) + position["held_seconds"]
        lines = ["<b>#{say('parts.title')}</b>", *parts(outcome).map { |part, amount| "#{say("parts.#{part}")}: #{money(amount, sign: true)}" },
                 (say("parts.funding_unknown") unless facts["funding_known"] || outcome["liquidated"]),
                 "#{say('parts.total')}: #{money(outcome['result'], sign: true)}",
                 prices.("ours", position["entry_price"], position["exit_price"]), prices.("theirs", trader["entry_price"], facts["trader_exit_price"]),
                 say("parts.held", duration: @copy.duration(position["held_seconds"]), at: @copy.moment(closed_at))]
        "<blockquote expandable>#{lines.compact.join("\n")}</blockquote>"
      end

      # In cents that add up to the result as it is shown.
      def parts(outcome)
        cents = outcome.fetch("parts").transform_values { |value| number(value).round(2) }
        heaviest, = cents.max_by { |_, value| value.abs }
        cents[heaviest] += number(outcome["result"]).round(2) - cents.values.sum
        cents.reject { |_, value| value.zero? }.sort_by { |part, _| PARTS.index(part) || PARTS.size }
      end

      def brake(facts)
        bank, was = facts.values_at("bank", "was")
        level = bank["brake"]
        key = if %w[pause stop].include?(level) then level
              elsif was == "pause" then ["resumed", level].compact.join("_")
              elsif level.nil? then "released"
              elsif was == "quarter" then "eased"
              else level
              end
        [say("brake.#{key}", drawdown: percent(bank["drawdown"]), peak: money(bank["peak"]), until: facts["until"] && @copy.moment(facts["until"]))]
      end

      def week(facts)
        change = number(facts["change"])
        [say("week.title", week: facts["week"], change: money(change, sign: true)), *bets(facts, "week.none"),
         (say(change.positive? ? "week.up" : "week.down") unless change.round(2).zero?), "", say("closed.bank", **worth(facts["bank"]))]
      end

      def finished(facts)
        bank, traders = facts.values_at("bank", "traders")
        earned, cost = traders.reject { |item| number(item["result"]).zero? }.partition { |item| number(item["result"]).positive? }
        named = ->(items) { items.first(3).map { |item| "#{name(item)} #{money(item['result'], sign: true)}" }.join(", ") }
        [say("finished.#{facts['by']}", result: money(bank["result"], sign: true)),
         say("finished.way", days: @copy.count("days", facts["days"]), start: money(bank["start"]), deepest: percent(facts["deepest"]), **worth(bank)), "",
         *bets(facts, "finished.none"), (say("finished.earned", traders: named.(earned)) if earned.any?), (say("finished.cost", traders: named.(cost.reverse)) if cost.any?),
         "", [say("finished.next"), (say("finished.follow") if earned.any?)].compact.join(" ")]
      end

      # The bets of a span of time, its best and its worst.
      def bets(facts, none)
        span = facts.fetch("span")
        return [say(none)] if span["closed"].zero?

        told = ->(key) { facts[key]&.then { |bet| say("total.#{key}", coin: coin(bet), result: money(bet["result"], sign: true), trader: name(bet["trader"])) } }
        ["#{say('panel.closed', closed: @copy.count('closed', span['closed']), wins: span['wins'], losses: span['closed'] - span['wins'], result: money(span['result'], sign: true))}.",
         told.("best"), told.("worst")]
      end
    end
  end
end
