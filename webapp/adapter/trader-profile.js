// © 2026 aiaiaiai · aiaiaiai.org
const CODE = /^(?:[a-zA-Z0-9]{16}|[0-9]{18})$/;
const COPY = {
  uk: {
    find: "Знайти трейдера", code: "Код трейдера OKX", view: "Профіль", leaders: "Топ 20 OKX за дохідністю",
    invalid: "Перевірте код трейдера OKX.", follow: "Стежити", remove: "Не стежити",
    confirm: "Підтвердити відписку", cancel: "Скасувати", more: "Старіші угоди",
    note: "Підписка лише для спостереження. Відписка не закриває окремі позиції.",
    uncertain: "Зміну не підтверджено. Перевірте список перед повторною спробою.",
    subscription_limit: "Досягнуто ліміту підписок.", watch_capacity: "Поки немає місця для нового трейдера.",
    trader_unobservable: "OKX не надає даних для спостереження за цим трейдером.",
    history: "Закриті угоди", measured: "Оцінено", hit: "Вдалих симуляцій", mean: "Середній результат",
    trader: "Трейдер", copy: "Симуляція після комісій", missing: "Не вдалося оцінити",
    basis: "Без плеча, однакові суми. Симуляція за котируваннями Trading Lab, не ваш особистий результат.",
    empty: "Підтверджених закриттів поки немає.", retry: "Спробувати ще", ok: "Підписки оновлено."
  },
  en: {
    find: "Find a trader", code: "OKX trader code", view: "Profile", leaders: "Top 20 OKX by return",
    invalid: "Check the OKX trader code.", follow: "Follow", remove: "Unfollow",
    confirm: "Confirm unfollow", cancel: "Cancel", more: "Older trades",
    note: "Observation only. Unfollowing does not close individual positions.",
    uncertain: "Change not confirmed. Check the list before retrying.",
    subscription_limit: "Subscription limit reached.", watch_capacity: "No capacity for another trader yet.",
    trader_unobservable: "OKX does not provide tracking data for this trader.",
    history: "Closed trades", measured: "Measured", hit: "Winning simulations", mean: "Average return",
    trader: "Trader", copy: "Simulation after fees", missing: "Not measured",
    basis: "Unlevered, equal stakes. Simulated using Trading Lab quotes, not your personal result.",
    empty: "No confirmed closes yet.", retry: "Try again", ok: "Subscriptions updated."
  }
};

function percent(value) {
  if (!/^-?\d+(\.\d+)?$/.test(String(value)) || !Number.isFinite(Number(value))) return "—";
  return (Number(value) * 100).toFixed(2) + "%";
}

