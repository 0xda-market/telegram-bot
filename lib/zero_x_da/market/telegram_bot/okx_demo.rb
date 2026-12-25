# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require "time"
require "socket"
require "timeout"
require "json"
require "digest"
require_relative "namespace"
require_relative "amount_picker"

module ZeroXDA::Market::TelegramBot
  module OkxDemo
    class Failure < StandardError; end
    module_function

    def configured?
      ENV["DEPLOY_ENV"] == "production" && !ENV["OKX_DEMO_SOCKET"].to_s.empty?
    end

    def pilot_chat
      return unless configured?

      socket = ENV.fetch("OKX_DEMO_SOCKET")
      return unless File.socket?(socket)

      chat = File.binread("#{socket}.chat", 20)
      return unless chat&.match?(/\A[1-9]\d{0,17}\z/)
      return if ENV.key?("OKX_DEMO_CHAT") && ENV["OKX_DEMO_CHAT"] != chat

      # A killed worker leaves both files behind; only a live one accepts the connection.
      UNIXSocket.open(socket).close
      chat
    rescue SystemCallError, IOError
      nil
    end

    def enabled?
      !pilot_chat.nil?
    end

    def allowed?(id)
      !id.nil? && id.to_s == pilot_chat
    end

    def rpc(action, **payload)
      Timeout.timeout(15) do
        UNIXSocket.open(ENV.fetch("OKX_DEMO_SOCKET")) do |io|
          io.puts(JSON.generate(payload.merge(action: action)))
          result = JSON.parse(io.gets.to_s)
          raise Failure, result["error"] if result["error"]

          result.fetch("data")
        end
      end
    rescue SystemCallError, IOError, Timeout::Error, JSON::ParserError, KeyError
      raise Failure, "unavailable"
    end

    def login(chat, subject)
      return unless allowed?(chat)

      rpc("login", chat: chat, subject: Digest::SHA256.hexdigest("ais.market.v1/#{subject}"))
    rescue Failure
      warn "OKX demo pairing unavailable"
    end

    def button(text, action)
      { text: text, callback_data: "od:#{action}" }
    end

    # The opening card's keyboard. Sending and refreshing both build it here, so an edit keeps the row.
    def opening_keyboard(keyboard, chat_id, ref)
      return keyboard unless allowed?(chat_id)

      { inline_keyboard: keyboard.fetch(:inline_keyboard) + [[button("Увійти · OKX DEMO", "choose:#{ref}")]] }
    end

    def card(p)
      rows = ["OKX DEMO · #{p['symbol']} #{p['side']} · #{p['state']}",
              "Трейдер #{p['trader']} · #{p['lead_price']} · #{Time.at(p['opened'].to_i / 1000).utc}",
              "Маржа до #{p['margin']} USDT · 1× · #{p['size']} контр. · #{p['notional']} USDT",
              "Ліміт #{p['price']} · стоп #{p['stop']}"]
      if p["state"] == "preview"
        delta = (p["price"].to_f / p["lead_price"].to_f - 1) * 100
        rows << "Котирування #{Time.at(p['ts'].to_i / 1000).utc} · #{delta.round(3)}% від входу"
        rows << "Затримка #{Time.now.to_i - p['opened'].to_i / 1000} с · доступно #{p['free']} USDT"
        rows << "Оцінка втрати зі зборами й ковзанням #{p['loss']} USDT. Може бути більше."
        rows << "Автовихід після повного закриття трейдером. Підтвердити до #{Time.at(p['expires'] / 1000).utc}."
      else
        rows << "Виконано #{p['filled'] || '…'} за #{p['average'] || '…'} · залишок #{p['remaining'] || '…'}"
        rows << "Захист стопом #{p['protected'] ? 'підтверджено' : 'не підтверджено'}" unless p["state"] == "flat"
        rows << "Вихід #{p['exit_price']}" if p["exit_price"]
        rows << "Причина · #{p['reason']}" if p["reason"]
        rows << "Виконання потребує перевірки на OKX" if p["state"] == "blocked"
        rows << "Комісії #{p['fees'] || 0} · funding #{p['funding'] || 0} · нетто #{p['net']} USDT" if p["net"]
      end
      rows.join("\n")
    end

    def poll(telegram)
      Thread.new do
        loop do
          begin
            pilot = pilot_chat
            next unless pilot

            chat = Integer(pilot)
            p = rpc("events", chat: chat)
            next if p.empty?

            target = { chat_id: chat, message_id: p.fetch("message") }
            flat = p["state"] == "flat"
            keys = flat ? [] : [[button("Закрити зараз", "exit:#{p['id']}")]]
            telegram.edit_message_text(**target, text: card(p), reply_markup: { inline_keyboard: keys })
            begin
              if flat
                telegram.unpin_chat_message(**target)
              elsif p["filled"].to_f.positive?
                telegram.pin_chat_message(**target)
              end
            rescue TelegramAPI::Error
              warn "OKX demo pin unavailable"
            end
            rpc("ack", chat: chat, id: p["id"], revision: p["revision"])
          rescue StandardError => e
            warn "OKX demo delivery unavailable (#{e.class})"
          ensure
            sleep 3
          end
        end
      end
    end

    module Commands
      def demo_amount_picker
        AmountPicker.new(route: "od", presets: %w[5 10 20], minimum: 500, maximum: 2000,
                         secret: ENV.fetch("TELEGRAM_BOT_TOKEN"))
      end

      def handle(update)
        cb = update["callback_query"]
        msg = cb ? cb["message"] : update["message"]
        data = cb ? cb["data"].to_s : msg&.fetch("text", "").to_s
        amount_reply = !cb && !data.start_with?("/") && msg &&
                       msg.dig("reply_to_message", "from", "is_bot") == true &&
                       msg.dig("reply_to_message", "text").to_s.include?("[od:")
        return super unless cb ? data.start_with?("od:") : (amount_reply || %w[/okx /okx_status].include?(data))

        sender = cb || msg
        chat = msg&.dig("chat", "id")
        return unless OkxDemo.allowed?(chat) && msg.dig("chat", "type") == "private" && chat == sender.dig("from", "id")

        answer_callback(cb) if cb
        user = cb ? authenticate_callback_user(cb) : authenticate_user(msg)
        return unless user.dig("attributes", "status") == "active"

        custom_ref = demo_amount_picker.reply_reference(msg) if amount_reply
        if amount_reply && !custom_ref
          return send_message(chat, "OKX DEMO · запит суми застарів. Відкрийте вибір знову.")
        end

        owner = @demo_lab.watch_owner_reference(user.fetch("id"))
        args = { owner: owner, chat: chat }
        if data == "/okx_status"
          rows = OkxDemo.rpc("history", owner: owner)
          return send_message(chat, "OKX DEMO · немає угод") if rows.empty?

          last = rows.first
          keys = last["state"] == "flat" ? [] : [[OkxDemo.button("Закрити зараз", "exit:#{last['id']}")]]
          return send_message(chat, OkxDemo.card(last), reply_markup: { inline_keyboard: keys })
        end
        _, action, key, margin = data.split(":")
        action, key, margin = "preview", custom_ref, data if custom_ref
        case action
        when nil
          link = OkxDemo.rpc("connect", **args)
          if link["url"]
            return send_message(chat, "Після входу повернися до /okx",
                                reply_markup: { inline_keyboard: [[{ text: "OKX OAuth", url: link["url"] }]] })
          end
          send_message(chat, "Під’єднати OKX …#{link['suffix']} до aiaiaiai для демо?",
                       reply_markup: { inline_keyboard: [[OkxDemo.button("Прив’язати", "bind:#{link['id']}")]] })
        when "bind"
          OkxDemo.rpc("bind", id: key, **args)
          send_message(chat, "OKX DEMO під’єднано.")
        when "choose"
          return unless AmountPicker::REFERENCE.match?(key.to_s)
          markup = demo_amount_picker.keyboard(ref: key, other: "Інша сума", cancel: "Скасувати")
          send_message(chat, "OKX DEMO · оберіть маржу (5–20 USDT, 1×)", reply_markup: markup)
        when "amount"
          return unless AmountPicker::REFERENCE.match?(key.to_s)
          prompt = demo_amount_picker.request(ref: key, actor: chat, text: "OKX DEMO · введіть суму від 5 до 20 USDT (до двох знаків після коми).", placeholder: "7.50")
          send_message(chat, prompt.fetch(:text), reply_markup: prompt.fetch(:reply_markup))
        when "cancel_amount"
          replace_callback_message(cb, "OKX DEMO · вибір суми скасовано.", reply_markup: { inline_keyboard: [] })
        when "preview"
          return unless AmountPicker::REFERENCE.match?(key.to_s)
          margin = demo_amount_picker.normalize(margin)
          unless margin
            return send_message(chat, "OKX DEMO · сума має бути в межах 5–20 USDT.",
                                reply_markup: demo_amount_picker.keyboard(ref: key, other: "Інша сума", cancel: "Скасувати"))
          end

          row = @demo_lab.opening_status(owner: owner, id: key)
          raise Failure, "missing" unless row && %w[open opened active].include?(row["status"])

          event = Array(row["timeline"]).find { |e| e["kind"] == "opened" }
          signal = row.slice("unique_code", "sub_position_id", "instrument", "side")
          raise Failure, "missing" unless event && event["at"] && event["observed_at"]

          signal["opened"] = (Time.iso8601(event["at"]).to_r * 1000).to_i.to_s
          signal["observed_at"] = event["observed_at"]
          p = OkxDemo.rpc("preview", **args, margin: margin, signal: signal)
          keys = [OkxDemo.button("Підтвердити демовхід", "approve:#{p['id']}"),
                  OkxDemo.button("Назад", "revise:#{p['id']}:#{key}"),
                  OkxDemo.button("Скасувати", "dismiss:#{p['id']}")]
          send_message(chat, OkxDemo.card(p), reply_markup: { inline_keyboard: [keys] })
        when "revise"
          return unless AmountPicker::REFERENCE.match?(margin.to_s)

          OkxDemo.rpc("dismiss", **args, id: key, message: msg.fetch("message_id"))
          markup = demo_amount_picker.keyboard(ref: margin, other: "Інша сума", cancel: "Скасувати")
          replace_callback_message(cb, "OKX DEMO · оберіть маржу (5–20 USDT, 1×)", reply_markup: markup)
        when "approve", "dismiss", "exit"
          OkxDemo.rpc(action, **args, id: key, message: msg.fetch("message_id"))
          send_message(chat, "Демовхід скасовано.") if action == "dismiss"
        end
      rescue Failure => e
        return dispatch_command("/login", msg, nil) if e.message == "login" && !cb && @aiaiaiai_login

        hint = { "login" => "/login", "connect" => "/okx" }.fetch(e.message, e.message)
        send_message(chat, "OKX DEMO · #{hint}")
      end
    end
  end
end

module ZeroXDA::Market::TelegramBot
  class OkxCallback
    def initialize(app)
      @app = app
    end

    def call(env)
      return @app.call(env) unless env["PATH_INFO"] == "/okx/callback"

      headers = { "content-type" => "text/plain; charset=utf-8", "cache-control" => "no-store",
                  "referrer-policy" => "no-referrer" }
      return [404, headers, ["Unavailable"]] unless OkxDemo.enabled? && env["REQUEST_METHOD"] == "GET"

      params = Rack::Request.new(env).GET
      OkxDemo.rpc("callback", code: params.fetch("code"), state: params.fetch("state"))
      [200, headers, ["Return to Telegram and use /okx to confirm."]]
    rescue KeyError, OkxDemo::Failure
      [400, headers, ["Authorization expired or unavailable."]]
    end
  end
end
