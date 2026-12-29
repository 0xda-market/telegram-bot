// © 2026 aiaiaiai · aiaiaiai.org
// Text of the BTC paper experiment. Product strings keep their own language.
const plural = (locale, forms) => {
  const rules = new Intl.PluralRules(locale);
  return (n) => `${new Intl.NumberFormat(locale).format(n)} ${forms[rules.select(n)] ?? forms.other}`;
};

const uk = {
  locale: "uk-UA", title: "BTC · 5 хвилин", trading: "Трейдинг", back: "Назад",
  subtitle: "Паперові угоди на справжніх цінах. Жодної реальної заявки.",
  trades: plural("uk", { one: "угода", few: "угоди", many: "угод", other: "угоди" }),
  windows: plural("uk", { one: "вікно", few: "вікна", many: "вікон", other: "вікна" }),
  days: plural("uk", { one: "день", few: "дні", many: "днів", other: "дня" }),
  hours: plural("uk", { one: "годину", few: "години", many: "годин", other: "години" }),
  weeks: plural("uk", { one: "тиждень", few: "тижні", many: "тижнів", other: "тижня" }),
  loading: "Завантаження", retry: "Спробувати ще раз", unavailable: "Дані тимчасово недоступні.",
  stale: "Не вдалося оновити. Це останній отриманий стан, сам запис триває окремо.",
  staleAt: (time) => `Дані на ${time}`,
  running: "Запис іде", counting: "Дораховуємо запис", silentSince: (time) => `Мовчить із ${time}`,
  noRecords: "Записів немає", brokeStatus: "Гроші закінчилися", weekDone: (n) => `Тиждень ${n} записано`,
  of: (n, all) => `${n} із ${all}`, tradesUnit: "угод", untilVerdict: "до першого висновку",
  // "за тиждень", not "за 1 тиждень".
  stake: (start, span, trades) => `зі ${start} USDT за ${span.replace(/^1 /, "")}, ${trades}`,
  stakeShort: (start, trades, luck) => `зі ${start} USDT · ${trades} · везіння ±${luck}`,
  chips: { early: "Ще рано судити", within: "У межах везіння", over: "Поки вище зони", under: "Поки нижче зони", above: "Вище за везіння", below: "Нижче за везіння" },
  early: (net) => `Поки що ${net} USDT, але за такої кількості угод це ще шум.`,
  within: (luck) => `Сама удача за стільки ж угод зазвичай дає від −${luck} до +${luck}. Висновку ще немає.`,
  outside: "Посеред тижня лінія може вискочити із зони й без жодної переваги. Судимо, коли тиждень добіжить.",
  weekEarly: "За тиждень набралося замало угод для висновку. Запис триває, рахунок не обнуляється.",
  weekWithin: "За тиждень модель не відрізнилася від угадування. Запис триває, рахунок не обнуляється.",
  weekAbove: "Удачею це вже важко пояснити. Тепер наступний тиждень має повторити результат.",
  weekBelow: "Удачею такий мінус не пояснити: модель програє ринку.",
  broke: "Паперових грошей майже не лишилося, тож на більшість нових угод уже не вистачає.",
  silent: (lost, reason) => `Пропущено поспіль: ${lost}${reason ? `. Причина: ${reason}` : ""}. Збирач пробує знову щоп’ять хвилин.`,
  rejected: (count, reason) => `Відхилено від початку запису: ${count}. Найчастіша причина: ${reason}.`,
  nothingYet: "Перше вікно ще не записано.", countingText: "Числа ще зростуть: сервіс дораховує вже записані вікна.",
  day: (n) => `День ${n} із 7`, weekDay: (week, n) => `Тиждень ${week}, день ${n} із 7`, ends: (date) => `підсумок у ${date}`,
  luckZone: "зона везіння", scale: (luck, net) => `Шкала везіння: зона від −${luck} до +${luck} USDT, результат ${net} USDT`,
  earned: "Скільки б ви заробили", chart: "Результат у часі", better: "тут уже перевага", worse: "тут модель програє",
  noVerdict: "Висновку ще немає",
  withoutEdge: (luck, inside) => `Навіть без жодної переваги за стільки угод зазвичай виходить від −${luck} до +${luck} USDT. ${inside ? "Цей результат усередині." : "Цей результат поза зоною."}`,
  weekly: (date) => `Судимо раз на тиждень, наступного разу в ${date}: до того лінія може вискочити із зони й випадково.`,
  pace: (weeks) => `Якщо нинішній темп збережеться, перевага стала б видною приблизно через ${weeks}.`,
  verdicts: "Підсумки тижнів", weekRow: (n) => `Тиждень ${n}`,
  byDay: "По днях", dayColumn: "День", tradesColumn: "Угод", dayNet: "За день", total: "Разом",
  tradesTitle: "Угоди", won: "виграно", wonOf: (wins, n) => `${wins} з ${n}`, breakEven: "треба, щоб вийти в нуль",
  cost: (cents, latest) => `Частка коштує в середньому ${cents} ¢${latest ? " (за останніми угодами)" : ""}, а платить 1 USDT. Тому частий виграш ще не заробіток.`,
  up: "вгору", down: "вниз", sideAt: (side, cents) => `${side === "up" ? "Вгору" : "Вниз"} по ${cents} ¢`, over99: "понад 99",
  story: (percent, side, cents, edge, shares, cost, fee) => `Модель давала ${percent}% на «${side}», ринок просив ${cents} ¢, тобто ${cents}%. Різниця більша за поріг у ${edge} ¢, тому симуляція купила ${shares} часток за ${cost} і заплатила ${fee} комісії.`,
  finish: (up, won, paid, pnl) => `BTC закрився ${up ? "вище" : "нижче"}: ${won ? `повернулося ${paid}` : "частки згоріли"}, разом ${pnl} USDT.`,
  noTrades: "Угод ще немає.", more: (n) => `Показати ще ${n}`,
  modelsTitle: "Чотири способи рахувати", main: "головна",
  modelsHint: "Головну модель обрано до початку запису. Інакше найкраща з чотирьох знайшлася б заднім числом, а це теж везіння.",
  modelsDiffer: "Чим вони різняться",
  models: {
    kalman_twap: ["Хвилинна середня", "враховує, що ринок бере середню ціну за останню хвилину"],
    monte_carlo: ["Симуляція шляхів", "розігрує тисячі варіантів останньої хвилини"],
    kalman_bs: ["Згладжена ціна", "прибирає шум, але дивиться лише на останню мить"],
    raw: ["Остання ціна", "проста формула без поправок"]
  },
  recording: "Запис", lastWindow: (time) => `Останнє вікно ${time}`,
  recorded: (n, all) => `Записано вікон: ${n} із ${all}. У пропущених угод просто не було, тож рахунку вони не змінюють.`,
  map: (lost) => `Карта цього тижня за годинами, пропущено ${lost}`, legend: ["записано", "пропущено", "попереду"],
  scattered: "Поодинокі вікна",
  reasons: {
    feed: "не вистачило свіжих цін BTC з OKX", format: "OKX відповів незнайомим форматом", late: "ціни ринку прийшли запізно",
    market: "Polymarket не відповів", unfinished: "запис перервався до кінця вікна", other: "запис не пройшов перевірку"
  },
  how: "Як це працює",
  steps: (edge, shares) => [
    "Щоп’ять хвилин на Polymarket відкривається ринок: BTC буде вище чи нижче за п’ять хвилин.",
    "За 53 секунди до кінця модель оцінює шанси й порівнює їх із цінами ринку.",
    `Якщо різниця більша за ${edge} ¢, симуляція купує ${shares} часток за ціною, яка справді стояла на ринку, і віднімає комісію.`
  ],
  notReal: "Що тут не справжнє",
  limits: (mismatches, recorded, shares) => [
    ["Гроші.", "Жодна заявка не йде на ринок."],
    ["Ціна BTC.", `Ринок рахує за Chainlink, а запис бере OKX. Вікон, де вони розійшлися: ${mismatches} із ${recorded}.`],
    ["Обсяг.", `Перевірено лише ${shares} часток на угоду. З більшою сумою ціна була б гірша.`]
  ]
};

