# frozen_string_literal: true
# © 2027 aiaiaiai · aiaiaiai.org

require "bigdecimal"
require "cgi"
require "json"
require "time"

module ZeroXDA
  # How Trading Lab's paper game reads in a chat: its words in every language, what a piece of news says and the
  # screen of a game, in Telegram's HTML. It knows the lab's documents and no bot, so another one can take the
  # folder as it is. `locales/*.json` needs no Ruby either.
  module TradingGame
    # The words in one language, with its plural forms and its way to write numbers.
    class Copy
      CATALOGUES = Dir[File.join(__dir__, "locales", "*.json")].to_h { |path| [File.basename(path, ".json"), JSON.parse(File.read(path))] }.freeze
      DEFAULT = "en"

      attr_reader :language

      # `language_code` is what Telegram says of a person, such as "uk" or "en-GB".
      def initialize(language_code)
        language = language_code.to_s.downcase[/\A[a-z]+/]
        @language = CATALOGUES.key?(language) ? language : DEFAULT
        @catalogue = CATALOGUES.fetch(@language)
      end

      # `variant` picks one of several ways to say the same.
      def text(key, variant: 0, **values)
        entry = key.split(".").reduce(@catalogue) { |words, name| words.fetch(name) }
        entry = entry[variant % entry.size] if entry.is_a?(Array)
        entry.gsub(/%\{(\w+)\}/) { values.fetch(Regexp.last_match(1).to_sym).to_s }
      end

      def text?(key) = !key.split(".").reduce(@catalogue) { |words, name| words.is_a?(Hash) ? words[name] : nil }.nil?

      # "3 bets": the phrase with its number, in the plural form of the language.
      def count(key, number) = text("count.#{key}.#{form(number)}", n: decimal(number, 0))

      # Cents only where there are any: "20 $", "4,12 $".
      def money(value, sign: false)
        amount = BigDecimal(value.to_s).round(2)
        unit("money", amount, amount.frac.zero? ? 0 : 2, sign, exact: true)
      end

      # A ratio as a percentage, the finer the smaller it is: "32 %", "7,1 %", "0,04 %".
      def percent(ratio, sign: false)
        value = BigDecimal(ratio.to_s) * 100
        unit("percent", value, [[10, 0], [1, 1], [0, 2]].find { |least, _| value.abs >= least }.last, sign)
      end

      # Six digits tell any two prices of a coin apart, whether it costs a hundred thousand or a thousandth.
      def price(value)
        number = BigDecimal(value.to_s)
        places = [6 - number.exponent, 0].max
        cents = number.round(2) == number.round(places)
        text("number.money", amount: decimal(number, cents && !number.frac.zero? ? 2 : places, exact: cents && !number.frac.zero?))
      end

      # The two largest units: "5 h 12 min".
      def duration(seconds)
        minutes = seconds.to_i / 60
        return text("time.less") if minutes.zero?

        { "day" => minutes / 1440, "hour" => minutes / 60 % 24, "minute" => minutes % 60 }
          .drop_while { |_, amount| amount.zero? }.first(2).reject { |_, amount| amount.zero? }
          .map { |name, amount| text("time.#{name}", n: amount) }.join(" ")
      end

      # Telegram shows it in the reader's own time zone. The words inside are for an app that is too old for that.
      def moment(time)
        time = time.is_a?(Time) ? time.utc : Time.iso8601(time).utc
        %(<tg-time unix="#{time.to_i}" format="dt">#{time.strftime(text('time.moment'))}</tg-time>)
      end

      private

      def unit(name, value, places, sign, exact: false)
        value = BigDecimal(value.round(places))
        mark = if value.negative? then "−" elsif sign && value.positive? then "+" end
        "#{mark}#{text("number.#{name}", amount: decimal(value.abs, places, exact: exact))}"
      end

      # At most `places` digits after the point, or exactly as many.
      def decimal(value, places, exact: false)
        whole, rest = BigDecimal(value.round(places)).to_s("F").split(".")
        rest = exact ? rest.ljust(places, "0")[0, places] : rest.sub(/0+\z/, "")
        whole = whole.gsub(/(\d)(?=(\d{3})+\z)/) { "#{Regexp.last_match(1)}#{text('number.thousands')}" }
        rest.empty? ? whole : "#{whole}#{text('number.decimal')}#{rest}"
      end

      # The plural category of a whole number, as in CLDR.
      def form(number)
        return number == 1 ? "one" : "other" if @language == "en"
        return "many" if (11..14).cover?(number % 100)

        { 1 => "one", 2 => "few", 3 => "few", 4 => "few" }.fetch(number % 10, "many")
      end
    end

    # What a message and the screen have in common, over a Copy in `@copy`.
    module Wording
      DOTS = { "long" => "🟢", "short" => "🔴" }.freeze

      private

      def coin(position) = CGI.escapeHTML(position.fetch("instrument").split("-").first)

      def name(trader) = CGI.escapeHTML(nickname(trader))

      # OKX does not name everyone; a code has at least its first letters.
      def nickname(trader) = [trader["name"].to_s.strip, trader["code"][0, 6]].find { |words| !words.empty? }

      def button(name, callback, style: nil, **values) = { text: say("button.#{name}", **values), callback_data: callback, style: style }.compact

      # What the bank is worth and how far that is from its start. Without every price it is a guess.
      def worth(bank)
        { equity: "#{'≈ ' unless bank['priced']}#{money(bank['equity'])}", change: percent(number(bank["result"]) / number(bank["start"]), sign: true) }
      end

      def number(value) = BigDecimal(value.to_s)
      def say(...) = @copy.text(...)
      def money(...) = @copy.money(...)
      def percent(...) = @copy.percent(...)
    end
  end
end
