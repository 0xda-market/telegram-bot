// © 2026 aiaiaiai · aiaiaiai.org
// The BTC paper experiment: a card in Trading Lab and its detail screen. Every figure comes from
// Trading Lab. This file only draws it.
import { quantCopy, reasonKey } from "./quant-board-copy.js";
import { onSight } from "./sight.js";

const STEP = 300_000;
const HOUR = 12 * STEP;
const DAY = 24 * HOUR;
const WEEK = 7 * DAY;
const SILENT = 3;
// A request lost to the network, a timeout or a server error is asked again before the card gives up:
// after these waits, but not once it has taken this long.
const RETRY_AFTER = [2_000, 5_000];
const RETRY_WITHIN = 20_000;
const SAVED = "0xda-market:quant";
const SVG = "http://www.w3.org/2000/svg";
// Every drawing is as wide as a card on a 390 px phone and scales with the card.
const WIDTH = 334;
const ICONS = {
  up: "M7 11.5v-9M3.2 6.2 7 2.4l3.8 3.8", down: "M7 2.5v9M3.2 7.8 7 11.6l3.8-3.8",
  within: "M3 6.2c1.3-1.6 2.7-1.6 4 0s2.7 1.6 4 0M3 9.8c1.3-1.6 2.7-1.6 4 0s2.7 1.6 4 0",
  early: "M7 2a5 5 0 1 0 0 10A5 5 0 1 0 7 2M7 4.2V7l2 1.4", warn: "M7 1.9 12.7 12H1.3zM7 5.6v3M7 10.3v.1",
  off: "M2 2l10 10M4.1 9.9a4 4 0 0 1 .3-5.6M9.9 4.1a4 4 0 0 1-.4 5.7",
  done: "m2.8 7.4 2.9 2.9 5.6-6.2", next: "m5 2.5 4.5 4.5L5 11.5", back: "M9 2.5 4.5 7 9 11.5"
};
const CHIP_ICONS = { early: "early", within: "within", over: "up", above: "up", under: "down", below: "down" };
const STATUS_ICONS = { warn: "warn", bad: "warn", off: "off", done: "done" };
const VERDICTS = { "too few trades": "early", "within luck": "within", "above zero": "above", "below zero": "below" };
const TICKS = [1, 2, 5, 10, 20, 30, 50, 75, 100, 150, 200, 300, 500, 750, 1000, 1500, 2000, 5000];
const round1 = (value) => Math.round(value * 10) / 10;
const sameDay = (a, b) => new Date(a).toDateString() === new Date(b).toDateString();

