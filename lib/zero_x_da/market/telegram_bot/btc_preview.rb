# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require "json"
require "time"
require_relative "namespace"

module ZeroXDA::Market::TelegramBot
  # Opt-in companion to an existing private card. Only actual ticker samples form the line.
  module BtcPreview
    HTML = <<~'HTML'.freeze
      <style>button{font-size:13px}#read{font-size:14px}svg{display:block;width:100%}</style>
      <strong>BTC · USDT</strong>
      <div id="read"></div>
      <svg viewBox="0 0 300 108" width="300" height="108">
        <line id="entry" x1="8" x2="292" stroke="#3688ed" stroke-width="2"/>
        <line id="signal" x1="8" x2="292" stroke="#dd9024" stroke-width="2" stroke-dasharray="5 4"/>
        <polyline id="plot" fill="none" stroke="#15a58a" stroke-width="2.5"/>
        <circle id="entryDot" cx="8" r="4" fill="#3688ed"/>
        <rect id="signalBox" x="288" width="8" height="8" fill="#dd9024"/>
        <circle id="last" r="4" fill="#15a58a"/>
      </svg>
      <button id="a">● Вхід трейдера</button> <button id="b">■ Сигнал</button>
      <div id="detail"></div>
      <script>
      const W=window.TelegramWidget, el=id=>document.getElementById(id);
      let selected=0;
      function render(){
        const d=JSON.parse(W.chatData), p=d.p, end=p[p.length-1];
        const values=[+d.e,+d.s,...p.map(v=>+v[1])], lo=Math.min(...values), hi=Math.max(...values);
        const y=v=>hi===lo?54:98-88*(v-lo)/(hi-lo);
        const x=t=>end[0]===p[0][0]?150:16+268*(t-p[0][0])/(end[0]-p[0][0]);
        ['entry','signal'].forEach((id,i)=>{
          const line=el(id);
          line.setAttribute('y1',String(y(values[i])));
          line.setAttribute('y2',String(y(values[i])));
        });
        el('entryDot').setAttribute('cy',String(y(values[0])));
        el('signalBox').setAttribute('y',String(y(values[1])-4));
        el('plot').setAttribute('points',p.map(v=>x(v[0])+','+y(+v[1])).join(' '));
        el('last').setAttribute('cx',String(x(end[0])));
        el('last').setAttribute('cy',String(y(+end[1])));
        el('read').textContent=end[1]+' USDT · '+d.time+' UTC';
        el('detail').textContent=selected?'Сигнал ┄ '+d.s+' USDT':'Вхід трейдера ━ '+d.e+' USDT';
      }
      el('a').addEventListener('click',()=>{selected=0;render()});
      el('b').addEventListener('click',()=>{selected=1;render()});
      W.onEvent('chatDataChanged',render);render();
      </script>
    HTML

    def show_btc(message)
      chat = message.fetch("chat")
      from = message.fetch("from")
      return unless chat["type"] == "private" && chat["id"] == from["id"]

      id = chat.fetch("id")
      user = @market.authenticate_telegram(user: from, chat: chat)
      return unless broker?(user)

      owner = @lab.watch_owner_reference(user.fetch("id"))
      ref = @cards&.btc_reply_ref(id, message.dig("reply_to_message", "message_id"))
      return btc_hint(id) unless ref

      @cards.with_card_lock(id, ref) do
        card = @cards.find(chat_id: id, ref: ref)
        next btc_hint(id) unless card && card[:owner] == owner && !card[:replacing] && card[:live] != false &&
                                 %w[offered following].include?(card[:state])

        status = @lab.opening_status(owner: owner, id: ref)
        next btc_hint(id) unless status && status["instrument"] == "BTC-USDT-SWAP" && status["status"] == "open"

        update_btc(id, ref, card, status, start: true)
      end
    rescue TradingLabAPI::Error
      btc_hint(id)
    end

    private

    def btc_hint(id)
      @telegram.send_message(chat_id: id, text: "Надішліть /btc у відповідь на активну картку BTC-USDT-SWAP.")
    end

    def btc_value(raw)
      value = raw.to_s
      value if /\A\d{1,12}(?:\.\d{1,12})?\z/.match?(value) && value.to_f.positive?
    end

    def btc_sample(status)
      quote = status["quote"]
      return unless quote.is_a?(Hash) && quote["status"] == "fresh"

      price = btc_value(quote["last"])
      stamp = Time.iso8601((quote["exchange_updated_at"] || quote["fetched_at"]).to_s).utc
      [stamp.to_i, price] if price
    rescue ArgumentError
      nil
    end

    def update_btc(id, ref, card, status, start: false)
      previous = card[:btc_preview]
      return unless start || previous
      return unless status["instrument"] == "BTC-USDT-SWAP" && status["status"] == "open"

      entry = btc_value(status["open_price"])
      signal = btc_value(signal_price(status))
      sample = btc_sample(status)
      side = status["side"]
      return unless %w[long short].include?(side)

      points = previous ? previous.fetch(:points) : []
      return if sample && points.any? && sample.first <= points.last.first

      stamp = Time.at(sample.first).utc.strftime("%H:%M:%S") if sample
      caption = ["BTC · #{side.upcase}", "Вхід трейдера · #{entry || '—'}", "Ціна на момент сигналу · #{signal || '—'}",
                 sample ? "BTC · #{sample.last} USDT · #{stamp} UTC" : "Свіжої ціни BTC немає"]
      caption << "Рух позиції без плеча · #{percent(signed_move(status, sample.last))}" if entry && sample
      caption = caption.join("\n")
      unless entry && signal && sample
        return @telegram.send_message(chat_id: id, text: caption) if start
        return
      end

      points = (points + [sample]).last(18)
      data = JSON.generate(e: entry, s: signal, p: points, time: stamp)
      if previous
        widget = previous.fetch(:id)
        @telegram.update_btc_widget(id, widget, data, caption)
      else
        widget = @telegram.send_btc_widget(id, HTML, data, caption).fetch("message_id")
      end
      @cards.annotate(id, ref, btc_preview: { id: widget, points: points })
    rescue TelegramAPI::Error => error
      warn "BTC preview unavailable (#{error.status})"
      @cards.annotate(id, ref, btc_preview: nil) if previous && error.status == 400 && error.message.include?("message to edit not found")
      @telegram.send_message(chat_id: id, text: caption) if start && error.status == 400 && !previous
    end
  end
end
