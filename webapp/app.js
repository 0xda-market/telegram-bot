import { applyDaypart, observeDaypart } from "./adapter/daypart.js";
import { pickTelegramRecipient } from "./adapter/recipient-picker.js";
import { createRecipientPickerTransport } from "./adapter/recipient-picker-transport.js";
import { createTelegramHost } from "./adapter/telegram-host.js";
import { localizeTelegramShell } from "./adapter/shell-localization.js";
import { createStartupController } from "./adapter/startup-controller.js";
import { mountWatchLists } from "./adapter/watch-lists.js";
import { mountSignals } from "./adapter/paper-signals.js";
import { mountPaperBank } from "./adapter/paper-bank.js";
import { mountLiveSpot } from "./adapter/live-spot.js";
import { mountQuantBoard } from "./adapter/quant-board.js";
import { onFirstSight } from "./adapter/sight.js";
import { createTelegramTransport } from "./adapter/telegram-transport.js";

const WEBAPP_CORE_REVISION = "93543d9928b4e215a024a7ac5ddb72fbe941e63c";
const runtime = globalThis.__ZERO_X_DA_MARKET__ || {};
const webappCoreModuleUrl = runtime.webappCoreModuleUrl ||
  `https://cdn.jsdelivr.net/gh/0xda-market/webapp-core@${WEBAPP_CORE_REVISION}/src/index.js`;
const brokerOrdersModuleUrl = runtime.brokerOrdersModuleUrl ||
  `https://cdn.jsdelivr.net/gh/0xda-market/webapp-core@${WEBAPP_CORE_REVISION}/src/broker-orders.js`;
const checkoutFeedbackModuleUrl = runtime.checkoutFeedbackModuleUrl ||
  `https://cdn.jsdelivr.net/gh/0xda-market/webapp-core@${WEBAPP_CORE_REVISION}/src/checkout-feedback-state.js`;
const apiBaseUrl = runtime.apiBaseUrl || ".";

async function loadCoreModules() {
  let revision = WEBAPP_CORE_REVISION;
  let urls = [webappCoreModuleUrl, brokerOrdersModuleUrl, checkoutFeedbackModuleUrl];
  if (location.pathname === "/bot/webapp/") {
    const response = await fetch("./core/revision.txt", { cache: "no-store" });
    if (!response.ok) throw new Error("Production WebApp revision unavailable");
    revision = (await response.text()).trim();
    if (!/^[a-f0-9]{40}$/.test(revision)) throw new Error("Invalid production WebApp revision");
    urls = ["index.js", "broker-orders.js", "checkout-feedback-state.js"]
      .map((name) => new URL(`./core/${revision}/${name}`, document.baseURI).href);
  }
  const [webappCore, brokerOrdersModule, checkoutModule] = await Promise.all(urls.map((url) => import(url)));
  return { webappCore, brokerOrdersModule, checkoutModule, revision };
}

// A button in the chat can ask for one screen. It opens once the application is visible.
let openScreen = null;

function revealApplication() {
  document.body.classList.remove("app-booting");
  document.body.removeAttribute("aria-busy");
  openScreen?.();
}

function shellMessage(message, error = false) {
  const node = document.querySelector("#bootstrap-shell p");
  if (node) {
    node.textContent = message;
    node.dataset.error = error ? "true" : "false";
  }
}

function logStartup(event) {
  const payload = {
    component: "telegram-mini-app",
    timestamp: new Date().toISOString(),
    ...event,
    error: event.error?.message
  };
  console.info("[0xda-market startup]", payload);
}

