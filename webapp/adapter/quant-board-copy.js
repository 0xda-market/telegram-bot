// © 2026 aiaiaiai · aiaiaiai.org
// Text of the BTC paper experiment. Product strings keep their own language.
const plural = (locale, forms) => {
  const rules = new Intl.PluralRules(locale);
  return (n) => `${new Intl.NumberFormat(locale).format(n)} ${forms[rules.select(n)] ?? forms.other}`;
};

const ukNumber = (n) => new Intl.NumberFormat("uk").format(n);
const enNumber = (n) => new Intl.NumberFormat("en").format(n);

// "зі 101", "із 17", "із 30", and "з 865" after a vowel: the preposition follows the sounds around it.
function outOf(n, afterVowel = false) {
  let lead = n;
  while (lead >= 1000) lead = Math.floor(lead / 1000);
  const word = lead >= 100 && lead < 200 ? "зі" : afterVowel && !/^([67]|1[67]|[467]\d|[67]\d\d)$/.test(lead) ? "з" : "із";
  return `${word} ${ukNumber(n)}`;
}

const ukWindows = plural("uk", { one: "вікно", few: "вікна", many: "вікон", other: "вікна" });
const ukWindowsAt = plural("uk", { one: "вікні", few: "вікнах", many: "вікнах", other: "вікна" });
const ukDays = ["неділю", "понеділок", "вівторок", "середу", "четвер", "п’ятницю", "суботу"];
const ukIn = (word) => `${/^в/.test(word) ? "у" : "в"} ${word}`;

