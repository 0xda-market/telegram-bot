// © 2026 aiaiaiai · aiaiaiai.org
import { traderTools } from "./trader-profile.js";

const COPY = {
  uk: {
    title: "Мої підписки", traders: "Трейдери", positions: "Окремі позиції",
    hint: "Нові підписки вгорі.",
    refresh: "Оновити", loading: "Завантаження…", error: "Не вдалося отримати дані.",
    empty: "Підписок поки немає.", count: "Відкритих позицій", read: "Остання повна перевірка",
    seen: "Востаннє зафіксовано", unknown: "Статус невідомий",
    states: { open: "Відкрита", closed: "Закрита", close_pending: "Перевіряємо закриття", close_unconfirmed: "Закриття не підтверджено" }
  },
  en: {
    title: "My subscriptions", traders: "Traders", positions: "Individual positions",
    hint: "Newest subscriptions first.",
    refresh: "Refresh", loading: "Loading…", error: "Could not load data.",
    empty: "No subscriptions yet.", count: "Open positions", read: "Last complete check",
    seen: "Last seen", unknown: "Unknown status",
    states: { open: "Open", closed: "Closed", close_pending: "Checking close", close_unconfirmed: "Close unconfirmed" }
  }
};

export function mountWatchLists({ document, transport, locale }) {
  const t = /^uk/i.test(locale) ? COPY.uk : COPY.en;
  function node(tag, text, className) {
    const el = document.createElement(tag);
    if (text !== undefined) el.textContent = text;
    if (className) el.className = className;
    return el;
  }

  function time(value) {
    if (!value || !Number.isFinite(Date.parse(value))) return "—";
    return new Date(value).toISOString().slice(0, 16).replace("T", " ") + " UTC";
  }

  function trader(row) {
    const item = node("li", undefined, "trading-leader");
    const label = row.label?.trim();
    item.append(node("strong", label || row.unique_code));
    if (label && label !== row.unique_code) item.append(node("p", row.unique_code));
    const read = time(row.last_complete_read_at);
    const count = read !== "—" && /^\d+$/.test(String(row.open_positions)) ? row.open_positions : "—";
    item.append(node("p", t.count + ": " + count), node("p", t.read + ": " + read));
    tools.decorate(item, row.unique_code);
    return item;
  }

  function position(row) {
    const item = node("li", undefined, "trading-leader");
    const status = Object.hasOwn(t.states, row.status) ? t.states[row.status] : t.unknown;
    item.append(
      node("strong", (row.instrument || "—") + " · " + (row.side || "—").toUpperCase()),
      node("p", row.unique_code + " · " + status),
      node("p", t.seen + ": " + time(row.last_seen_at))
    );
    return item;
  }

  function panel(title, request, render) {
    const section = node("section", undefined, "trading-leaders");
    const heading = node("h4", title);
    const refresh = node("button", t.refresh, "trading-copy-action");
    refresh.type = "button";
    refresh.setAttribute("aria-label", t.refresh + " · " + title);
    const state = node("p");
    state.setAttribute("role", "status");
    const list = node("ul", undefined, "trading-leader-list");
    section.append(heading, refresh, state);
    if (render === trader) section.append(tools.note, tools.state, tools.finder);
    section.append(list);

    async function load() {
      if (refresh.disabled || (render === trader && tools.busy())) return;
      if (render === trader) tools.update(null);
      refresh.disabled = true;
      heading.textContent = title;
      state.textContent = t.loading;
      list.replaceChildren();
      try {
        const rows = await request();
        if (!Array.isArray(rows)) throw new Error("Missing subscriptions");
        if (render === trader) tools.update(rows);
        list.replaceChildren(...rows.map(render));
        heading.textContent = title + " · " + rows.length;
        state.textContent = rows.length ? "" : t.empty;
      } catch {
        state.textContent = t.error;
      } finally {
        refresh.disabled = false;
      }
    }
    refresh.addEventListener("click", load);
    return { section, load };
  }

  const root = node("details", undefined, "trading-trades");
  const tools = traderTools({ node, time, transport, locale, messages: t, reload: () => traders.load() });
  const traders = panel(t.traders, () => transport.watchedTraders(), trader);
  const positions = panel(t.positions, () => transport.watchedPositions(), position);
  root.append(node("summary", t.title), node("p", t.hint), traders.section, positions.section);
  root.addEventListener("planschange", () => { if (root.open) void positions.load(); });
  root.addEventListener("toggle", () => {
    if (!root.open) return;
    void traders.load();
    void positions.load();
  });
  return root;
}