function showSpecialAccount(account, locale) {
  const section = document.getElementById("special-account");
  const uk = /^uk/i.test(locale);
  const status = document.createElement("p");
  section.replaceChildren(status);
  section.hidden = false;
  const addLink = (title, href) => {
    const a = document.createElement("a");
    a.textContent = title;
    a.href = href;
    section.append(a, document.createElement("br"));
  };
  if (account.state === "linked") {
    status.textContent = `${account.bond} · ${account.seeds} seeds · ${account.held ? (uk ? "Special уже є" : "Special already held") : "Special"}`;
    if (account.purchase_open && !account.held) {
      for (const months of [1, 3, 6, 12]) {
        addLink(uk ? `Special на ${months} міс. · у чаті` : `Special · ${months} months · in chat`,
          `https://t.me/zeroxda_market_test_bot?start=0x1_special_${months}m`);
      }
    }
  } else if (account.state === "sign_in_required") {
    status.textContent = account.link_refusal === "provider_type_already_linked"
      ? (uk ? "До Bond уже прив’язаний інший Telegram." : "This Bond already has another Telegram account.")
      : (uk ? "Прив’яжи Telegram до свого Bond." : "Connect Telegram to your Bond.");
    if (typeof account.link_url === "string" && /^https:\/\//i.test(account.link_url)) {
      addLink(uk ? "Авторизуватися у 0x1" : "Sign in to 0x1", account.link_url);
    }
  } else {
    status.textContent = uk ? "Баланс і статус Special тимчасово недоступні." : "Wallet and Special status temporarily unavailable.";
  }
}

// A tab of the market core is built, and its data asked for, when the reader first opens it.
function lazySection(locale, mount) {
  const root = document.createElement("section");
  const note = document.createElement("p");
  note.setAttribute("role", "status");
  const uk = /^uk/i.test(locale);
  note.textContent = uk ? "Завантаження…" : "Loading…";
  root.hidden = true;
  root.append(note);
  document.body.append(root);
  onFirstSight(root, async () => {
    try {
      await mount(root, () => note.remove());
    } catch (error) {
      console.error("[0xda-market section]", error);
      note.textContent = uk ? "Не вдалося завантажити. Відкрийте застосунок ще раз." : "Could not load. Reopen the app.";
      root.append(note);
    }
  });
  return root;
}

async function initializeApplication({ host, transport, webappCore, brokerOrdersModule }) {
  const app = await webappCore.mountMarketApp({ host, transport, document });
  const context = app.context();
  const marketRoot = document.querySelector("main");
  const bootstrap = await transport.bootstrap({ locale: context.locale });
  const account = bootstrap.meta?.session?.special_account;
  if (account) showSpecialAccount(account, context.locale);
  const role = context.session?.role;
  const listings = ["broker", "admin"].includes(role) ? lazySection(context.locale, async (root, ready) => {
    // The core puts its workspace into the market tab before it has the listings. It belongs here at once.
    const mounting = webappCore.mountBrokerWorkspace({ document, transport, ...context });
    const workspace = marketRoot.querySelector(".broker-workspace");
    if (workspace) root.append(workspace);
    ready();
    const broker = await mounting;
    await brokerOrdersModule.mountBrokerOrders({
      document,
      container: broker?.root || root,
      transport,
      ...context
    });
  }) : null;
  const admin = role === "admin" ? lazySection(context.locale, async (root, ready) => {
    const workspace = webappCore.mountAdminWorkspace({ document, container: root, transport, ...context });
    ready();
    await workspace?.ready;
  }) : null;
  // The core asks for the leaderboard as it is built. It stands last in the tab and waits to be reached.
  let reachLeaders;
  const leadersReached = new Promise((resolve) => { reachLeaders = resolve; });
  const trading = context.session?.paper_trading_enabled
    ? webappCore.mountTradingWorkspace({
      document,
      transport: { ...transport, tradingLeaders: async (query) => { await leadersReached; return transport.tradingLeaders(query); } },
      locale: context.locale
    })
    : null;
  if (trading?.root) {
    onFirstSight(trading.root.children[1], reachLeaders);
    const paperBank = mountPaperBank({ document, transport, locale: context.locale });
    trading.root.insertBefore(paperBank, trading.root.children[1] || null);
    const lists = mountWatchLists({ document, transport, locale: context.locale });
    trading.root.insertBefore(lists, paperBank.nextSibling);
    const signals = mountSignals({ document, transport, locale: context.locale,
      onChange: () => {
        paperBank.dispatchEvent(new Event("planschange"));
        lists.dispatchEvent(new Event("planschange"));
      }
    });
    trading.root.insertBefore(signals, lists);
    // The server refuses anyone else too.
    if (context.session.role === "admin") {
      const quant = mountQuantBoard({ document, transport, locale: context.locale, host });
      trading.root.insertBefore(quant.root, trading.root.children[1] || null);
      document.body.append(quant.dialog);
      if (context.session.live_spot && transport.liveSpot) trading.root.insertBefore(mountLiveSpot(document, transport, context.locale), paperBank);
      if (new URLSearchParams(location.search).get("screen") === "quant") openScreen = quant.open;
    }
    document.body.append(trading.root);
    if (transport.demoHistory) {
      const demo = document.createElement("section");
      const refresh = async () => {
        try {
          const rows = await transport.demoHistory();
          demo.replaceChildren();
          if (!rows.length) return;
          const button = document.createElement("button");
          button.type = "button";
          button.textContent = "OKX DEMO · ↻";
          button.onclick = refresh;
          demo.append(button);
          for (const row of rows) {
            const line = document.createElement("p");
            line.textContent = [
              row.symbol, row.side, row.state, row.margin + " USDT · 1×",
              (row.filled ?? "…") + " @ " + (row.average || "…"),
              row.net != null ? "Net " + row.net + " USDT" : "Stop " + row.stop + (row.protected ? " ✓" : " ?"),
              row.reason
            ].filter(Boolean).join(" · ");
            demo.append(line);
          }
          trading.root.insertBefore(demo, signals);
        } catch {
          demo.textContent = "OKX DEMO · unavailable";
        }
      };
      onFirstSight(signals, refresh);
    }
  }
  const sections = [
    { id: "market", root: marketRoot },
    { id: "trading", root: trading?.root },
    { id: "listings", root: listings },
    { id: "admin", root: admin }
  ].filter((entry) => entry.root);

  if (sections.length > 1) {
    const storageKey = `0xda-market:workspace:${context.session.environment}:${context.session.subject}`;
    let savedSection;
    try {
      savedSection = localStorage.getItem(storageKey);
    } catch {
      // The Telegram WebView can restrict access to browser storage.
    }
    const navigation = webappCore.mountWorkspaceNavigation({
      document,
      locale: context.locale,
      session: context.session,
      sections,
      centerHome: true,
      initialSection: openScreen ? "trading" : savedSection,
      onSelectionChange: (section) => {
        try {
          localStorage.setItem(storageKey, section);
        } catch {
          // A blocked write should still allow tab switching and feedback.
        }
      },
      selectionFeedback: () => host.selectionFeedback()
    });
    if (!navigation.root.hidden) document.body.classList.add("has-workspace-navigation");
  }
}