export function traderTools({ node, time, transport, locale, messages, reload }) {
  const t = /^uk/i.test(locale) ? COPY.uk : COPY.en;
  const button = (label, click) => {
    const el = node("button", label, "trading-copy-action");
    el.type = "button";
    el.addEventListener("click", click);
    return el;
  };

  function history(code) {
    const box = node("details", undefined, "trading-trades");
    const stats = node("p");
    const list = node("ol", undefined, "trading-trade-list");
    const state = node("p");
    state.setAttribute("role", "status");
    const more = button(t.more, load);
    more.hidden = true;
    box.append(node("summary", t.history), node("p", t.basis), stats, list, state, more);
    let before;
    async function load() {
      if (more.disabled) return;
      more.disabled = true;
      state.textContent = messages.loading;
      try {
        const page = await transport.traderHistory(code, before);
        if (page.trader_code !== code || !Array.isArray(page.trades)) throw new Error("Invalid history");
        const s = page.summary;
        const items = page.trades.map(row => {
          const item = node("li", undefined, "trading-trade");
          item.append(node("strong", [row.instrument, row.side?.toUpperCase(), time(row.exchange_closed_at)].join(" · ")),
            node("p", (row.open_price ?? "—") + " → " + (row.close_price ?? "—")),
            node("p", t.trader + ": " + percent(row.trader_return)),
            node("p", t.copy + ": " + (row.follower_return == null ? t.missing : percent(row.follower_return))));
          return item;
        });
        if (!before) stats.textContent = t.measured + ": " + (s.trades_measured ?? "—") + " / " + (s.trades_closed ?? "—")
          + " · " + t.hit + ": " + percent(s.hit_rate) + " · " + t.mean + " · " + t.trader + ": "
          + percent(s.trader_average_return) + " · " + t.copy + ": " + percent(s.average_return);
        list.append(...items);
        state.textContent = !before && !items.length ? t.empty : "";
        before = page.next_before || null;
        more.hidden = !before;
        more.textContent = t.more;
      } catch {
        state.textContent = messages.error;
        more.hidden = false;
        more.textContent = t.retry;
      } finally { more.disabled = false; }
    }
    box.addEventListener("toggle", () => {
      if (box.open && before === undefined) void load();
    });
    return box;
  }

  const state = node("p");
  state.setAttribute("role", "status");
  let watched = null;
  let writing = false;
  const finder = node("details", undefined, "trading-trades");
  const input = node("input");
  input.autocomplete = "off";
  input.maxLength = 18;
  input.setAttribute("aria-label", t.code);
  input.placeholder = t.code;
  const results = node("ul", undefined, "trading-leader-list");
  const form = node("form", undefined, "trading-form");
  const view = node("button", t.view, "trading-copy-action");
  view.type = "submit";
  form.append(input, view);
  const leaders = button(t.leaders, async () => {
    if (leaders.disabled) return;
    leaders.disabled = true;
    state.textContent = messages.loading;
    try {
      const page = await transport.tradingLeaders({ sort: "pnl_ratio", limit: "20" });
      const rows = page.traders.filter(row => CODE.test(row.unique_code));
      results.replaceChildren(...rows.map(row => candidate(row.unique_code, row.nickname)));
      state.textContent = rows.length ? "" : messages.error;
    } catch { state.textContent = messages.error; }
    finally { leaders.disabled = false; }
  });
  form.addEventListener("submit", event => {
    event.preventDefault();
    const code = input.value.trim();
    if (!CODE.test(code)) { state.textContent = t.invalid; return; }
    state.textContent = "";
    results.replaceChildren(candidate(code));
  });
  finder.append(node("summary", t.find), form, leaders, results);

  function candidate(code, label) {
    const item = node("li", undefined, "trading-leader");
    item.append(node("strong", label ? label + " · " + code : code));
    decorate(item, code);
    return item;
  }

  function decorate(item, code) {
    item.append(history(code));
    if (!watched || !CODE.test(code)) return;
    const following = watched.has(code);
    const controls = node("div");
    const action = button(following ? t.remove : t.follow, () => {
      if (following) controls.replaceChildren(button(t.confirm, save), button(t.cancel, () => controls.replaceChildren(action)));
      else return save();
    });
    async function save() {
      if (writing || !watched || watched.has(code) !== following) return;
      writing = true;
      controls.replaceChildren(node("p", messages.loading));
      state.textContent = "";
      let message;
      try {
        const result = await transport.setTraderWatch(code, !following);
        if (result?.unique_code !== code || result.following !== !following) throw new Error("Unconfirmed");
        message = t.ok;
      } catch (error) {
        message = ["subscription_limit", "watch_capacity", "trader_unobservable"].includes(error.code)
          ? t[error.code] : t.uncertain;
      } finally {
        writing = false;
        await reload();
        state.textContent = message;
      }
    }
    controls.append(action);
    item.append(controls);
  }

  function update(rows) {
    watched = rows && new Set(rows.map(row => row.unique_code));
    finder.hidden = !watched;
    results.replaceChildren();
    state.textContent = "";
  }
  return { finder, state, decorate, update, busy: () => writing, note: node("p", t.note) };
}