export function mountQuantBoard({ document, transport, locale, host, now = () => Date.now() }) {
  const t = quantCopy(locale);
  const money = new Intl.NumberFormat(t.locale, { minimumFractionDigits: 2, maximumFractionDigits: 2 });
  const whole = new Intl.NumberFormat(t.locale, { maximumFractionDigits: 0 });
  const plain = (value) => money.format(Number(value)).replace("-", "−");
  const signed = (value) => {
    const text = plain(value);
    if (!/[1-9]/.test(text)) return text.replace("−", "");
    return Number(value) > 0 ? `+${text}` : text;
  };
  const cents = (value) => whole.format(Number(value) * 100);
  const date = (options) => {
    const format = new Intl.DateTimeFormat(t.locale, options);
    return (value) => format.format(new Date(value)).replace(/\.$/, "");
  };
  const clock = date({ hour: "2-digit", minute: "2-digit" });
  const dayName = date({ weekday: "short", day: "numeric", month: "short" });
  const weekday = date({ weekday: "short" });
  const dayMonth = date({ day: "numeric", month: "short" });
  // The clock alone means today.
  const when = (value) => sameDay(value, now()) ? clock(value)
    : `${now() - value < 6 * DAY ? weekday(value) : dayMonth(value)}, ${clock(value)}`;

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
  const label = (x, y, text, anchor = "start", kind = "") => svg("text", { x, y, "text-anchor": anchor, class: kind }, text);
  const button = (text, click, className = "trading-copy-action") => {
    const element = el("button", className, text);
    element.type = "button";
    element.addEventListener("click", click);
    return element;
  };
  const text = (value) => el("p", "", value);
  const muted = (value) => el("p", "quant-muted", value);
  const fold = (summary, ...body) => el("details", "quant-fold", el("summary", "", summary, icon("next")), el("div", "quant-fold-body", ...body));
  const chip = (kind) => el("span", `quant-chip is-${kind}`, icon(CHIP_ICONS[kind]), t.chips[kind]);
  const note = (kind, value) => el("div", `quant-note is-${kind}`, icon("warn"), text(value));
  const amount = (value, unit, kind) => el("p", kind ? `quant-amount is-${kind}` : "quant-amount", value, " ", el("span", "", unit));

  const judge = (net, luck, trades, enough) => trades < enough ? "early" : net > luck ? "over" : net < -luck ? "under" : "within";

  // What the document says, in the terms both screens use.
  function read(data, stale = false) {
    const { windows } = data;
    if (!windows.recorded) {
      const causes = new Map();
      for (const [reason, count] of Object.entries(data.rejected_reasons || {})) causes.set(reasonKey(reason), (causes.get(reasonKey(reason)) || 0) + count);
      return { empty: true, data, rejected: windows.rejected || 0, causes: [...causes].sort((a, b) => b[1] - a[1]) };
    }
    const main = data.models[data.main];
    const { luck, trades } = main;
    const net = Number(main.net_pnl);
    const first = Date.parse(windows.first);
    const due = first + (windows.due - 1) * STEP;
    const ends = Date.parse(data.week.ends_at);
    const from = ends - WEEK;
    const day = Math.min(7, Math.floor((due - from) / DAY) + 1);
    // What an average trade has cost, fee included. With less than that left only cheap trades go through.
    const cost = trades ? (data.shares * main.wins - net) / trades : 0;
    const broke = Number(data.start_balance) + net < cost;
    const kind = judge(net, luck, trades, data.min_trades);
    const scored = data.complete === true && !stale;
    const latest = data.weeks.at(-1);
    const week = scored && latest?.trades === trades ? latest : null;
    const finished = week ? { number: week.number, net: Number(week.net_pnl), luck: week.luck, trades: week.trades, kind: VERDICTS[week.verdict] || "early" } : null;
    return {
      data, main, net, luck, trades, first, due, ends, from, day, cost, broke, scored, finished,
      // Until the next trade the state now is that verdict too.
      kind: finished?.kind || kind,
      last: Date.parse(windows.last), elapsed: windows.due * STEP / DAY,
      // A gap means nothing until the service has scored everything the recorder finished.
      silent: data.complete && windows.lost_in_a_row >= SILENT
    };
  }

  const status = (kind, value) => el("span", `quant-status is-${kind}`, kind === "ok" ? el("i") : icon(STATUS_ICONS[kind]), value);
  const head = (title, state) => el("div", "quant-head", el("h3", "", title), state);

  // The state of the recording itself, or nothing when it simply goes on.
  function trouble(view, stale) {
    if (stale) return status("off", t.staleAt(when(stale)));
    if (!view.data.complete) return status("ok", t.counting);
    if (view.empty) return status(view.rejected ? "bad" : "off", t.noRecords);
    return view.silent && status("warn", t.silentSince(when(view.last + STEP)));
  }

  // `count` equal parts, filled up to `value`.
  function bar(value, count, kind) {
    const parts = el("div", `quant-bar is-${kind}`, ...Array.from({ length: count }, (_, index) => {
      const fill = el("i");
      fill.style.width = `${Math.round(Math.max(0, Math.min(1, value - index)) * 100)}%`;
      return el("span", "", fill);
    }));
    parts.setAttribute("aria-hidden", "true");
    return parts;
  }

  // The reach of luck around zero, and the result as a dot. `domain` draws the small one of a model.
  function scale(net, luck, kind, domain) {
    const reach = domain || Math.max(1, Math.abs(net) <= luck ? luck * 1.35 : Math.abs(net) * 1.12);
    const x = (value) => round1(8 + (value + reach) / (2 * reach) * 318);
    const [left, right, zero] = [x(-luck), x(luck), x(0)];
    const zone = (y, height, rx) => svg("rect", { x: left, y, width: round1(right - left), height, rx, class: "quant-zone" });
    const drawing = svg("svg", { class: `quant-scale is-${kind}`, viewBox: `0 0 ${WIDTH} ${domain ? 20 : 52}`, role: "img", "aria-label": t.scale(whole.format(luck), signed(net)) });
    if (domain) return add(drawing, [zone(2, 16, 5), line(zero, 0, zero, 20, "quant-middle"), svg("circle", { cx: x(net), cy: 10, r: 6, class: "quant-dot" })]);
    const room = right - left;
    return add(drawing, [
      line(0, 18, WIDTH, 18, "quant-axis"), zone(4, 28, 6), line(zero, 4, zero, 32, "quant-middle"),
      room > 190 && label(net >= 0 ? left + 10 : right - 10, 22, t.luckZone, net >= 0 ? "start" : "end"),
      svg("circle", { cx: x(net), cy: 18, r: 8, class: "quant-dot" }),
      // A narrow zone has no room for three labels.
      label(left, 48, `−${whole.format(luck)}`, room > 60 ? "start" : "end"), room > 110 && label(zero, 48, "0", "middle", "quant-faint"),
      label(right, 48, `+${whole.format(luck)}`, room > 60 ? "end" : "start")
    ]);
  }

  // ---- Card -------------------------------------------------------------------------------
  const span = (days) => days < 1 ? t.hours(Math.max(1, Math.round(days * 24))) : t.days(Math.round(days));
  const duration = (days) => days < 14 ? t.days(Math.ceil(days)) : days < 60 ? t.weeks(Math.round(days / 7)) : days < 730 ? t.months(Math.round(days / 30.4)) : t.years(Math.round(days / 365));
  const hero = (...children) => el("div", "quant-hero", ...children);
  const progress = (days, left, right) => el("div", "quant-progress", bar(days, 7, "days"), el("p", "", el("span", "", left), el("span", "", right)));
  const cause = (view) => note("bad", t.cause(view.causes[0][0], view.causes.length === 1));

  function cardStatus(view, stale) {
    return trouble(view, stale) || (view.broke ? status("bad", t.brokeStatus)
      : view.finished ? status("done", t.weekDone(view.finished.number)) : status("ok", t.running));
  }

  function figures(view, stale) {
    const { data, finished } = view;
    if (view.empty) return hero(amount("0", t.windowsRecorded), muted(view.rejected ? t.rejected(t.windows(view.rejected)) : t.waiting));
    if (view.kind === "early" && !finished) {
      return [hero(amount(t.of(view.trades, data.min_trades), t.tradesUnit), muted(t.untilVerdict)), bar(view.trades, data.min_trades, stale ? "off" : "trades")];
    }
    const { net, luck, trades, kind } = finished || view;
    return [hero(amount(signed(net), "USDT", !stale && kind), muted(t.stake(whole.format(data.start_balance), finished ? t.weeks(finished.number) : span(view.elapsed), t.trades(trades)))),
      scale(net, luck, stale ? "off" : kind)];
  }

  function meaning(view) {
    if (!view.data.complete) return t.countingText;
    if (view.finished) return t.verdicts[view.finished.kind](view.finished.number + 1);
    if (view.broke) return t.broke;
    if (!view.trades) return t.noTrades;
    if (view.kind === "early") return t.early(signed(view.net));
    if (view.kind === "within") return t.within(whole.format(view.luck));
    return t.outside(t.weekday(view.ends), view.kind === "over", view.data.week.number === 1);
  }

  function cardBody(view, stale) {
    if (stale) return [figures(view, stale), text(t.stale), state.reason && muted(state.reason), button(t.retry, load)];
    if (view.empty) {
      return [figures(view), view.data.complete ? view.causes.length > 0 && cause(view) : text(t.countingText), progress(0, t.notStarted, t.fromFirst)];
    }
    const { data: { windows, gaps, week }, finished, scored, silent } = view;
    return [figures(view),
      (finished || !silent) && el("div", "quant-verdict", scored && chip(view.kind), text(meaning(view))),
      silent && note("warn", t.silent(t.windows(windows.lost_in_a_row), reasonKey(gaps.at(-1)?.reason))),
      finished ? progress(7, t.fullWeek, t.nextWeek(week.number))
        : progress((view.due + STEP - view.from) / DAY, t.day(view.day), t.ends(week.number, dayName(view.ends)))];
  }

  // The shape of a loaded card, so nothing jumps when the figures arrive.
  function skeleton(title) {
    const bones = (kind, count) => el("div", `quant-bones is-${kind}`, ...Array.from({ length: count }, () => el("i")));
    const waiting = el("i", "quant-bone");
    waiting.setAttribute("role", "img");
    waiting.setAttribute("aria-label", t.loading);
    return [head(title, waiting), bones("hero", 2), bones("scale", 1), bones("verdict", 3), bones("progress", 2)];
  }

  // ---- Detail screen ----------------------------------------------------------------------
  const section = (kind, ...children) => el("section", `trading-leaders quant-section is-${kind}`, ...children);

  // One sample an hour, on the hour, and the state now. Trading Lab gives the last trade of each hour.
  function samples(view) {
    const curve = view.data.curve.map(([time, net, luck, trades]) => ({ start: Date.parse(time), net: Number(net), luck, trades }));
    const list = [{ time: view.first, net: 0, luck: 0, trades: 0 }];
    const end = view.due + STEP;
    for (let time = Math.floor(view.first / HOUR + 1) * HOUR, index = -1; time < end; time += HOUR) {
      while (curve[index + 1]?.start < time) index++;
      list.push({ ...(curve[index] || list[0]), time });
    }
    return [...list, { time: end, net: view.net, luck: view.luck, trades: view.trades }];
  }

  function chart(view, all, onPoint) {
    const end = all.at(-1);
    const ahead = (time) => view.luck * Math.sqrt((time - view.first) / (end.time - view.first));
    const reach = Math.max(1, ahead(view.ends), ...all.map((point) => Math.abs(point.net))) * 1.234;
    const tick = TICKS.findLast((value) => value <= reach * 0.9) || 1;
    // The frame gives way to a tick of three or four digits.
    const [x0, x1, y0, y1] = [16 + 7 * Math.max(2, String(tick).length), 330, 8, 190];
    const x = (time) => round1(x0 + (x1 - x0) * (time - view.first) / (view.ends - view.first));
    const y = (value) => round1(y0 + (y1 - y0) * (reach - value) / (2 * reach));
    const path = (list) => `M${list.map((point) => point.join(" ")).join("L")}`;
    const edge = (list, side) => list.map(([time, luck]) => [x(time), y(side * luck)]);
    const past = all.map((point) => [point.time, point.luck]);
    const future = Array.from({ length: 17 }, (_, index) => end.time + (view.ends - end.time) * index / 16).map((time) => [time, ahead(time)]);
    const area = (list) => `${path([...edge(list, 1), ...edge(list, -1).reverse()])}Z`;
    const track = all.map((point) => [x(point.time), y(point.net)]);
    const drawing = svg("svg", { class: `quant-chart is-${view.kind}`, viewBox: `0 0 ${WIDTH} 216`, "aria-hidden": "true" });

    for (const value of [tick, 0, -tick]) {
      drawing.append(line(x0, y(value), x1, y(value), value ? "quant-grid" : "quant-grid is-zero"),
        label(x0 - 6, y(value) + 4, value > 0 ? `+${value}` : String(value).replace("-", "−"), "end", "quant-small"));
    }
    const { number } = view.data.week;
    const midnight = new Date(view.first);
    midnight.setHours(24, 0, 0, 0);
    const [start, length] = number === 1 ? [midnight.getTime(), DAY] : [view.first, WEEK];
    for (let time = start, index = 1; time + length <= view.ends; time += length, index++) {
      if (time > view.first) drawing.append(line(x(time), y1, x(time), y1 + 4, "quant-grid is-zero"));
      if (number <= 12) drawing.append(label(x(time + length / 2), y1 + 17, number === 1 ? weekday(time + length / 2) : number <= 4 ? t.weekRow(index) : String(index), "middle", "quant-small"));
    }
    if (view.luck) add(drawing, [svg("path", { d: area(future), class: "quant-zone is-ahead" }), svg("path", { d: path(edge(future, 1)) + path(edge(future, -1)), class: "quant-ahead" }),
      svg("path", { d: area(past), class: "quant-zone" })]);

    // Words that would touch the zone's edge, the line or the frame move to the next height or are left out.
    const crossed = (list, left, right, top, bottom) => list.some(([ax, ay], index) => {
      const [bx, by] = list[index + 1] || [ax, ay];
      return ax <= right && bx >= left && Math.min(ay, by) <= bottom && Math.max(ay, by) >= top;
    });
    const words = (value, at, anchor, heights) => {
      const width = value.length * 6.6;
      const left = anchor === "end" ? at - width : at;
      const height = heights.find((base) => base - 11 >= y0 - 2 && base + 4 <= y1 + 2
        && [edge([...past, ...future], 1), edge([...past, ...future], -1), track].every((list) => !crossed(list, left, left + width, base - 11, base + 4)));
      if (view.luck && height) drawing.append(label(at, height, value, anchor));
    };
    const [side, far] = [x0 + (x1 - x0) / 28, x0 + (x1 - x0) * 41 / 42];
    if (view.scored) words(t.better, round1(side), "start", [y(tick) + 16, y(tick) - 8]);
    if (view.scored) words(t.worse, round1(side), "start", [y(-tick) - 8, y(-tick) + 16]);
    words(t.luckZone, round1(far), "end", view.net < 0 ? [y(0) - 12, y(0) + 20.5] : [y(0) + 20.5, y(0) - 12]);

    const cursor = line(x(end.time), y0, x(end.time), y1, "quant-cursor");
    const dot = svg("circle", { r: 6, class: "quant-dot" });
    drawing.append(svg("path", { d: path(track), class: "quant-line" }), cursor, dot);

    // The keyboard and screen readers move this invisible slider. A finger or a mouse is read from
    // the plot itself, because iOS moves a native slider only by its thumb.
    const range = el("input", "quant-scrub");
    Object.assign(range, { type: "range", min: "0", max: String(all.length - 1), step: "1" });
    range.setAttribute("aria-label", t.chart);
    const plot = el("div", "quant-plot", drawing, range);
    function show(index) {
      const point = all[index];
      const latest = index === all.length - 1;
      const [cx, cy] = track[index];
      dot.setAttribute("cx", cx);
      dot.setAttribute("cy", cy);
      cursor.setAttribute("x1", cx);
      cursor.setAttribute("x2", cx);
      cursor.setAttribute("visibility", latest ? "hidden" : "visible");
      range.value = String(index);
      range.setAttribute("aria-valuetext", `${dayName(point.time)}, ${clock(point.time)}: ${signed(point.net)} USDT, ${t.trades(point.trades)}`);
      onPoint(point, latest);
    }
    const leave = () => show(all.length - 1);
    const follow = ({ clientX }) => {
      const box = plot.getBoundingClientRect();
      const time = view.first + ((clientX - box.left) / box.width * WIDTH - x0) / (x1 - x0) * (view.ends - view.first);
      const index = all.findIndex((point) => point.time >= time);
      show(index < 0 ? all.length - 1 : index);
    };
    range.addEventListener("input", () => show(Number(range.value)));
    range.addEventListener("blur", leave);
    for (const name of ["pointerdown", "pointermove"]) plot.addEventListener(name, follow);
    // Lifting a finger and a scroll taking over end with this event too.
    plot.addEventListener("pointerleave", leave);
    leave();
    return plot;
  }

  function dayFold(all) {
    const days = new Map();
    // A sample on the hour closes the hour before it.
    for (const point of all.slice(1)) days.set(dayName(point.time - 1), point);
    const cell = (tag, scope, value) => {
      const element = el(tag, "", value);
      if (scope) element.scope = scope;
      return element;
    };
    let before = all[0];
    const rows = [...days].map(([name, point]) => {
      const row = el("tr", "", cell("th", "row", name), cell("td", "", whole.format(point.trades - before.trades)), cell("td", "", signed(point.net - before.net)), cell("td", "", signed(point.net)));
      before = point;
      return row;
    });
    return fold(rows.length > 14 ? t.lastDays(14) : t.byDay,
      el("table", "quant-table", el("thead", "", el("tr", "", ...[t.dayColumn, t.tradesColumn, t.dayNet, t.total].map((value) => cell("th", "col", value)))), el("tbody", "", ...rows.slice(-14))));
  }

  function resultSection(view) {
    const { data, net, luck, kind, scored } = view;
    const all = samples(view);
    const caption = muted("");
    const verdict = el("span", "quant-chips");
    const value = el("p", "quant-amount is-large");
    const under = muted("");
    const plot = chart(view, all, (point, latest) => {
      const at = latest ? kind : judge(point.net, point.luck, point.trades, data.min_trades);
      caption.textContent = latest ? t.earned : `${dayName(point.time)}, ${clock(point.time)}`;
      if (scored) verdict.replaceChildren(chip(at));
      value.className = `quant-amount is-large is-${at}`;
      value.replaceChildren(signed(point.net), " ", el("span", "", "USDT"));
      under.textContent = t.stakeShort(whole.format(data.start_balance), t.trades(point.trades), whole.format(point.luck));
    });
    const week = scored && data.weeks.at(-1);
    // The reach of luck grows with the square root of the trades, a steady result with their number.
    const wait = kind === "within" && net > 0 ? view.elapsed * ((luck / net) ** 2 - 1) : 0;
    const weekLine = ({ number, verdict: result }) => t.verdictOf(number, t.chips[VERDICTS[result] || "early"]);
    const weekRow = ({ number, net_pnl: result, verdict: end }) => el("div", "quant-head", el("span", "", t.weekRow(number), " · ", signed(result)), chip(VERDICTS[end] || "early"));
    return section("result", el("div", "quant-hero", el("div", "quant-head", caption, verdict), value, under), plot,
      el("div", "quant-text", el("p", "quant-strong", !scored ? (data.complete ? t.noVerdict : t.counting) : week ? weekLine(week) : t.noVerdict),
        scored && view.trades > 0 && text(t.withoutEdge(t.tradesFor(view.trades), whole.format(luck), Math.abs(net) <= luck)),
        scored && muted(t.weekly(t.weekday(view.ends))),
        scored && wait > 0 && wait < 3650 && muted(t.pace(signed(net / view.trades), duration(wait)))),
      el("div", "", scored && data.weeks.length > 0 && fold(t.pastWeeks, ...data.weeks.map(weekRow).reverse()), dayFold(all)));
  }

  function trade(view, row) {
    const { shares, min_edge: threshold } = view.data;
    const start = Date.parse(row.start);
    const won = row.side === row.outcome;
    const chance = Number(row.p_up);
    const odds = row.side === "up" ? chance : 1 - chance;
    const price = cents(row.price);
    const side = el("span", "quant-side", icon(row.side));
    return el("details", "quant-fold quant-trade",
      el("summary", "", side, el("span", "quant-trade-name", el("b", "", t.sideAt(row.side, price)), el("small", "", `${when(start)}–${clock(start + STEP)}`)),
        el("b", won ? "is-gain" : "is-loss", signed(row.pnl)), icon("next")),
      el("div", "quant-fold-body",
        muted(t.story(odds > 0.99 ? t.over99 : whole.format(odds * 100), t[row.side], price, cents(threshold), whole.format(shares), plain(row.price * shares), plain(row.fee))),
        text(t.finish(row.outcome === "up", won, plain(shares), signed(row.pnl)))));
  }

  function tradesSection(view) {
    const { data, main, trades } = view;
    if (!trades) return section("trades", el("h3", "", t.tradesTitle), muted(t.noTrades));
    const figure = (value, caption) => el("div", "", el("p", "quant-figure", value), el("p", "quant-caption", caption));
    const share = main.wins / trades;
    const [near, wins] = t.fractions.reduce((best, item) => Math.abs(item[0] - share) < Math.abs(best[0] - share) ? item : best);
    const more = (rows) => rows.length > 0 && fold(t.more(Math.min(10, rows.length)), ...rows.slice(0, 10).map((row) => trade(view, row)), more(rows.slice(10)));
    const rows = data.trades.slice(0, 5).map((row) => trade(view, row));
    // One open row shows what every other row keeps inside.
    rows[0].open = true;
    return section("trades", el("h3", "", t.tradesTitle),
      el("div", "quant-figures", figure(t.wonOf(main.wins, trades), t.won), figure(whole.format(main.break_even_wins), t.breakEven)),
      text(t.cost(cents(view.cost / data.shares), view.net <= view.luck && Math.abs(near - share) < 0.035 && wins)),
      el("div", "", ...rows, more(data.trades.slice(5))));
  }

  function modelsSection(view) {
    const { models, main } = view.data;
    const names = [...new Set([main, ...Object.keys(t.models), ...Object.keys(models)])].filter((name) => models[name]);
    const domain = Math.max(1, ...names.map((name) => Math.max(models[name].luck, Math.abs(models[name].net_pnl)))) * 1.217;
    const title = (name) => t.models[name]?.[0] || name;
    return section("models", el("h3", "", t.modelsTitle), muted(t.modelsHint),
      el("div", "", ...names.map((name) => {
        const { net_pnl: net, luck, trades } = models[name];
        return el("div", "quant-model", el("p", "", el("b", "", name === main ? `${title(name)} · ${t.main}` : title(name)), el("b", "", signed(net))),
          scale(Number(net), luck, name === main ? "within" : "off", domain), el("p", "quant-caption", t.modelNote(t.trades(trades), whole.format(luck))));
      }),
      fold(t.modelsDiffer, ...names.filter((name) => t.models[name]).map((name) => el("p", "quant-muted", el("b", "", title(name)), ` ${t.models[name][1]}.`)))));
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
    return svg("svg", { class: "quant-map", viewBox: `0 0 ${WIDTH} ${20 + rows.length * 16}`, role: "img", "aria-label": t.map(t.windows(lost)) },
      ...[0, 6, 12, 18].map((hour) => label(round1(28 + hour * 12.6), 11, `${hour}:00`, "start", "quant-small")),
      ...rows.map((row, index) => label(0, 30 + index * 16, row.name, "start", "quant-small")),
      svg("path", { d: paths.track, class: "quant-track" }), svg("path", { d: paths.fill, class: "quant-recorded" }), svg("path", { d: paths.warn, class: "quant-missed" }));
  }

  const missedRow = (title, reason, count) => el("div", "quant-gap", el("p", "", title, reason && el("small", "", reason)), el("span", "", t.windows(count)));

  function recordingSection(view, stale) {
    const { complete, windows, gaps } = view.data;
    const scattered = new Map();
    for (const { windows: count, reason } of gaps.filter((gap) => gap.windows < SILENT)) scattered.set(reasonKey(reason), (scattered.get(reasonKey(reason)) || 0) + count);
    const long = gaps.filter((gap) => gap.windows >= SILENT).slice(-5).reverse();
    return section("recording", head(t.recording, trouble(view, stale) || status("ok", t.runningUntil(when(view.last + STEP)))),
      text(t.recorded(windows.recorded, windows.due)),
      complete && [hourMap(view, gaps.reduce((sum, gap) => sum + gap.windows, 0)),
        el("p", "quant-legend", ...["recorded", "missed", "ahead"].map((kind, index) => el("span", "", el("i", `is-${kind}`), t.legend[index]))),
        gaps.length > 0 && el("div", "",
          ...long.map(({ from, windows: count, reason }) => {
            const start = Date.parse(from);
            return missedRow(`${weekday(start)}, ${clock(start)}–${clock(start + count * STEP)}`, t.reasons[reasonKey(reason)][1], count);
          }),
          ...[...scattered].sort((a, b) => b[1] - a[1]).map(([key, count]) => missedRow(t.scattered, t.reasons[key][1], count)))]);
  }

  // Before the first recorded window the screen has only the reasons to show.
  const emptySection = (view, stale) => section("recording", head(t.recording, trouble(view, stale)),
    text(`${view.rejected ? t.rejected(t.windows(view.rejected)) : t.waiting}.`.replace(/^./, (letter) => letter.toUpperCase())),
    view.causes.length > 0 && cause(view),
    view.causes.length > 1 && el("div", "", ...view.causes.map(([key, count]) => missedRow(t.reasons[key][1].replace(/^./, (letter) => letter.toUpperCase()), null, count))));

  function aboutSection({ data: { min_edge: threshold, shares, windows } }) {
    const real = fold(t.notReal, ...t.limits(windows.mismatches || 0, windows.recorded, whole.format(shares)).map(([name, value]) => el("p", "", el("b", "", name), ` ${value}`)));
    real.open = true;
    return section("about", fold(t.how, el("ol", "quant-steps", ...t.steps(cents(threshold), whole.format(shares)).map((value) => el("li", "", value)))), real);
  }

  // ---- State ------------------------------------------------------------------------------
  const state = { view: null, at: null, failed: false, reason: null, busy: false, saving: false, choices: 0 };
  const root = el("section", "trading-leaders quant-card");
  const dialog = el("dialog", "quant-dialog");
  const screen = el("div", "quant-screen");
  const refresh = el("div", "quant-refresh");
  refresh.setAttribute("role", "status");
  dialog.setAttribute("aria-label", t.title);
  dialog.tabIndex = -1;
  dialog.append(el("div", "quant-page",
    el("header", "trading-header", button([icon("back"), t.trading], () => dialog.close(), "quant-back"), el("h2", "", t.title), el("p", "", t.subtitle)), refresh, screen));

  // Whether the bot writes about the recording. This section outlives a redrawing of the screen, so a
  // press that is still on its way keeps its place.
  const toggle = button(el("span", "", el("i")), flip, "quant-switch");
  toggle.setAttribute("role", "switch");
  toggle.setAttribute("aria-label", t.chat);
  const chatStatus = el("p", "quant-caption");
  chatStatus.setAttribute("role", "status");
  const chatSection = section("chat", el("div", "quant-chat", el("div", "", el("p", "", el("b", "", t.chat)), el("p", "quant-caption", t.chatText)), toggle), chatStatus);

  function choose(alerts) {
    // A denied answer may have cleared the screen while the choice was on its way.
    if (!state.view) return;
    const { data } = state.view;
    data.alerts = alerts;
    state.choices++;
    toggle.setAttribute("aria-checked", String(alerts));
    shown = JSON.stringify(data);
  }

  async function flip() {
    if (state.saving || !state.view) return;
    const access = generation;
    const { alerts } = state.view.data;
    state.saving = true;
    host?.selectionFeedback?.();
    chatStatus.textContent = "";
    choose(!alerts);
    try {
      const result = await transport.setQuantAlerts(!alerts);
      if (access === generation) choose(result.enabled);
    } catch (error) {
      console.error("[0xda-market quant]", error);
      if (access !== generation) return;
      if (error?.httpStatus === 401 || error?.httpStatus === 403) return deny();
      choose(alerts);
      chatStatus.textContent = t.chatFailed;
    } finally { state.saving = false; }
  }

  let hideBack = null;
  function open() {
    if (dialog.open) return;
    dialog.showModal();
    // Without a press before it, the browser would ring the first button.
    dialog.focus();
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
    for (const place of [root, screen]) place.setAttribute("aria-busy", String(!view && !failed));
    root.replaceChildren();
    // A button in the chat opens the screen before the first answer.
    refresh.replaceChildren(...(failed ? [note("warn", view ? t.stale : t.unavailable), ...(state.reason ? [muted(state.reason)] : []), button(t.retry, load)] : []));
    if (!view) {
      screen.replaceChildren(...(failed ? [] : [section("result", ...skeleton(t.earned))]));
      return void add(root, failed ? [head(t.title), text(t.unavailable), state.reason && muted(state.reason), button(t.retry, load)] : skeleton(t.title));
    }
    add(root, [head(stale ? t.title : button([t.title, icon("next")], open, "quant-open"), cardStatus(view, stale)), ...cardBody(view, stale)]);
    const { alerts } = view.data;
    toggle.setAttribute("aria-checked", String(alerts));
    screen.replaceChildren(...(view.empty ? [emptySection(view, stale)] : [resultSection(view), tradesSection(view), modelsSection(view), recordingSection(view, stale)]),
      ...(typeof alerts === "boolean" && !view.empty ? [chatSection] : []), aboutSection(view));
  }

  // Remove the old shared admin snapshot. Only this mount holds a fallback.
  try { globalThis.localStorage?.removeItem(SAVED); } catch { /* Storage may be disabled. */ }

  let shown = null;
  let generation = 0;
  let cancelRetry;
  function deny() {
    // Neither a pending refresh nor its offline fallback may restore revoked data.
    generation++;
    cancelRetry?.();
    shown = null;
    Object.assign(state, { view: null, at: null, failed: true, reason: null });
    screen.replaceChildren();
    refresh.replaceChildren();
    if (dialog.open) dialog.close();
    render();
  }

  // What went wrong on the way here, in a word a screenshot can carry; nothing for other errors.
  const lost = (error) => error?.code === "request_timeout" ? "timeout" : error?.httpStatus >= 500 ? `HTTP ${error.httpStatus}`
    : error instanceof TypeError ? "network" : null;

  const skipped = Symbol("hidden or revoked");
  async function ask(access) {
    let lastFailure;
    const deadline = now() + RETRY_WITHIN;
    for (let attempt = 0; ; attempt++) {
      try {
        // Other reads may be ahead of this one. Check again at the front of the queue.
        return await transport.quantBoard(() => {
          if (access !== generation || !looked()) throw skipped;
          if (attempt && now() >= deadline) throw lastFailure;
        });
      } catch (error) {
        if (error === skipped) throw error;
        const reason = lost(error);
        if (reason) error.reason = reason;
        lastFailure = error;
        const delay = RETRY_AFTER[attempt];
        if (!reason || delay === undefined || access !== generation || now() + delay >= deadline) throw error;
        await new Promise((resolve) => {
          const timer = setTimeout(resolve, delay);
          cancelRetry = () => { clearTimeout(timer); resolve(); };
        });
        cancelRetry = null;
        // A suspended WebView can resume long after the scheduled retry.
        if (access !== generation || !looked()) throw skipped;
        if (now() >= deadline) throw error;
      }
    }
  }

  async function load() {
    if (state.busy) return;
    state.busy = true;
    const access = generation;
    const { view, at, failed, choices } = state;
    try {
      const data = await ask(access);
      if (access !== generation) return;
      // A press of the switch while this answer was on its way is newer than the answer.
      if (state.view && (state.saving || state.choices !== choices)) data.alerts = state.view.data.alerts;
      Object.assign(state, { view: read(data), at: now(), failed: false, reason: null });
      // An unchanged document keeps the screen as the reader left it: open rows, the slider, focus.
      const current = JSON.stringify(data);
      if (failed || current !== shown) render();
      shown = current;
    } catch (error) {
      if (error === skipped) return;
      // No answer, or a document this version cannot draw. The reader sees the last good state.
      console.error("[0xda-market quant]", error);
      if (access !== generation) return;
      if (error?.httpStatus === 401 || error?.httpStatus === 403) return deny();
      Object.assign(state, { view: view ? read(view.data, true) : null, at, failed: true, reason: error?.reason || null });
      render();
    } finally {
      state.busy = false;
      schedule();
    }
  }
  // Nobody reads a card in another tab or below the fold; it catches up when it is back in sight.
  const looked = () => document.visibilityState === "visible" && (sight?.seen() || dialog.open);
  let timer;
  function schedule() {
    clearTimeout(timer);
    if (document.visibilityState !== "visible") return;
    timer = setTimeout(() => {
      if (looked() && root.isConnected) void load();
    }, STEP);
    timer.unref?.();
  }
  document.addEventListener?.("visibilitychange", () => {
    clearTimeout(timer);
    if (looked()) void load();
  });

  render();
  let sight = null;
  sight = onSight(root, () => {
    if (document.visibilityState === "visible" && (state.failed || !state.at || now() - state.at >= STEP)) void load();
  });
  return { root, dialog, open };
}