async function start() {
  const telegram = globalThis.Telegram?.WebApp;
  let host = createTelegramHost(telegram);
  const locale = host.locale();
  const checkoutDialog = document.querySelector("#checkout-dialog");
  const baseTransport = createTelegramTransport({ telegram, apiBaseUrl, locale });
  let revision = WEBAPP_CORE_REVISION;
  const recipientTransport = createRecipientPickerTransport({ telegram, apiBaseUrl });
  host = createTelegramHost(telegram, {
    recipientPicker: () => pickTelegramRecipient({ telegram, transport: recipientTransport, locale })
  });

  host.initialize();
  applyDaypart(document, { override: runtime.daypart });
  observeDaypart(document, { override: runtime.daypart });
  localizeTelegramShell(document, locale);
  shellMessage(locale.startsWith("uk") ? "Завантаження маркету…" : "Loading market…");

  const startup = createStartupController({
    run: async () => {
      const modules = await loadCoreModules();
      revision = modules.revision;
      const { createCheckoutFeedbackState, withCheckoutFeedback } = modules.checkoutModule;
      const feedback = createCheckoutFeedbackState({ dialog: checkoutDialog });
      const transport = withCheckoutFeedback(baseTransport, { dialog: checkoutDialog, feedback });
      await initializeApplication({ host, transport, ...modules });
    },
    onPhase: (event) => {
      logStartup(event);
      if (event.phase === "retry") {
        shellMessage(locale.startsWith("uk") ? "Повторне підключення…" : "Reconnecting…");
      }
    },
    onFailure: async (error) => {
      shellMessage(
        locale.startsWith("uk") ? "Не вдалося завантажити. Відкрийте застосунок ще раз." : "Could not load. Reopen the app.",
        true
      );
      await baseTransport.reportRuntimeEvent?.({
        type: "startup_failed",
        message: error?.message || "unknown startup failure",
        revision
      }).catch(() => {});
    }
  });

  await startup.start();
  revealApplication();
}

start().catch((error) => {
  logStartup({ phase: "failed", error });
  // Deliberately keep the atomic loading shell visible. A partially mounted
  // market is never presented as a usable application.
});