const en = {
  locale: "en-GB", title: "BTC · 5 minutes", trading: "Trading", back: "Back",
  subtitle: "Paper trades at real prices. No real orders.",
  trades: plural("en", { one: "trade", other: "trades" }), windows: plural("en", { one: "window", other: "windows" }),
  days: plural("en", { one: "day", other: "days" }), hours: plural("en", { one: "hour", other: "hours" }),
  weeks: plural("en", { one: "week", other: "weeks" }),
  loading: "Loading", retry: "Try again", unavailable: "Data temporarily unavailable.",
  stale: "Could not refresh. This is the last state received; the recording itself goes on separately.",
  staleAt: (time) => `Data as of ${time}`,
  running: "Recording", counting: "Still scoring", silentSince: (time) => `Silent since ${time}`,
  noRecords: "No records", brokeStatus: "Out of money", weekDone: (n) => `Week ${n} recorded`,
  of: (n, all) => `${n} of ${all}`, tradesUnit: "trades", untilVerdict: "until the first verdict",
  stake: (start, span, trades) => `on ${start} USDT in ${span}, ${trades}`,
  stakeShort: (start, trades, luck) => `on ${start} USDT · ${trades} · luck ±${luck}`,
  chips: { early: "Too early to judge", within: "Within luck", over: "Above the zone for now", under: "Below the zone for now", above: "Beyond luck", below: "Worse than luck" },
  early: (net) => `${net} USDT so far, but with this few trades it is noise.`,
  within: (luck) => `Luck alone usually gives −${luck} to +${luck} over as many trades. No verdict yet.`,
  outside: "In the middle of a week the line can leave the zone without any edge. We judge when the week ends.",
  weekEarly: "The week had too few trades for a verdict. Recording continues on the same balance.",
  weekWithin: "Over the week the model did no better than guessing. Recording continues on the same balance.",
  weekAbove: "Luck hardly explains this. Now the next week has to repeat it.",
  weekBelow: "Luck does not explain such a loss: the model loses to the market.",
  broke: "Almost no paper money is left, so most new trades cannot be paid for.",
  silent: (lost, reason) => `Missed in a row: ${lost}${reason ? `. Reason: ${reason}` : ""}. The recorder tries again every five minutes.`,
  rejected: (count, reason) => `Rejected since the start: ${count}. Most common reason: ${reason}.`,
  nothingYet: "The first window is not recorded yet.", countingText: "The numbers will still grow: the service is scoring windows already recorded.",
  day: (n) => `Day ${n} of 7`, weekDay: (week, n) => `Week ${week}, day ${n} of 7`, ends: (date) => `verdict on ${date}`,
  luckZone: "zone of luck", scale: (luck, net) => `Scale of luck: zone from −${luck} to +${luck} USDT, result ${net} USDT`,
  earned: "What you would have earned", chart: "Result over time", better: "an edge starts here", worse: "the model loses here",
  noVerdict: "No verdict yet",
  withoutEdge: (luck, inside) => `Even without any edge, this many trades usually give −${luck} to +${luck} USDT. ${inside ? "This result is inside." : "This result is outside the zone."}`,
  weekly: (date) => `We judge once a week, next on ${date}: before that the line can leave the zone by chance.`,
  pace: (weeks) => `If this pace holds, an edge would show in about ${weeks}.`,
  verdicts: "Weekly verdicts", weekRow: (n) => `Week ${n}`,
  byDay: "By day", dayColumn: "Day", tradesColumn: "Trades", dayNet: "That day", total: "Total",
  tradesTitle: "Trades", won: "won", wonOf: (wins, n) => `${wins} of ${n}`, breakEven: "needed to break even",
  cost: (cents, latest) => `A share costs ${cents} ¢ on average${latest ? " (latest trades)" : ""} and pays 1 USDT. Frequent wins alone are not a profit.`,
  up: "up", down: "down", sideAt: (side, cents) => `${side === "up" ? "Up" : "Down"} at ${cents} ¢`, over99: "over 99",
  story: (percent, side, cents, edge, shares, cost, fee) => `The model gave “${side}” ${percent}%, the market asked ${cents} ¢, that is ${cents}%. The gap was above the ${edge} ¢ threshold, so the simulation bought ${shares} shares for ${cost} and paid ${fee} in fees.`,
  finish: (up, won, paid, pnl) => `BTC closed ${up ? "higher" : "lower"}: ${won ? `${paid} came back` : "the shares expired worthless"}, ${pnl} USDT in total.`,
  noTrades: "No trades yet.", more: (n) => `Show ${n} more`,
  modelsTitle: "Four ways to count", main: "main",
  modelsHint: "The main model was chosen before recording began. Picking the best of four afterwards would be luck too.",
  modelsDiffer: "How they differ",
  models: {
    kalman_twap: ["Minute average", "knows that the market settles on the average price of the last minute"],
    monte_carlo: ["Path simulation", "plays out thousands of versions of the last minute"],
    kalman_bs: ["Smoothed price", "removes noise but looks only at the last instant"],
    raw: ["Last price", "a simple formula without corrections"]
  },
  recording: "Recording", lastWindow: (time) => `Last window ${time}`,
  recorded: (n, all) => `Windows recorded: ${n} of ${all}. A missed window simply has no trade, so it does not change the balance.`,
  map: (lost) => `Map of this week by hour, missed: ${lost}`, legend: ["recorded", "missed", "ahead"],
  scattered: "Scattered windows",
  reasons: {
    feed: "too few fresh BTC prices from OKX", format: "OKX answered in an unknown format", late: "market prices arrived too late",
    market: "Polymarket did not answer", unfinished: "recording stopped before the window ended", other: "the record failed a check"
  },
  how: "How it works",
  steps: (edge, shares) => [
    "Every five minutes Polymarket opens a market: will BTC be higher or lower in five minutes.",
    "53 seconds before the end the model estimates the odds and compares them with market prices.",
    `If the gap is above ${edge} ¢, the simulation buys ${shares} shares at a price that really stood on the market and subtracts the fee.`
  ],
  notReal: "What is not real here",
  limits: (mismatches, recorded, shares) => [
    ["Money.", "No order goes to the market."],
    ["BTC price.", `The market settles on Chainlink, the recording uses OKX. Windows where they disagreed: ${mismatches} of ${recorded}.`],
    ["Size.", `Only ${shares} shares per trade are tested. A larger sum would get a worse price.`]
  ]
};

export const quantCopy = (locale) => /^uk/i.test(locale) ? uk : en;

// Trading Lab names a reason in English with its digits replaced by N.
export function reasonKey(reason) {
  if (reason == null) return "unfinished";
  if (/^(incomplete spot|no index price|missing (or reordered|opening|closing)|relay disconnected|late tick)/.test(reason)) return "feed";
  if (/^unexpected frame/.test(reason)) return "format";
  if (/^(late book|stale book|missed capture interval|late discovery)/.test(reason)) return "late";
  if (/^(HTTP|transport|response is not JSON|invalid response)/.test(reason)) return "market";
  return "other";
}
