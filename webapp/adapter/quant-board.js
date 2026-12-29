// © 2026 aiaiaiai · aiaiaiai.org
// The BTC paper experiment: a card in Trading Lab and its detail screen. Every figure comes from
// Trading Lab. This file only draws it.
import { quantCopy, reasonKey } from "./quant-board-copy.js";

const STEP = 300_000;
const DAY = 86_400_000;
const PER_DAY = DAY / STEP;
const WEEK = 7 * PER_DAY;
const SILENT = 3;
const SVG = "http://www.w3.org/2000/svg";
const ICONS = {
  up: "M7 11.5v-9M3.2 6.2 7 2.4l3.8 3.8", down: "M7 2.5v9M3.2 7.8 7 11.6l3.8-3.8",
  within: "M3 6.2c1.3-1.6 2.7-1.6 4 0s2.7 1.6 4 0M3 9.8c1.3-1.6 2.7-1.6 4 0s2.7 1.6 4 0",
  early: "M7 2a5 5 0 1 0 0 10A5 5 0 1 0 7 2M7 4.2V7l2 1.4", warn: "M7 1.9 12.7 12H1.3zM7 5.6v3M7 10.3v.1",
  done: "m2.8 7.4 2.9 2.9 5.6-6.2", next: "m5 2.5 4.5 4.5L5 11.5", back: "M9 2.5 4.5 7 9 11.5"
};
const CHIP_ICONS = { early: "early", within: "within", over: "up", above: "up", under: "down", below: "down" };
const VERDICTS = { "too few trades": "early", "within luck": "within", "above zero": "above", "below zero": "below" };
const round1 = (value) => Math.round(value * 10) / 10;

