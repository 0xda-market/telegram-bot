// © 2026 aiaiaiai · aiaiaiai.org
const COPY = {
  uk: {
    title: "Сигнали й мої плани", history: "Останні закриті плани · до 20",
    refresh: "Оновити", empty: "Немає сигналів чи прийнятих планів.", loading: "Завантаження…",
    error: "Дані недоступні. Оновіть список.", unknown: "Не вдалося оцінити",
    estimate: "Оцінка в USDT за ціною виходу на момент спостереження. Враховано комісії та прослизання. Без фандингу, стопів, ліквідації та зміни розміру.",
    fees: "Комісії", slip: "Прослизання", net: "Оцінка після витрат", accepted: "План прийнято",
    open: "Відкрита", closed: "Закрита", close_pending: "Перевіряємо закриття", close_unconfirmed: "Закриття не підтверджено",
    trader: "Вхід трейдера", signal: "Ціна сигналу", price: "Котирування OKX", plan: "Паперовий вхід",
    margin: "Маржа", stop: "Плановий стоп", risk: "Плановий збиток", chart: "Ціна за час перегляду · до 30 спостережень",
    accept: "Увійти в симуляції", cancel: "Скасувати план", confirm: "Підтвердити", back: "Назад",
    enter: "Lab перевірить актуальну ціну й бюджет. Сигнал додасться до спостереження навіть у разі відмови в плані.",
    leave: "Звільнити резерв і припинити стеження за позицією без фіксації результату? Повторний вхід буде недоступний.",
    uncertain: "Дію не підтверджено. Оновіть дані перед повторною спробою.",
    blocked: "План не прийнято через обмеження ризику.", late: "Ціна вже змінилася надто сильно.",
    no_price: "Немає ціни для входу.", no_budget: "Спочатку встановіть паперовий бюджет.",
    unavailable: "Позиція вже недоступна.", limit: "Досягнуто ліміту позицій.", check: "Перевірте оновлений стан плану."
  },
  en: {
    title: "Signals and my plans", history: "Recent closed plans · up to 20",
    refresh: "Refresh", empty: "No signals or accepted plans.", loading: "Loading…",
    error: "Data unavailable. Refresh the list.", unknown: "Not measured",
    estimate: "Estimated USDT at observed exit. Includes fees and slippage. Excludes funding, stops, liquidation and resizing.",
    fees: "Fees", slip: "Slippage", net: "Estimated net", accepted: "Plan accepted",
    open: "Open", closed: "Closed", close_pending: "Checking close", close_unconfirmed: "Close unconfirmed",
    trader: "Trader entry", signal: "Signal price", price: "OKX quote", plan: "Paper entry",
    margin: "Margin", stop: "Planned stop", risk: "Planned loss", chart: "Price while viewing · up to 30 observations",
    accept: "Enter simulation", cancel: "Cancel plan", confirm: "Confirm", back: "Back",
    enter: "Lab checks the current price and budget. The position will be watched even if the plan is declined.",
    leave: "Release reserved margin and stop watching without booking a result? You cannot re-enter this signal.",
    uncertain: "Action not confirmed. Refresh before retrying.", blocked: "Risk limits prevented acceptance.",
    late: "Price moved too far.", no_price: "No entry price.", no_budget: "Set a paper budget first.",
    unavailable: "Position unavailable.", limit: "Position watch limit reached.", check: "Check the updated plan status."
  }
};

function time(value) {
  return value && Number.isFinite(Date.parse(value)) ? new Date(value).toISOString().slice(0, 19).replace("T", " ") + " UTC" : "—";
}

function chart(document, points, label) {
  const canvas = document.createElement("canvas");
  canvas.width = 480;
  canvas.height = 120;
  canvas.setAttribute("aria-label", label);
  canvas.setAttribute("role", "img");
  const ctx = canvas.getContext("2d");
  if (!ctx) return null;
  const values = points.map(p => p.price);
  const high = Math.max(...values), low = Math.min(...values);
  const duration = points.at(-1).at - points[0].at;
  ctx.strokeStyle = "#3285cf";
  ctx.lineWidth = 3;
  ctx.beginPath();
  for (const { at, price } of points) {
    const x = 4 + 472 * (at - points[0].at) / duration;
    const y = high === low ? 60 : 6 + 108 * (high - price) / (high - low);
    ctx.lineTo(x, y);
  }
  ctx.stroke();
  return canvas;
}