const uk = {
  locale: "uk-UA", title: "BTC · 5 хвилин", trading: "Трейдинг",
  subtitle: "Паперові угоди на справжніх цінах. Жодної реальної заявки.",
  trades: plural("uk", { one: "угода", few: "угоди", many: "угод", other: "угоди" }),
  tradesFor: plural("uk", { one: "угоду", few: "угоди", many: "угод", other: "угоди" }),
  windows: ukWindows,
  hours: plural("uk", { one: "годину", few: "години", many: "годин", other: "години" }),
  days: plural("uk", { one: "день", few: "дні", many: "днів", other: "дня" }),
  weeks: plural("uk", { one: "тиждень", few: "тижні", many: "тижнів", other: "тижня" }),
  months: plural("uk", { one: "місяць", few: "місяці", many: "місяців", other: "місяця" }),
  years: plural("uk", { one: "рік", few: "роки", many: "років", other: "року" }),
  weekday: (time) => ukDays[new Date(time).getDay()],
  loading: "Завантаження", retry: "Спробувати ще раз", unavailable: "Дані тимчасово недоступні.",
  stale: "Не вдалося оновити. Це останній збережений стан, сам запис триває окремо.",
  staleAt: (time) => `Дані на ${time}`,
  running: "Запис іде", counting: "Дораховуємо запис", silentSince: (time) => `Мовчить із ${time}`,
  noRecords: "Записів немає", brokeStatus: "Гроші закінчилися", settled: "Підсумок ясний", weekDone: (n) => `Тиждень ${n} записано`,
  of: (n, all) => `${n} ${outOf(all)}`, tradesUnit: "угод", untilVerdict: "до першого висновку",
  // "за тиждень", not "за 1 тиждень".
  stake: (start, span, trades) => `зі ${start} USDT за ${span.replace(/^1 /, "")}, ${trades}`,
  stakeShort: (start, trades, luck) => `зі ${start} USDT · ${trades} · везіння ±${luck}`,
  chips: { early: "Ще рано судити", within: "У межах везіння", over: "Поки вище зони", under: "Поки нижче зони", above: "Вище за везіння", below: "Нижче за везіння" },
  early: (net) => `Поки що ${net} USDT, але за такої кількості угод це ще шум.`,
  within: (luck) => `Сама удача за стільки ж угод зазвичай дає від −${luck} до +${luck}. Висновку ще немає.`,
  // Weeks of about 200 trades at fair prices, simulated 40,000 times. Later weeks have other odds.
  outside: (day, up, firstWeek) => `Судимо ${ukIn(day)}. Посеред тижня лінія вискакує із зони ${up ? "вгору навіть без жодної переваги" : "вниз навіть за чистого вгадування"}${firstWeek ? `, десь в одному випадку з ${up ? 13 : 6}` : ""}.`,
  verdicts: {
    early: () => "За тиждень набралося замало угод для висновку. Запис триває, рахунок не обнуляється.",
    within: () => "За тиждень модель не відрізнилася від угадування. Запис триває, рахунок не обнуляється.",
    above: (next) => `Удачею це вже важко пояснити. Тепер тиждень ${next} має повторити результат, і лише тоді є сенс говорити про справжні гроші.`,
    below: () => "Удачею такий мінус не пояснити: модель програє ринку. Запис триває, рахунок не обнуляється."
  },
  lost: "На звичайну угоду вже бракує. Удачею такий мінус не пояснити: модель програє ринку.",
  broke: "На звичайну угоду вже бракує, тож рахунок майже завмер. Висновку ще немає.",
  silent: (count, key) => `Пропущено ${count} поспіль: ${uk.reasons[key][0]}. ${uk.advice[key] || uk.advice.wait}`,
  windowsRecorded: "вікон записано", rejected: (count) => `${count} відхилено від початку запису`, waiting: "чекаємо на перше",
  cause: (key, only) => `${only ? "Причина в усіх однакова" : "Найчастіша причина"}: ${uk.reasons[key][0]}. ${uk.advice[key] || uk.advice.wait}`,
  countingText: "Числа ще зростуть: сервіс дораховує вже записані вікна.",
  day: (n) => `День ${n} із 7`, ends: (week, date) => `${week > 1 ? `тиждень ${week}` : "тиждень"} добіжить у ${date}`,
  fullWeek: "7 із 7", nextWeek: (n) => `далі тиждень ${n}`, idle: "запис триває майже без угод",
  notStarted: "Тиждень не почався", fromFirst: "відлік із першого вікна",
  luckZone: "зона везіння", scale: (luck, net) => `Шкала везіння: зона від −${luck} до +${luck} USDT, результат ${net} USDT`,
  earned: "Скільки б ви заробили", chart: "Результат за годинами", better: "тут уже перевага", worse: "тут модель програє",
  noVerdict: "Висновку ще немає", verdictOf: (n, chip) => `Тиждень ${n}: ${chip.toLowerCase()}`,
  withoutEdge: (trades, luck, inside) => `Навіть без жодної переваги за ${trades} зазвичай виходить від −${luck} до +${luck} USDT. ${inside ? "Цей результат усередині." : "Цей результат поза зоною."}`,
  weekly: (day) => `Судимо раз на тиждень, у ${day}: до того лінія може вискочити із зони й випадково.`,
  pace: (each, time) => `За нинішнього темпу, ${each} USDT з угоди, перевага стала б видною приблизно через ${time}.`,
  pastWeeks: "Підсумки тижнів", weekRow: (n) => `Тиждень ${n}`,
  byDay: "По днях", lastDays: (n) => `Останні ${uk.days(n)}`, dayColumn: "День", tradesColumn: "Угод", dayNet: "За день", total: "Разом",
  tradesTitle: "Угоди", won: "виграно", wonOf: (wins, n) => `${ukNumber(wins)} ${outOf(n)}`, breakEven: "треба, щоб вийти в нуль",
  fractions: [[0.25, "Один виграш із чотирьох"], [1 / 3, "Один виграш із трьох"], [0.5, "Один виграш із двох"], [0.6, "Три виграші з п’яти"],
    [2 / 3, "Два виграші з трьох"], [0.75, "Три виграші з чотирьох"], [0.8, "Чотири виграші з п’яти"], [0.9, "Дев’ять виграшів із десяти"]],
  cost: (cents, wins) => wins ? `${wins} тут ще не заробіток: частка коштує в середньому ${cents} ¢, а платить 1 USDT.`
    : `Частка коштує в середньому ${cents} ¢, а платить 1 USDT, тож сам по собі частий виграш ще не заробіток.`,
  up: "вгору", down: "вниз", sideAt: (side, cents) => `${side === "up" ? "Вгору" : "Вниз"} по ${cents} ¢`, over99: "понад 99",
  story: (percent, side, cents, edge, shares, cost, fee) => `Модель давала ${percent}% на «${side}», ринок просив ${cents} ¢, тобто ${cents}%. Різниця більша за поріг у ${edge} ¢, тому симуляція купила ${shares} часток за ${cost} і заплатила ${fee} комісії.`,
  finish: (up, won, paid, pnl) => `BTC закрився ${up ? "вище" : "нижче"}: ${won ? `повернулося ${paid}` : "частки згоріли"}, разом ${pnl} USDT.`,
  noTrades: "Угод ще немає.", more: (n) => `Показати ще ${n}`,
  modelsTitle: "Чотири способи рахувати", main: "головна",
  modelsHint: "Головну модель обрано до початку запису. Інакше найкраща з чотирьох знайшлася б заднім числом, а це теж везіння.",
  modelsDiffer: "Чим вони різняться", modelNote: (trades, luck) => `${trades} · везіння ±${luck}`,
  models: {
    kalman_twap: ["Хвилинна середня", "враховує, що ринок бере середню ціну за останню хвилину"],
    monte_carlo: ["Симуляція шляхів", "розігрує тисячі варіантів останньої хвилини"],
    kalman_bs: ["Згладжена ціна", "прибирає шум, але дивиться лише на останню мить"],
    raw: ["Остання ціна", "проста формула без поправок"]
  },
  recording: "Запис", runningUntil: (time) => `Іде, останнє вікно ${time}`,
  recorded: (n, all) => `Записано ${ukWindows(n)} ${outOf(all, !/н$/.test(ukWindows(n)))}.${n < all ? " У пропущених угод просто не було, тож рахунку вони не змінюють." : ""}`,
  map: (lost) => `Карта цього тижня за годинами, пропущено ${lost}`, legend: ["записано", "пропущено", "попереду"],
  scattered: "Поодинокі вікна",
  // What is wrong now, and what was wrong then.
  reasons: {
    link: ["немає зв’язку з біржею OKX", "не було зв’язку з біржею OKX"],
    feed: ["бракує свіжих цін BTC з OKX", "не вистачило свіжих цін BTC з OKX"],
    format: ["біржа OKX відповідає не так, як чекає збирач", "біржа OKX відповіла не так, як чекав збирач"],
    late: ["ціни ринку запізнюються", "ціни ринку прийшли запізно"],
    market: ["Polymarket не відповідає як слід", "Polymarket не відповів як слід"],
    absent: ["збирач не залишив про них жодного запису", "збирач не залишив жодного запису"],
    other: ["записи не проходять перевірку", "запис не пройшов перевірку"]
  },
  advice: {
    wait: "Збирач пробує знову щоп’ять хвилин, вам нічого робити не треба.",
    format: "Саме не мине, потрібне виправлення в коді.",
    absent: "Схоже, він зупинився: перевірте його на сервері.",
    other: "Збирач пробує знову щоп’ять хвилин."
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
    ["Ціна BTC.", `Ринок рахує за Chainlink, а запис бере OKX.${recorded ? ` Поки що вони ${mismatches ? `розійшлися ${mismatches === 1 || mismatches === 11 ? "в" : "у"} ${ukWindowsAt(mismatches)} ${outOf(recorded)}` : "жодного разу не розійшлися"}.` : ""}`],
    ["Обсяг.", `Перевірено лише ${shares} часток на угоду. З більшою сумою ціна була б гірша.`]
  ]
};