export function mountQuantBoard({ document, transport, locale, host, now = () => Date.now() }) {
  const t = quantCopy(locale);
  const money = new Intl.NumberFormat(t.locale, { minimumFractionDigits: 2, maximumFractionDigits: 2 });
  const whole = new Intl.NumberFormat(t.locale, { maximumFractionDigits: 0 });
  const plain = (value) => money.format(Number(value)).replace("-", "−");
  const signed = (value) => {
    const text = plain(value);
    return Number(value) > 0 && /[1-9]/.test(text) ? `+${text}` : text;
  };
  const cents = (value) => whole.format(Number(value) * 100);
  const date = (options) => {
    const format = new Intl.DateTimeFormat(t.locale, options);
    return (value) => format.format(new Date(value));
  };
  const clock = date({ hour: "2-digit", minute: "2-digit" });
  const fullDay = date({ weekday: "short", day: "numeric", month: "short" });
  const dayName = (value) => fullDay(value).replace(/\.$/, "");
  const weekday = date({ weekday: "short" });
  const moment = (value) => `${weekday(value)} ${clock(value)}`;

  const add = (element, children) => {
    element.append(...children.flat().filter((child) => child != null && child !== false));
    return element;
  };
  const el = (tag, className, ...children) => {
    const element = document.createElement(tag);
    if (className) element.className = className;
    return add(element, children);
  };
  const svg = (tag, attributes, ...children) => {
    const element = document.createElementNS(SVG, tag);
    for (const [name, value] of Object.entries(attributes)) element.setAttribute(name, String(value));
    return add(element, children);
  };
  const icon = (name) => svg("svg", { class: "quant-icon", viewBox: "0 0 14 14", "aria-hidden": "true" }, svg("path", { d: ICONS[name] }));
  const line = (x1, y1, x2, y2, kind) => svg("line", { x1, y1, x2, y2, class: kind });
  const label = (x, y, text, anchor = "start") => svg("text", { x, y, "text-anchor": anchor }, text);
  const button = (text, click, className = "trading-copy-action") => {
    const element = el("button", className, text);
    element.type = "button";
    element.addEventListener("click", click);
    return element;
  };
  const fold = (summary, ...body) => el("details", "quant-fold", el("summary", "", summary, icon("next")), el("div", "quant-fold-body", ...body));
  const chip = (kind) => el("span", `quant-chip is-${kind}`, icon(CHIP_ICONS[kind]), t.chips[kind]);
  const amount = (value) => el("p", "quant-amount", signed(value), " ", el("span", "", "USDT"));

  // What the document says, in the terms both screens use.
  function read(data) {
    const windows = data.windows;
    if (!windows.recorded) return { empty: true, data, rejected: windows.rejected || 0, reasons: data.rejected_reasons || {} };
    const main = data.models[data.main];
    const first = Date.parse(windows.first);
    const due = first + (windows.due - 1) * STEP;
    const ends = Date.parse(data.week.ends_at);
    const from = ends - WEEK * STEP;
    const net = Number(main.net_pnl);
    const verdict = data.weeks.at(-1);
    const kind = main.trades < data.min_trades ? "early" : net > main.luck ? "over" : net < -main.luck ? "under" : "within";
    return {
      data, main, first, due, ends, from, net, kind, verdict, luck: main.luck, trades: main.trades,
      last: Date.parse(windows.last), elapsed: windows.due / PER_DAY,
      day: Math.min(7, Math.floor((due - from) / DAY) + 1),
      // A gap means nothing until the service has scored everything the recorder finished.
      silent: data.complete && windows.lost_in_a_row >= SILENT,
      broke: Number(data.start_balance) + net < data.shares
    };
  }

  function status(view, stale) {
    const make = (kind, text) => el("span", `quant-status is-${kind}`, kind === "ok" ? el("i") : icon(kind === "done" ? "done" : "warn"), text);
    if (stale) return make("off", t.staleAt(clock(stale)));
    if (!view.data.complete) return make("ok", t.counting);
    if (view.empty) return make(view.rejected ? "bad" : "ok", view.rejected ? t.noRecords : t.running);
    if (view.silent) return make("warn", t.silentSince(clock(view.last + STEP)));
    if (view.broke) return make("bad", t.brokeStatus);
    return make("ok", t.running);
  }

  const span = (days) => days < 1 ? t.hours(Math.max(1, Math.round(days * 24))) : t.days(Math.round(days));
  const reasonText = (reason) => t.reasons[reasonKey(reason)];
  const note = (kind, text) => el("div", `quant-note is-${kind}`, icon("warn"), el("p", "", text));

  function scale(net, luck, kind, { labels = true, domain } = {}) {
    const reach = domain || Math.max(1, Math.abs(net) <= luck ? luck * 1.35 : Math.abs(net) * 1.12);
    const x = (value) => round1(8 + (value + reach) / (2 * reach) * 318);
    const [left, right, middle] = [x(-luck), x(luck), x(0)];
    const drawing = svg("svg", { class: `quant-scale is-${kind}`, viewBox: `0 0 334 ${labels ? 52 : 36}`, role: "img", "aria-label": t.scale(whole.format(luck), signed(net)) },
      line(0, 18, 334, 18, "quant-axis"),
      svg("rect", { x: left, y: 4, width: round1(right - left), height: 28, rx: 6, class: "quant-zone" }),
      line(middle, 4, middle, 32, "quant-middle"));
    if (labels) {
      if (right - left > 190) drawing.append(label(net >= 0 ? left + 10 : right - 10, 22, t.luckZone, net >= 0 ? "start" : "end"));
      // Narrow zones have no room for three labels.
      if (right - left > 110) drawing.append(label(middle, 48, "0", "middle"));
      drawing.append(label(left, 48, `−${whole.format(luck)}`, right - left > 60 ? "start" : "end"), label(right, 48, `+${whole.format(luck)}`, right - left > 60 ? "end" : "start"));
    }
    drawing.append(svg("circle", { cx: x(net), cy: 18, r: 8, class: "quant-dot" }));
    return drawing;
  }

  // `count` equal segments, filled up to `value`.
  function segments(value, count, height) {
    const width = (334 - 3 * (count - 1)) / count;
    const drawing = svg("svg", { class: "quant-segments", viewBox: `0 0 334 ${height}`, "aria-hidden": "true" });
    for (let index = 0; index < count; index++) {
      const x = round1(index * (width + 3));
      const filled = Math.max(0, Math.min(1, value - index));
      drawing.append(svg("rect", { x, y: 0, width: round1(width), height, rx: 3, class: "quant-track" }));
      if (filled) drawing.append(svg("rect", { x, y: 0, width: round1(width * filled), height, rx: 3, class: "quant-fill" }));
    }
    return drawing;
  }

  const progress = (view) => el("div", "quant-progress", segments((view.due - view.from + STEP) / DAY, 7, 6),
    el("p", "quant-row", el("span", "", view.data.week.number > 1 ? t.weekDay(view.data.week.number, view.day) : t.day(view.day)), el("span", "", t.ends(dayName(view.ends)))));

  // ---- Card -------------------------------------------------------------------------------
  function emptyCard(view) {
    const [common] = Object.entries(view.reasons).sort((a, b) => b[1] - a[1]);
    return [el("p", "quant-amount", "0 ", el("span", "", t.windows(0).replace(/^\S+\s/, ""))),
      view.rejected ? note("bad", t.rejected(t.windows(view.rejected), reasonText(common?.[0]))) : el("p", "", t.nothingYet)];
  }

  function cardBody(view, stale) {
    if (view.empty) return emptyCard(view);
    const { data, main, net, luck, kind } = view;
    // The verdict of a finished week stays on the card for the first day of the next one.
    const finished = view.verdict && view.day === 1 ? view.verdict : null;
    if (finished && !view.broke) {
      const verdict = VERDICTS[finished.verdict] || "early";
      const text = { early: t.weekEarly, within: t.weekWithin, above: t.weekAbove, below: t.weekBelow }[verdict];
      return [el("div", "", amount(finished.net_pnl), el("p", "quant-muted", t.stake(whole.format(data.start_balance), t.weeks(finished.number), t.trades(finished.trades)))),
        scale(Number(finished.net_pnl), finished.luck, verdict), chip(verdict), el("p", "", text), view.silent && silence(view), progress(view)];
    }
    if (kind === "early") {
      return [el("div", "", el("p", "quant-amount", t.of(main.trades, data.min_trades), " ", el("span", "", t.tradesUnit)), el("p", "quant-muted", t.untilVerdict)),
        segments(main.trades, data.min_trades, 20), !view.silent && chip("early"), !view.silent && el("p", "", t.early(signed(net))),
        view.silent && silence(view), progress(view)];
    }
    const text = stale ? null : !data.complete ? t.countingText : view.broke ? t.broke : kind === "within" ? t.within(whole.format(luck)) : t.outside;
    return [el("div", "", amount(net), el("p", "quant-muted", t.stake(whole.format(data.start_balance), span(view.elapsed), t.trades(main.trades)))),
      scale(net, luck, stale ? "off" : kind), chip(kind), text && el("p", "", text), view.silent && silence(view), progress(view)];
  }

  function silence(view) {
    const run = view.data.gaps.at(-1);
    return note("warn", t.silent(t.windows(view.data.windows.lost_in_a_row), run && reasonText(run.reason)));
  }

  // ---- Detail screen ----------------------------------------------------------------------
  function points(view) {
    const list = view.data.curve.map(([time, net, luck, trades]) => ({ time: Date.parse(time) + STEP, net: Number(net), luck, trades }));
    return [{ time: view.first, net: 0, luck: 0, trades: 0 }, ...list, { time: Math.max(view.due + STEP, list.at(-1)?.time || 0), net: view.net, luck: view.luck, trades: view.trades }];
  }

  function chart(view, onPoint) {
    const all = points(view);
    const end = all.at(-1);
    const [x0, x1, y0, y1] = [38, 330, 8, 190];
    const ahead = (time) => view.luck * Math.sqrt((time - view.first) / (end.time - view.first));
    const reach = Math.max(1, ahead(view.ends), ...all.map((point) => Math.abs(point.net))) * 1.12;
    const x = (time) => round1(x0 + (x1 - x0) * (time - view.first) / (view.ends - view.first));
    const y = (value) => round1(y0 + (y1 - y0) * (reach - value) / (2 * reach));
    const path = (list) => `M${list.map(([a, b]) => `${a} ${b}`).join("L")}`;
    const zone = (list) => `${path([...list.map(([time, luck]) => [x(time), y(luck)]), ...list.slice().reverse().map(([time, luck]) => [x(time), y(-luck)])])}Z`;
    // The balance holds between trades.
    const steps = all.slice(1).map((point) => `H${x(point.time)}V${y(point.net)}`).join("");
    const future = Array.from({ length: 17 }, (_, index) => end.time + (view.ends - end.time) * index / 16).map((time) => [time, ahead(time)]);
    const tick = [1, 2, 5, 10, 20, 25, 50, 100, 200, 500, 1000, 2000].findLast((value) => value <= reach * 0.9) || 1;
    const drawing = svg("svg", { class: `quant-chart is-${view.kind}`, viewBox: "0 0 334 212", "aria-hidden": "true" });
    for (const value of [tick, 0, -tick]) {
      drawing.append(line(x0, y(value), x1, y(value), value ? "quant-grid" : "quant-middle"), label(x0 - 5, y(value) + 4, value > 0 ? `+${value}` : String(value).replace("-", "−"), "end"));
    }
    drawing.append(svg("path", { d: zone(future), class: "quant-zone is-ahead" }), svg("path", { d: zone(all.map((point) => [point.time, point.luck])), class: "quant-zone" }));
    const firstWeek = view.data.week.number === 1;
    const midnight = new Date(view.first);
    midnight.setHours(24, 0, 0, 0);
    for (let time = midnight.getTime(); firstWeek && time + DAY <= view.ends; time += DAY) drawing.append(label(x(time + DAY / 2), y1 + 17, weekday(time + DAY / 2), "middle"));
    for (let week = 1; !firstWeek && week <= view.data.week.number; week++) {
      const start = view.first + (week - 1) * WEEK * STEP;
      if (week > 1) drawing.append(line(x(start), y0, x(start), y1, "quant-grid"));
      if (view.data.week.number <= 12) drawing.append(label(x(start + WEEK * STEP / 2), y1 + 17, String(week), "middle"));
    }
    const cursor = line(x(end.time), y0, x(end.time), y1, "quant-cursor");
    const dot = svg("circle", { r: 6, class: "quant-dot" });
    drawing.append(label(x0 + 6, y0 + 10, t.better), label(x0 + 6, y1 - 4, t.worse), svg("path", { d: `M${x(view.first)} ${y(0)}${steps}`, class: "quant-line" }), cursor, dot);

    const range = el("input", "quant-scrub");
    range.type = "range";
    range.min = "0";
    range.max = String(all.length - 1);
    range.step = "1";
    range.setAttribute("aria-label", t.chart);
    function show(index) {
      const point = all[index];
      const latest = index === all.length - 1;
      dot.setAttribute("cx", x(point.time));
      dot.setAttribute("cy", y(point.net));
      cursor.setAttribute("x1", x(point.time));
      cursor.setAttribute("x2", x(point.time));
      cursor.setAttribute("visibility", latest ? "hidden" : "visible");
      range.value = String(index);
      range.setAttribute("aria-valuetext", `${dayName(point.time)}, ${clock(point.time)}: ${signed(point.net)} USDT, ${t.trades(point.trades)}`);
      onPoint(point, latest);
    }
    const leave = () => show(all.length - 1);
    range.addEventListener("input", () => show(Number(range.value)));
    range.addEventListener("pointerup", leave);
    range.addEventListener("blur", leave);
    leave();
    return el("div", "quant-plot", drawing, range);
  }

  function dayTable(view) {
    const days = new Map();
    let before = { net: 0, trades: 0 };
    for (const point of points(view).slice(1, -1)) {
      const key = dayName(point.time - STEP);
      const row = days.get(key) || { net: 0, trades: 0 };
      days.set(key, { net: row.net + point.net - before.net, trades: row.trades + point.trades - before.trades, total: point.net });
      before = point;
    }
    const head = [t.dayColumn, t.tradesColumn, t.dayNet, t.total].map((text) => {
      const cell = el("th", "", text);
      cell.scope = "col";
      return cell;
    });
    const rows = [...days].slice(-14).map(([name, row]) => {
      const cell = el("th", "", name);
      cell.scope = "row";
      return el("tr", "", cell, el("td", "", whole.format(row.trades)), el("td", "", signed(row.net)), el("td", "", signed(row.total)));
    });
    return el("table", "quant-table", el("thead", "", el("tr", "", ...head)), el("tbody", "", ...rows));
  }

  const section = (title, ...children) => el("section", "trading-leaders quant-section", title && el("h3", "", title), ...children);
  const muted = (text) => el("p", "quant-muted", text);

  function resultSection(view) {
    const { data, main, net, luck, kind } = view;
    const caption = muted("");
    const value = el("p", "quant-amount is-large");
    const under = muted("");
    const plot = chart(view, (point, latest) => {
      caption.textContent = latest ? t.earned : `${dayName(point.time)}, ${clock(point.time)}`;
      value.replaceChildren(signed(point.net), " ", el("span", "", "USDT"));
      under.textContent = t.stakeShort(whole.format(data.start_balance), t.trades(point.trades), whole.format(point.luck));
    });
    const inside = Math.abs(net) <= luck;
    // The reach of luck grows with the square root of the trades, a steady result grows with their number.
    const weeks = inside && kind === "within" && net > 0 ? Math.ceil(view.elapsed * ((luck / net) ** 2 - 1) / 7) : 0;
    return section(null, el("div", "", el("div", "quant-row", caption, chip(kind)), value, under), plot,
      el("div", "quant-text", !data.weeks.length && el("p", "quant-strong", t.noVerdict),
        main.trades > 0 && el("p", "", t.withoutEdge(whole.format(luck), inside)),
        muted(t.weekly(dayName(view.ends))), weeks > 0 && weeks <= 520 && muted(t.pace(t.weeks(weeks)))),
      el("div", "", data.weeks.length > 0 && fold(t.verdicts, ...data.weeks.slice().reverse().map((week) => el("div", "quant-row", el("span", "", t.weekRow(week.number), " · ", signed(week.net_pnl)), chip(VERDICTS[week.verdict] || "early")))),
      data.curve.length > 0 && fold(t.byDay, dayTable(view))));
  }

  function trade(row) {
    const { data } = state.view;
    const start = Date.parse(row.start);
    const won = row.side === row.outcome;
    const chance = Number(row.p_up);
    const odds = row.side === "up" ? chance : 1 - chance;
    const price = cents(row.price);
    const item = el("details", "quant-fold quant-trade",
      el("summary", "", el("span", "quant-side", icon(row.side)), el("span", "quant-trade-name", el("b", "", t.sideAt(row.side, price)), el("small", "", `${moment(start)}–${clock(start + STEP)}`)),
        el("b", won ? "is-gain" : "is-loss", signed(row.pnl)), icon("next")),
      el("div", "quant-fold-body",
        muted(t.story(odds > 0.99 ? t.over99 : whole.format(odds * 100), t[row.side], price, cents(data.min_edge), whole.format(data.shares), plain(row.price * data.shares), plain(row.fee))),
        el("p", "", t.finish(row.outcome === "up", won, plain(data.shares), signed(row.pnl)))));
    return item;
  }

  function tradesSection(view) {
    const { data, main } = view;
    if (!data.trades.length) return section(t.tradesTitle, muted(t.noTrades));
    const average = data.trades.reduce((sum, row) => sum + Number(row.price), 0) / data.trades.length;
    const figure = (value, text) => el("div", "", el("p", "quant-figure", value), muted(text));
    const rest = data.trades.slice(5);
    return section(t.tradesTitle,
      el("div", "quant-figures", figure(t.wonOf(main.wins, main.trades), t.won), figure(whole.format(main.break_even_wins), t.breakEven)),
      el("p", "", t.cost(cents(average), main.trades > data.trades.length)),
      el("div", "", ...data.trades.slice(0, 5).map(trade), rest.length > 0 && fold(t.more(rest.length), ...rest.map(trade))));
  }

  function modelsSection(view) {
    const models = Object.entries(view.data.models);
    const domain = Math.max(1, ...models.map(([, model]) => Math.max(model.luck, Math.abs(Number(model.net_pnl))))) * 1.12;
    const name = (key) => t.models[key]?.[0] || key;
    return section(t.modelsTitle, muted(t.modelsHint),
      el("div", "", ...models.map(([key, model]) => el("div", "quant-model",
        el("p", "quant-row", el("b", "", key === view.data.main ? `${name(key)} · ${t.main}` : name(key)), el("b", "", signed(model.net_pnl))),
        scale(Number(model.net_pnl), model.luck, key === view.data.main ? "within" : "off", { labels: false, domain }))),
      fold(t.modelsDiffer, ...models.filter(([key]) => t.models[key]).map(([key]) => el("p", "quant-muted", el("b", "", name(key)), ` ${t.models[key][1]}.`)))));
  }

  // One cell is one local hour of the current week.
  function hourMap(view, lost) {
    const missed = new Set(view.data.gaps.flatMap((gap) => Array.from({ length: gap.windows }, (_, index) => Date.parse(gap.from) + index * STEP)));
    const cells = new Map();
    const rows = [];
    for (let time = view.from; time < view.ends; time += STEP) {
      const local = new Date(time);
      const day = local.toDateString();
      if (rows.at(-1)?.day !== day) rows.push({ day, name: weekday(time) });
      const key = `${rows.length - 1}:${local.getHours()}`;
      const cell = cells.get(key) || { row: rows.length - 1, hour: local.getHours(), all: 0, past: 0, lost: 0 };
      cell.all++;
      if (time <= view.due) cell.past++;
      if (missed.has(time)) cell.lost++;
      cells.set(key, cell);
    }
    const paths = { track: "", fill: "", warn: "" };
    const box = (kind, x, y, height) => { paths[kind] += `M${x} ${round1(y)}h10.4v${round1(height)}h-10.4z`; };
    for (const { row, hour, all, past, lost: bad } of cells.values()) {
      const x = round1(28 + hour * 12.6);
      const y = 20 + row * 16;
      const good = 12 * (past - bad) / all;
      box("track", x, y, 12);
      if (good > 0) box("fill", x, y + 12 - good, good);
      if (bad) box("warn", x, y, Math.max(2.5, 12 * bad / all));
    }
    return svg("svg", { class: "quant-map", viewBox: `0 0 334 ${20 + rows.length * 16}`, role: "img", "aria-label": t.map(t.windows(lost)) },
      ...[0, 6, 12, 18].map((hour) => label(28 + hour * 12.6, 11, `${hour}:00`)),
      ...rows.map((row, index) => label(0, 30 + index * 16, row.name)),
      svg("path", { d: paths.track, class: "quant-track" }), svg("path", { d: paths.fill, class: "quant-recorded" }), svg("path", { d: paths.warn, class: "quant-missed" }));
  }

  function recordingSection(view, stale) {
    const { windows, gaps } = view.data;
    const lost = gaps.reduce((sum, gap) => sum + gap.windows, 0);
    const scattered = new Map();
    for (const gap of gaps.filter((item) => item.windows < SILENT)) {
      const text = reasonText(gap.reason);
      scattered.set(text, (scattered.get(text) || 0) + gap.windows);
    }
    const row = (title, reason, count) => el("div", "quant-row quant-gap", el("div", "", el("p", "", title), muted(reason)), el("span", "", t.windows(count)));
    return section(null, el("div", "quant-row", el("h3", "", t.recording), status(view, stale)),
      el("p", "", t.recorded(whole.format(windows.recorded), whole.format(windows.due))), muted(t.lastWindow(moment(view.last))),
      view.data.complete && hourMap(view, lost),
      view.data.complete && el("p", "quant-legend", ...["recorded", "missed", "ahead"].map((kind, index) => el("span", "", el("i", `is-${kind}`), t.legend[index]))),
      view.data.complete && gaps.length > 0 && el("div", "",
        ...gaps.filter((gap) => gap.windows >= SILENT).slice(-5).reverse().map((gap) => row(`${moment(Date.parse(gap.from))}–${clock(Date.parse(gap.from) + gap.windows * STEP)}`, reasonText(gap.reason), gap.windows)),
        ...[...scattered].sort((a, b) => b[1] - a[1]).map(([reason, count]) => row(t.scattered, reason, count))));
  }

  function aboutSection(view) {
    const { data } = view;
    return section(null, el("div", "",
      fold(t.how, el("ol", "quant-steps", ...t.steps(cents(data.min_edge), whole.format(data.shares)).map((text) => el("li", "", text)))),
      fold(t.notReal, ...t.limits(whole.format(data.windows.mismatches), whole.format(data.windows.recorded), whole.format(data.shares)).map(([name, text]) => el("p", "", el("b", "", name), ` ${text}`)))));
  }

  // ---- State ------------------------------------------------------------------------------
  const state = { view: null, at: null, failed: false, busy: false };
  const root = el("section", "trading-leaders quant-card");
  const dialog = el("dialog", "quant-dialog");
  const screen = el("div", "quant-screen");
  const refresh = el("div", "quant-refresh");
  refresh.setAttribute("role", "status");
  dialog.setAttribute("aria-label", t.title);
  dialog.append(el("div", "quant-page",
    el("header", "trading-header", button([icon("back"), t.trading], () => dialog.close(), "quant-back"), el("h2", "", t.title), el("p", "", t.subtitle)), refresh, screen));

  let hideBack = null;
  function open() {
    if (dialog.open || !state.view || state.view.empty) return;
    dialog.showModal();
    dialog.scrollTop = 0;
    hideBack = host?.showBack?.(() => dialog.close()) || null;
    void load();
  }
  dialog.addEventListener("close", () => {
    hideBack?.();
    hideBack = null;
  });

  function render() {
    const { view, failed } = state;
    const stale = failed ? state.at : null;
    root.setAttribute("aria-busy", String(!view && !failed));
    if (!view) {
      root.replaceChildren(el("h3", "", t.title), failed ? el("p", "", t.unavailable) : el("p", "quant-muted", t.loading), ...(failed ? [button(t.retry, load)] : []));
      return;
    }
    const title = view.empty ? t.title : button([t.title, icon("next")], open, "quant-open");
    root.replaceChildren();
    add(root, [el("div", "quant-row", el("h3", "", title), status(view, stale)), ...cardBody(view, stale), stale && el("p", "", t.stale), stale && button(t.retry, load)]);
    refresh.replaceChildren();
    if (stale) add(refresh, [note("warn", t.stale), button(t.retry, load)]);
    if (view.empty) {
      screen.replaceChildren();
      if (dialog.open) dialog.close();
      return;
    }
    screen.replaceChildren(resultSection(view), tradesSection(view), modelsSection(view), recordingSection(view, stale), aboutSection(view));
  }

  let shown = null;
  async function load() {
    if (state.busy) return;
    state.busy = true;
    try {
      const data = await transport.quantBoard();
      const view = read(data);
      const failed = state.failed;
      Object.assign(state, { view, at: now(), failed: false });
      // An unchanged document keeps the screen as the reader left it: open rows, the scrubber, focus.
      const text = JSON.stringify(data);
      if (failed || text !== shown) render();
      shown = text;
    } catch {
      state.failed = true;
      render();
    } finally { state.busy = false; }
  }
  document.addEventListener?.("visibilitychange", () => {
    if (document.visibilityState === "visible") void load();
  });

  render();
  void load();
  return { root, dialog };
}
