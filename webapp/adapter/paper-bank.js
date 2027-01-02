// © 2026 aiaiaiai · aiaiaiai.org
import { onFirstSight } from "./sight.js";

const COPY = {
  uk: {
    title: "Паперовий банк", hint: "Спільна симуляція стратегії. Не ваш біржовий баланс.",
    equity: "Капітал", start: "Стартовий капітал", realized: "Закриті", unrealized: "Відкриті",
    budget: "Мій паперовий бюджет, USDT", save: "Зберегти", refresh: "Оновити", unset: "Не задано", current: "Поточний бюджет",
    plans: "Відкриті паперові плани", empty: "Активних планів немає.", unknown: "Дані про плани недоступні.",
    unavailable: "Дані тимчасово недоступні.", invalid: "Введіть 10–1 000 000 USDT, до двох знаків після коми.",
    unconfirmed: "Збереження не підтверджено. Оновіть бюджет перед повторною спробою.",
    saved: "Бюджет збережено.", loading: "Завантаження…", margin: "маржа", risk: "плановий збиток",
    filter: "Різниця з фільтром ціни входу", skipped: "пропущено через ціну", missing: "без ціни трейдера"
  },
  en: {
    title: "Paper bank", hint: "Shared strategy simulation. Not your exchange balance.",
    equity: "Equity", start: "Starting equity", realized: "Closed", unrealized: "Open",
    budget: "My paper budget, USDT", save: "Save", refresh: "Refresh", unset: "Not set", current: "Current budget",
    plans: "Open paper plans", empty: "No active plans.", unknown: "Plan data unavailable.",
    unavailable: "Data temporarily unavailable.", invalid: "Enter 10–1,000,000 USDT with up to two decimal places.",
    unconfirmed: "Save not confirmed. Refresh your budget before trying again.",
    saved: "Budget saved.", loading: "Loading…", margin: "margin", risk: "planned loss",
    filter: "Equity difference with entry price filter", skipped: "skipped on price", missing: "missing trader price"
  }
};
const DECIMAL = /^-?\d+(?:\.\d+)?$/;
function asDecimal(value) {
  return (typeof value === "string" || typeof value === "number") && DECIMAL.test(String(value))
    && Number.isFinite(Number(value)) ? Number(value) : null;
}

