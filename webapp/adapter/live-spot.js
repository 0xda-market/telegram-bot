// © 2026 aiaiaiai · aiaiaiai.org
// SPDX-License-Identifier: MIT

export function mountLiveSpot(document, transport, locale) {
  const t = (uk, en) => /^uk/i.test(locale) ? uk : en;
  const node = (tag, text = "") => {
    const el = document.createElement(tag);
    el.textContent = text;
    return el;
  };
  const root = node("section");
  root.className = "trading-leaders";
  const content = node("div");
  content.setAttribute("aria-live", "polite");
  root.append(node("h3", "OKX LIVE · BTC/USDT"), node("p", t("Реальні кошти · спот без плеча", "Real funds · spot without leverage")), content);
  const button = (label, action) => {
    const el = node("button", label);
    el.type = "button";
    el.className = "trading-copy-action";
    el.onclick = action;
    return el;
  };
  const refresh = () => run({ action: "wallet" });
  const reload = () => button(t("Оновити баланс", "Refresh balance"), refresh);
  function wallet(data) {
    content.replaceChildren(node("p", `Funding · ${data.funding} USDT`),
      node("p", `Trading · ${data.usdt} USDT · ${data.btc} BTC`),
      node("p", t("Залишок ліміту за 24 год", "Remaining 24h allowance") + ` · ${data.remaining} USDT`), reload());
    if (data.stopping) {
      content.append(node("p", t("Зупиняємо: продаємо BTC і повертаємо USDT у Funding. Результат надійде в бот.",
        "Stopping: selling BTC and returning USDT to Funding. Watch the bot for the result.")));
      return;
    }
    content.append(button(t("Стоп: продати BTC і повернути все у Funding", "Stop: sell BTC and return all to Funding"),
      () => run({ action: "stop" })));
    if (data.last) {
      const [id, result] = data.last;
      content.append(node("p", result || t("Очікуємо OKX · ", "Waiting for OKX · ") + id));
      if (!result) return;
    }
    content.append(node("p", t("Для зовнішнього депозиту відкрийте OKX → Активи → Поповнити → USDT. Звірте акаунт і мережу.",
      "For external deposits open OKX → Assets → Deposit → USDT. Check the account and network.")));
    const form = node("div");
    form.className = "trading-form";
    const label = node("label", t("Сума в USDT", "Amount in USDT"));
    const amount = node("input");
    amount.inputMode = "decimal";
    amount.maxLength = 6;
    amount.autocomplete = "off";
    label.append(amount);
    form.append(label);
    for (const [action, caption] of [["fund", "Funding → Trading"], ["buy", t("Купити BTC", "Buy BTC")], ["sell", t("Продати BTC", "Sell BTC")]]) {
      form.append(button(caption, () => {
        const value = amount.value.trim().replace(",", ".");
        if (!/^\d{1,3}(?:\.\d{1,2})?$/.test(value) || !(Number(value) > 0 && Number(value) <= Number(data.remaining))) {
          amount.value = "";
          amount.placeholder = t("Перевірте суму й ліміт", "Check amount and cap");
          return;
        }
        return run({ action, amount: value });
      }));
    }
    content.append(node("p", t("Перекази, купівлі й продажі мають спільний ліміт. Стоп працює і без ліміту.",
      "Transfers, buys and sells share the limit. Stop works without it.")), form);
  }

  function review(data) {
    const label = node("label", t("Код із бота · 60 с", "Bot code · 60 s"));
    const code = node("input");
    code.inputMode = "numeric";
    code.maxLength = 6;
    code.autocomplete = "off";
    label.append(code);
    content.replaceChildren(node("p", data.summary),
      node("p", t("Звірте деталі в боті. Ордер може виконатися частково або не виконатися. Сума до комісій.",
        "Check details in the bot. Orders may fill partially or expire unfilled. Amount before fees.")), label,
      button(t("Підтвердити за реальні кошти", "Confirm with real funds"), () => {
        if (/^\d{6}$/.test(code.value)) return run({ action: "confirm", id: data.id, code: code.value });
        code.focus();
      }), button(t("Назад", "Back"), refresh));
  }

  let busy = false;
  async function run(body) {
    if (busy) return;
    busy = true;
    content.replaceChildren(node("p", "OKX …"));
    try {
      const data = await transport.liveSpot(body);
      if (body.action === "wallet") wallet(data);
      else if (body.action === "confirm" && data.result) content.replaceChildren(node("p", data.result), reload());
      else if (body.action === "confirm") content.replaceChildren(
        node("p", t("Перевіряємо виконання. Результат надійде в бот.", "Checking execution. Watch the bot for the result.")),
        node("p", data.pending), reload());
      else review(data);
    } catch {
      content.replaceChildren(node("p", body.action === "confirm"
        ? t("Статус невідомий. Перевірте OKX перед новою дією.", "Status unknown. Check OKX before another action.")
        : t("Перевірте баланс, ліміт і мінімум OKX. Якщо сесії понад 10 хв, перевідкрийте Mini App.",
          "Check balance, cap and OKX minimum. Reopen the Mini App after 10 minutes.")), reload());
    } finally {
      busy = false;
    }
  }
  content.append(reload());
  return root;
}