const enDays = new Intl.DateTimeFormat("en-GB", { weekday: "long" });

const en = {
  locale: "en-GB", title: "BTC · 5 minutes", trading: "Trading",
  subtitle: "Paper trades at real prices. No real orders.",
  trades: plural("en", { one: "trade", other: "trades" }), tradesFor: plural("en", { one: "trade", other: "trades" }),
  windows: plural("en", { one: "window", other: "windows" }), hours: plural("en", { one: "hour", other: "hours" }),
  days: plural("en", { one: "day", other: "days" }), weeks: plural("en", { one: "week", other: "weeks" }),
  months: plural("en", { one: "month", other: "months" }), years: plural("en", { one: "year", other: "years" }),
  weekday: (time) => enDays.format(new Date(time)),
  loading: "Loading", retry: "Try again", unavailable: "Data temporarily unavailable.",
  stale: "Could not refresh. This is the last saved state; the recording itself goes on separately.",
  staleAt: (time) => `Data as of ${time}`,
  running: "Recording", counting: "Still scoring", silentSince: (time) => `Silent since ${time}`,
  noRecords: "No records", brokeStatus: "Out of money", settled: "The result is clear", weekDone: (n) => `Week ${n} recorded`,
  of: (n, all) => `${n} of ${all}`, tradesUnit: "trades", untilVerdict: "until the first verdict",
  stake: (start, span, trades) => `on ${start} USDT in ${span}, ${trades}`,
  stakeShort: (start, trades, luck) => `on ${start} USDT · ${trades} · luck ±${luck}`,
  chips: { early: "Too early to judge", within: "Within luck", over: "Above the zone for now", under: "Below the zone for now", above: "Beyond luck", below: "Worse than luck" },
  early: (net) => `${net} USDT so far, but with this few trades it is noise.`,
  within: (luck) => `Luck alone usually gives −${luck} to +${luck} over as many trades. No verdict yet.`,
  outside: (day, up, firstWeek) => `We judge on ${day}. In mid-week the line leaves the zone ${up ? "upwards even without any edge" : "downwards even in pure guessing"}${firstWeek ? `, about one time in ${up ? 13 : 6}` : ""}.`,
  verdicts: {
    early: () => "The week had too few trades for a verdict. Recording continues on the same balance.",
    within: () => "Over the week the model did no better than guessing. Recording continues on the same balance.",
    above: (next) => `Luck hardly explains this. Now week ${next} has to repeat it. Only then does it make sense to talk about real money.`,
    below: () => "Luck does not explain such a loss: the model loses to the market. Recording continues on the same balance."
  },
  lost: "An ordinary trade can no longer be paid for. Luck does not explain such a loss: the model loses to the market.",
  broke: "An ordinary trade can no longer be paid for, so the balance hardly moves. No verdict yet.",
  silent: (count, key) => `${count} missed in a row: ${en.reasons[key][0]}. ${en.advice[key] || en.advice.wait}`,
  windowsRecorded: "windows recorded", rejected: (count) => `${count} rejected since the start`, waiting: "waiting for the first one",
  cause: (key, only) => `${only ? "The reason is the same for all" : "Most common reason"}: ${en.reasons[key][0]}. ${en.advice[key] || en.advice.wait}`,
  countingText: "The numbers will still grow: the service is scoring windows already recorded.",
  day: (n) => `Day ${n} of 7`, ends: (week, date) => `${week > 1 ? `week ${week}` : "the week"} ends on ${date}`,
  fullWeek: "7 of 7", nextWeek: (n) => `week ${n} is next`, idle: "recording, hardly any trades",
  notStarted: "Week not started", fromFirst: "starts with the first window",
  luckZone: "zone of luck", scale: (luck, net) => `Scale of luck: zone from −${luck} to +${luck} USDT, result ${net} USDT`,
  earned: "What you would have earned", chart: "Result by hour", better: "an edge starts here", worse: "the model loses here",
  noVerdict: "No verdict yet", verdictOf: (n, chip) => `Week ${n}: ${chip.toLowerCase()}`,
  withoutEdge: (trades, luck, inside) => `Even without any edge the usual result of ${trades} is −${luck} to +${luck} USDT. ${inside ? "This result is inside." : "This result is outside the zone."}`,
  weekly: (day) => `We judge once a week, on ${day}: before that the line can leave the zone by chance.`,
  pace: (each, time) => `At the present pace, ${each} USDT a trade, an edge would show in about ${time}.`,
  pastWeeks: "Weekly verdicts", weekRow: (n) => `Week ${n}`,
  byDay: "By day", lastDays: (n) => `Last ${en.days(n)}`, dayColumn: "Day", tradesColumn: "Trades", dayNet: "That day", total: "Total",
  tradesTitle: "Trades", won: "won", wonOf: (wins, n) => `${enNumber(wins)} of ${enNumber(n)}`, breakEven: "needed to break even",
  fractions: [[0.25, "one time in four"], [1 / 3, "one time in three"], [0.5, "every other time"], [0.6, "three times in five"],
    [2 / 3, "two times in three"], [0.75, "three times in four"], [0.8, "four times in five"], [0.9, "nine times in ten"]],
  cost: (cents, wins) => wins ? `Winning ${wins} is not a profit here yet: a share costs ${cents} ¢ on average and pays 1 USDT.`
    : `A share costs ${cents} ¢ on average and pays 1 USDT, so frequent wins alone are not a profit.`,
  up: "up", down: "down", sideAt: (side, cents) => `${side === "up" ? "Up" : "Down"} at ${cents} ¢`, over99: "over 99",
  story: (percent, side, cents, edge, shares, cost, fee) => `The model gave “${side}” ${percent}%, the market asked ${cents} ¢, that is ${cents}%. The gap was above the ${edge} ¢ threshold, so the simulation bought ${shares} shares for ${cost} and paid ${fee} in fees.`,
  finish: (up, won, paid, pnl) => `BTC closed ${up ? "higher" : "lower"}: ${won ? `${paid} came back` : "the shares expired worthless"}, ${pnl} USDT in total.`,
  noTrades: "No trades yet.", more: (n) => `Show ${n} more`,
  modelsTitle: "Four ways to count", main: "main",
  modelsHint: "The main model was chosen before recording began. Picking the best of four afterwards would be luck too.",
  modelsDiffer: "How they differ", modelNote: (trades, luck) => `${trades} · luck ±${luck}`,
  models: {
    kalman_twap: ["Minute average", "knows that the market settles on the average price of the last minute"],
    monte_carlo: ["Path simulation", "plays out thousands of versions of the last minute"],
    kalman_bs: ["Smoothed price", "removes noise but looks only at the last instant"],
    raw: ["Last price", "a simple formula without corrections"]
  },
  recording: "Recording", runningUntil: (time) => `On, last window ${time}`,
  recorded: (n, all) => `${en.windows(n)} of ${enNumber(all)} recorded.${n < all ? " A missed window simply has no trade, so it does not change the balance." : ""}`,
  map: (lost) => `Map of this week by hour, missed: ${lost}`, legend: ["recorded", "missed", "ahead"],
  scattered: "Scattered windows",
  reasons: {
    link: ["no connection to the OKX exchange", "there was no connection to the OKX exchange"],
    feed: ["too few fresh BTC prices from OKX", "too few fresh BTC prices from OKX"],
    format: ["OKX answers in a way the recorder does not expect", "OKX answered in a way the recorder did not expect"],
    late: ["market prices arrive too late", "market prices arrived too late"],
    market: ["Polymarket does not answer properly", "Polymarket did not answer properly"],
    absent: ["the recorder left no trace of them", "the recorder left no trace"],
    other: ["the records fail a check", "the record failed a check"]
  },
  advice: {
    wait: "The recorder tries again every five minutes, there is nothing for you to do.",
    format: "This will not pass by itself, the code needs a fix.",
    absent: "It seems to have stopped: check it on the server.",
    other: "The recorder tries again every five minutes."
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
    ["BTC price.", `The market settles on Chainlink, the recording uses OKX.${recorded ? ` So far they ${mismatches ? `disagreed in ${en.windows(mismatches)} of ${enNumber(recorded)}` : "have never disagreed"}.` : ""}`],
    ["Size.", `Only ${shares} shares per trade are tested. A larger sum would get a worse price.`]
  ]
};

export const quantCopy = (locale) => /^uk/i.test(locale) ? uk : en;

// Trading Lab names a reason in English with its digits replaced by N. No reason at all means that
// the recorder left nothing about the window.
const REASONS = [
  ["link", /^(relay disconnected|connection |handshake|closed by peer|protocol error|proxy refused)/],
  ["feed", /^(incomplete spot|no index price|missing (or reordered|opening|closing)|late tick)/],
  ["format", /^(unexpected frame|frame is not JSON|invalid index update|OKX rejected)/],
  ["late", /^(late book|stale book|missed capture interval|late discovery)/],
  ["market", /^(HTTP|transport|response is not JSON|invalid response|market |unexpected market|unconfirmed settlement)/]
];
export const reasonKey = (reason) => reason == null ? "absent" : REASONS.find(([, pattern]) => pattern.test(reason))?.[0] || "other";