export function mountPaperBank({ document, transport, locale }) {
  const uk = /^uk/i.test(locale);
  const t = uk ? COPY.uk : COPY.en;
  const lang = uk ? "uk-UA" : "en-US";
  const number = new Intl.NumberFormat(lang, { maximumFractionDigits: 2 });
  const percent = new Intl.NumberFormat(lang, { style: "percent", maximumFractionDigits: 2 });
  const amount = (value) => {
    const n = asDecimal(value);
    return n === null ? "—" : `${number.format(n)} USDT`;
  };
  const count = (value) => Number.isSafeInteger(value) && value >= 0 ? number.format(value) : "—";
  const node = (tag, text) => {
    const el = document.createElement(tag);
    if (text !== undefined) el.textContent = text;
    return el;
  };

  const root = node("section");
  root.className = "trading-leaders";
  const bank = node("div");
  const plans = node("div");
  const form = node("form");
  form.className = "trading-form";
  const label = node("label", t.budget);
  const input = node("input");
  input.type = "text";
  input.inputMode = "decimal";
  input.maxLength = 10;
  input.autocomplete = "off";
  label.append(input);
  const save = node("button", t.save);
  save.type = "submit";
  const refresh = node("button", t.refresh);
  refresh.type = "button";
  const state = node("p");
  state.setAttribute("role", "status");
  form.append(label, save, refresh);
  root.append(node("h3", t.title), node("p", t.hint), bank, form, state, plans);

  function renderBank(data) {
    const ret = asDecimal(data.return);
    bank.replaceChildren(
      node("p", `${t.equity}: ${amount(data.equity)}${ret === null ? "" : ` · ${percent.format(ret)}`}`),
      node("p", `${t.realized}: ${count(data.trades_closed)} · ${amount(data.realized_pnl)} | ${t.unrealized}: ${count(data.trades_open)} · ${amount(data.unrealized_pnl)}`),
      node("p", `${t.start}: ${amount(data.starting_cash)}`)
    );
    const filter = data.entry_filter;
    if (filter && asDecimal(filter.equity_delta) !== null) {
      const threshold = Number.isSafeInteger(filter.max_adverse_bps) ? ` (${percent.format(filter.max_adverse_bps / 10_000)})` : "";
      bank.append(node("p", `${t.filter}${threshold}: ${amount(filter.equity_delta)} · ${t.realized.toLowerCase()}: ${count(filter.trades_closed)} · ${t.skipped}: ${count(filter.skipped?.adverse_entry)} · ${t.missing}: ${count(filter.skipped?.no_leader_entry)}`));
    }
  }

  function renderBudget(data, accepted) {
    const confirmed = accepted !== undefined ? accepted : data.budget;
    input.value = asDecimal(confirmed) === null ? "" : String(confirmed);
    plans.replaceChildren(
      node("p", `${t.current}: ${confirmed == null ? t.unset : amount(confirmed)}`),
      node("h4", `${t.plans}: ${count(data.position_count)}`)
    );
    if (!Array.isArray(data.active_positions)) { plans.append(node("p", t.unknown)); return; }
    if (!data.active_positions.length) { plans.append(node("p", t.empty)); return; }
    const list = node("ul");
    for (const row of data.active_positions) {
      list.append(node("li", `${row.instrument ?? "—"} · ${String(row.side ?? "—").toUpperCase()} · ${t.margin}: ${amount(row.margin)} · ${t.risk}: ${amount(row.planned_loss)}`));
    }
    if (data.position_count > data.active_positions.length) list.append(node("li", `+${count(data.position_count - data.active_positions.length)}`));
    plans.append(list);
  }

  let pendingPlans = false;
  let busy = false;
  let ready = false;
  let asked = false;
  function setBusy(value) {
    busy = value;
    refresh.disabled = value;
    input.disabled = save.disabled = value || !ready;
    if (!value && pendingPlans) {
      pendingPlans = false;
      void refreshPlans();
    }
  }
  async function load() {
    if (busy) return;
    asked = true;
    setBusy(true);
    state.textContent = t.loading;
    await Promise.all([
      transport.paperBank().then(renderBank, () => { bank.replaceChildren(node("p", t.unavailable)); }),
      transport.paperBudget().then((snapshot) => { renderBudget(snapshot); ready = true; }, () => {
        ready = false;
        plans.replaceChildren(node("p", t.unavailable));
      })
    ]).finally(() => { state.textContent = ""; setBusy(false); });
  }
  async function refreshPlans() {
    // The first look asks for everything anyway.
    if (!asked) return;
    if (busy) { pendingPlans = true; return; }
    const draft = input.value;
    setBusy(true);
    try {
      renderBudget(await transport.paperBudget());
    } catch {
      plans.replaceChildren(node("p", t.unavailable));
    } finally {
      input.value = draft;
      setBusy(false);
    }
  }
  root.addEventListener("planschange", refreshPlans);
  refresh.addEventListener("click", load);
  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (busy || !ready) return;
    const value = input.value.trim().replace(",", ".");
    if (!/^\d{1,7}(?:\.\d{1,2})?$/.test(value) || Number(value) < 10 || Number(value) > 1_000_000) {
      state.textContent = t.invalid;
      return;
    }
    setBusy(true);
    state.textContent = t.loading;
    try {
      const saved = await transport.setPaperBudget(value);
      if (asDecimal(saved?.budget) === null) throw new Error("Missing confirmed budget");
      const snapshot = await transport.paperBudget().catch(() => null);
      renderBudget(snapshot || {}, snapshot ? undefined : saved.budget);
      state.textContent = t.saved;
    } catch {
      ready = false;
      state.textContent = t.unconfirmed;
    } finally { setBusy(false); }
  });

  setBusy(false);
  onFirstSight(root, load);
  return root;
}