export function mountSignals({ document, transport, locale, onChange, timers = globalThis }) {
  const t = /^uk/i.test(locale) ? COPY.uk : COPY.en;
  const node = (tag, text, cls) => {
    const el = document.createElement(tag);
    if (text !== undefined) el.textContent = text;
    if (cls) el.className = cls;
    return el;
  };
  function button(label, click) {
    const el = node("button", label, "trading-copy-action");
    el.type = "button";
    el.addEventListener("click", click);
    return el;
  }
  const root = node("details", undefined, "trading-trades paper-signals");
  const state = node("p");
  state.setAttribute("role", "status");
  const list = node("div", undefined, "trading-leader-list");
  const refresh = button(t.refresh, () => load());
  root.append(node("summary", t.title), refresh, state, list);
  let current = null, timer, writing = false, loading = false;

  function stop() {
    if (current) current.box.open = false;
    current = null;
    timers.clearInterval(timer);
  }

  async function change(session, action) {
    if (writing || session !== current || loading) return;
    writing = true;
    refresh.disabled = true;
    stop();
    state.textContent = t.loading;
    let message = t.uncertain;
    try {
      const result = await transport.changePaperSignal(session.id, action);
      if (action === "accept" && result.accepted === false) {
        message = ["no_budget", "no_price", "late", "blocked"].includes(result.verdict) ? t[result.verdict] : t.blocked;
      } else if (action === "accept" ? result.accepted === true : result.cancelled === true) message = t.check;
    } catch (error) {
      if (["opening_not_found", "position_unavailable"].includes(error.code)) message = t.unavailable;
      if (error.code === "position_watch_limit") message = t.limit;
    } finally {
      writing = false;
      void load(message);
      onChange();
    }
  }

  function controls(session, action) {
    const box = node("div");
    const start = button(t[action], () => {
      session.confirming = true;
      box.replaceChildren(node("p", action === "accept" ? t.enter : t.leave),
        button(t.confirm, () => change(session, action)),
        button(t.back, () => { session.confirming = false; box.replaceChildren(start); }));
    });
    box.append(start);
    return box;
  }

  async function update(session) {
    if (session !== current || session.busy || session.confirming || document.hidden || root.closest?.("[hidden]")) return;
    session.busy = true;
    const { body, points } = session;
    try {
      const row = await transport.paperSignal(session.id);
      if (session !== current || session.confirming) return;
      const price = row.quote?.last;
      const stamp = row.quote?.exchange_updated_at || row.quote?.fetched_at || new Date().toISOString();
      const at = Date.parse(stamp);
      body.replaceChildren(node("p", t[row.status] || "—"),
        node("p", t.trader + ": " + (row.open_price ?? "—")),
        node("p", t.signal + ": " + (row.signal?.signal_price ?? "—") + " · " + time(row.signal?.observed_at)),
        node("p", t.price + ": " + (price ?? "—") + (price == null ? "" : " · " + time(stamp))));
      if (Number.isFinite(at) && Number.isFinite(Number(price)) && Number(price) > 0 && (!points.length || at > points.at(-1).at)) {
        points.push({ at, price: Number(price) });
        if (points.length > 30) points.shift();
      }
      if (points.length > 1 && price != null) {
        const plot = chart(document, points, t.chart);
        if (plot) body.append(node("p", t.chart), plot,
          node("p", time(points[0].at) + " · " + points[0].price + " → " + price));
      }
      const plan = row.plan;
      if (plan) body.append(node("p", t.plan + ": " + (plan.price ?? "—") + " · " + (plan.leverage ?? "—") + "×"),
        node("p", t.margin + ": " + (plan.margin ?? "—") + " USDT · " + t.stop + ": " + (plan.stop ?? "—")),
        node("p", t.risk + ": " + (plan.planned_loss ?? "—") + " USDT"));
      if (row.status === "open") body.append(controls(session, plan ? "cancel" : "accept"));
      if (row.status === "closed") {
        timers.clearInterval(timer);
        body.append(node("p", (row.close_price ?? "—") + " · " + time(row.exchange_closed_at)));
      }
    } catch {
      if (session === current && !session.confirming) body.replaceChildren(node("p", t.error));
    } finally { session.busy = false; }
  }

  function card(row) {
    const title = [row.instrument, row.side?.toUpperCase(), row.unique_code].join(" · ");
    const box = node("details", undefined, "trading-leader");
    const body = node("div");
    box.append(node("summary", title + " · " + ((row.accepted ? t.accepted + " · " : "") + (t[row.status] || "—"))), body);
    box.addEventListener("toggle", () => {
      if (!box.open) { if (current?.box === box) stop(); return; }
      if (!root.open || writing || loading) { box.open = false; return; }
      stop();
      const session = { box, body, id: row.opening_id, points: [] };
      current = session;
      body.replaceChildren(node("p", t.loading));
      void update(session);
      timer = timers.setInterval(() => void update(session), 15000);
    });
    return box;
  }

  function outcome(row) {
    const item = node("section", undefined, "trading-leader");
    item.append(node("strong", [row.instrument, row.side?.toUpperCase(), row.unique_code].join(" · ")), node("p", time(row.closed_at)));
    const r = row.result;
    if (r?.net_usdt == null) item.append(node("p", t.unknown));
    else item.append(node("p", r.entry + " → " + r.exit + " · " + time(r.exit_at)),
      node("p", t.fees + ": " + r.fees + " · " + t.slip + ": " + r.slippage),
      node("strong", t.net + ": " + r.net_usdt + " USDT"));
    return item;
  }

  async function load(message = "") {
    if (loading || writing) return;
    stop();
    loading = refresh.disabled = true;
    state.textContent = t.loading;
    list.replaceChildren();
    try {
      const rows = await transport.paperActivity();
      const active = rows.filter(r => r.status !== "closed");
      const closed = rows.filter(r => r.status === "closed" && r.accepted);
      list.append(...active.map(card));
      if (closed.length) {
        const history = node("section");
        history.append(node("h4", t.history), node("p", t.estimate), ...closed.map(outcome));
        list.append(history);
      }
      state.textContent = [message, rows.length ? "" : t.empty].join(" ").trim();
    } catch { state.textContent = [message, t.error].join(" ").trim(); }
    finally { loading = refresh.disabled = false; }
  }
  root.addEventListener("toggle", () => { if (root.open) void load(); else stop(); });
  return root;
}
