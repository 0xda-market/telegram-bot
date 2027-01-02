const DEFAULT_REQUEST_TIMEOUT_MS = 15_000;
const PAYMENT_REFRESH_ATTEMPTS = 6;
const PAYMENT_REFRESH_DELAY_MS = 500;
const COPY_POLL_DELAY_MS = 2_000;
const COPY_POLL_TIMEOUT_MS = 420_000;

const ERROR_MESSAGES = Object.freeze({
  en_US: Object.freeze({
    single_quantity_only: "This product can only be purchased one at a time.",
    recipient_username_required: "Enter the recipient's Telegram username.",
    recipient_mode_unsupported: "This recipient option is not supported for the product.",
    recipient_identity_unavailable: "Your Telegram username is required to buy this product for yourself.",
    recipient_ambiguous: "This username cannot be resolved safely.",
    premium_already_active: "Telegram Premium is already active for this recipient.",
    copy_jobs_busy: "Simulation capacity is busy. Try again shortly.",
    copy_job_not_found: "Simulation expired or the service restarted. Start again.",
    upstream_rate_limited: "OKX is rate limiting history requests. Try again later.",
    upstream_unavailable: "OKX history is temporarily unavailable. Try again later.",
    upstream_data_error: "OKX history could not be validated. No result was calculated.",
    replay_deadline_exceeded: "Simulation exceeded its execution limit. Try again later.",
    replay_internal_error: "Simulation failed. No result was calculated.",
    store_unavailable: "The research store is temporarily unavailable.",
    copy_poll_timeout: "Simulation is still running or unavailable. Start again to check.",
    copy_job_invalid: "Invalid simulation response. No result was calculated.",
    copy_job_invalid_request: "Simulation request is invalid.",
    trading_lab_unavailable: "Trading Lab is temporarily unavailable. Try again in a minute.",
    trading_lab_timeout: "Trading Lab did not respond in time. Try again in a minute."
  }),
  uk_UA: Object.freeze({
    insufficient_liquidity: "Недостатньо доступної пропозиції брокерів для цього замовлення.",
    quote_reprice_required: "Умови пропозиції змінилися. Отримайте нову ціну.",
    concurrency_conflict: "Дані вже змінилися. Оновіть їх і спробуйте ще раз.",
    payment_required: "Потрібне підтвердження оплати.",
    payment_method_unavailable: "Цей спосіб оплати наразі недоступний для продукту.",
    broker_acceptance_required: "Спочатку потрібно погодити замовлення.",
    fulfillment_not_ready: "Замовлення ще не готове до виконання.",
    fulfillment_incomplete: "Не вдалося завершити виконання замовлення.",
    duplicate_active_listing: "Для цього активу й валюти вже є активне оголошення.",
    single_quantity_only: "Цей продукт можна купити лише по одному.",
    recipient_username_required: "Вкажіть Telegram username одержувача.",
    recipient_mode_unsupported: "Цей варіант одержувача недоступний для продукту.",
    recipient_identity_unavailable: "Для купівлі собі потрібен ваш Telegram username.",
    recipient_ambiguous: "Не вдалося однозначно визначити цей username.",
    premium_already_active: "У цього одержувача Telegram Premium уже активний.",
    copy_jobs_busy: "Черга симуляцій заповнена. Спробуйте трохи пізніше.",
    copy_job_not_found: "Симуляція завершила термін зберігання або сервіс перезапустився. Запустіть її знову.",
    upstream_rate_limited: "OKX обмежив запити історії. Спробуйте пізніше.",
    upstream_unavailable: "Історія OKX тимчасово недоступна. Спробуйте пізніше.",
    upstream_data_error: "Не вдалося перевірити дані OKX. Результат не розраховано.",
    replay_deadline_exceeded: "Перевищено ліміт часу симуляції. Спробуйте пізніше.",
    replay_internal_error: "Симуляція завершилася помилкою. Результат не розраховано.",
    store_unavailable: "Сховище досліджень тимчасово недоступне.",
    copy_poll_timeout: "Симуляція ще триває або недоступна. Запустіть знову для перевірки.",
    copy_job_invalid: "Некоректна відповідь симуляції. Результат не розраховано.",
    copy_job_invalid_request: "Некоректний запит симуляції.",
    missing_field: "У запиті бракує обов’язкових даних.",
    validation_error: "Перевірте введені дані й спробуйте ще раз.",
    unauthorized: "Потрібна авторизація.",
    forbidden: "Недостатньо прав для цієї дії.",
    not_found: "Запитаний ресурс не знайдено.",
    trading_lab_unavailable: "Trading Lab тимчасово недоступний. Спробуйте ще раз за хвилину.",
    trading_lab_timeout: "Trading Lab не відповів вчасно. Спробуйте ще раз за хвилину."
  }),
  ru_RU: Object.freeze({
    single_quantity_only: "Этот продукт можно купить только по одному.",
    recipient_username_required: "Укажите Telegram username получателя.",
    recipient_mode_unsupported: "Этот вариант получателя недоступен для продукта.",
    recipient_identity_unavailable: "Для покупки себе требуется ваш Telegram username.",
    recipient_ambiguous: "Не удалось однозначно определить этот username.",
    premium_already_active: "У этого получателя Telegram Premium уже активен.",
    trading_lab_unavailable: "Trading Lab временно недоступен. Попробуйте ещё раз через минуту.",
    trading_lab_timeout: "Trading Lab не ответил вовремя. Попробуйте ещё раз через минуту."
  })
});

function normalizeLocale(locale) {
  const language = String(locale || "en_US").toLowerCase().split(/[-_]/, 1)[0];
  return ({ uk: "uk_UA", ru: "ru_RU", en: "en_US" })[language] || "en_US";
}

function apiError(document, status, locale) {
  const first = Array.isArray(document?.errors) ? document.errors[0] : null;
  const code = String(first?.code || document?.code || "");
  const localized = ERROR_MESSAGES[normalizeLocale(locale)]?.[code] || ERROR_MESSAGES.en_US[code];
  const fallback = first?.message || document?.message || document?.error || `HTTP ${status}`;
  const error = new Error(localized || fallback);
  if (code) error.code = code;
  error.httpStatus = status;
  if (first?.details || document?.details) error.details = first?.details || document?.details;
  return error;
}

function timeoutError(milliseconds, locale) {
  const messages = {
    uk_UA: `Час очікування відповіді минув (${milliseconds} мс).`,
    ru_RU: `Время ожидания ответа истекло (${milliseconds} мс).`,
    en_US: `Web App request timed out after ${milliseconds} ms.`
  };
  const error = new Error(messages[normalizeLocale(locale)]);
  error.code = "request_timeout";
  return error;
}

function paymentUiError(locale) {
  const messages = {
    uk_UA: "Не вдалося відкрити безпечну оплату Telegram Stars.",
    ru_RU: "Не удалось открыть безопасную оплату Telegram Stars.",
    en_US: "Could not open the secure Telegram Stars payment."
  };
  const error = new Error(messages[normalizeLocale(locale)]);
  error.code = "telegram_payment_ui_unavailable";
  return error;
}

function termsConsentError(locale, code = "payment_terms_not_accepted") {
  const messages = {
    uk_UA: "Перед оплатою потрібно прочитати та прийняти актуальні Умови покупки.",
    ru_RU: "Перед оплатой необходимо прочитать и принять актуальные Условия покупки.",
    en_US: "Read and accept the current Purchase Terms before paying."
  };
  const error = new Error(messages[normalizeLocale(locale)]);
  error.code = code;
  return error;
}

function delay(milliseconds) {
  return new Promise((resolve) => setTimeout(resolve, milliseconds));
}

export function createTelegramTransport({
  telegram = globalThis.Telegram?.WebApp,
  apiBaseUrl = ".",
  fetchImpl = globalThis.fetch,
  requestTimeoutMs = DEFAULT_REQUEST_TIMEOUT_MS,
  copyPollDelayMs = COPY_POLL_DELAY_MS,
  copyPollTimeoutMs = COPY_POLL_TIMEOUT_MS,
  locale: defaultLocale = "en_US"
} = {}) {
  let bootstrapPromise;
  let paymentTerms = null;

  async function requestDocument(path, options = {}) {
    const initData = telegram?.initData || "";
    const locale = options.locale || defaultLocale;
    if (!initData) {
      const messages = { uk_UA: "Відкрийте застосунок у Telegram.", ru_RU: "Откройте приложение в Telegram.", en_US: "Open this Web App inside Telegram." };
      throw new Error(messages[normalizeLocale(locale)]);
    }
    if (typeof fetchImpl !== "function") {
      const messages = { uk_UA: "З’єднання із застосунком недоступне.", ru_RU: "Соединение с приложением недоступно.", en_US: "Web App transport is unavailable." };
      throw new Error(messages[normalizeLocale(locale)]);
    }

    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(timeoutError(requestTimeoutMs, locale)), requestTimeoutMs);

    try {
      const { locale: _locale, ...fetchOptions } = options;
      const response = await fetchImpl(`${apiBaseUrl}${path}`, {
        ...fetchOptions,
        signal: controller.signal,
        headers: { accept: "application/json", "content-type": "application/json", "x-telegram-init-data": initData, ...(fetchOptions.headers || {}) }
      });
      const document = await response.json().catch(() => ({}));
      if (!response.ok) throw apiError(document, response.status, locale);
      if (String(fetchOptions.method || "GET").toUpperCase() === "POST" && document.status !== "ok") {
        throw apiError(document, response.status, locale);
      }
      return document;
    } catch (error) {
      if (controller.signal.aborted) throw controller.signal.reason || timeoutError(requestTimeoutMs, locale);
      throw error;
    } finally {
      clearTimeout(timeout);
    }
  }

  async function requestResource(path, options = {}) {
    const document = await requestDocument(path, options);
    if (!("data" in document)) throw new Error("Web App resource response is missing data.");
    return document.data;
  }

  // What a screen only shows is read one request at a time, in the order it was asked for. Its timeout
  // counts from its own turn. What a person does (a payment, a button that changes something) never waits here.
  let lastRead = Promise.resolve();
  function inTurn(request) {
    const turn = lastRead.then(request);
    lastRead = turn.catch(() => {});
    return turn;
  }
  const readResource = (path, options) => inTurn(() => requestResource(path, options));
  const readDocument = (path, options) => inTurn(() => requestDocument(path, options));

  async function refreshAfterPayment(order) {
    for (let attempt = 0; attempt < PAYMENT_REFRESH_ATTEMPTS; attempt += 1) {
      const refreshed = await requestResource(`/orders/${encodeURIComponent(order.id)}`);
      if (refreshed?.attributes?.payment_status !== "pending") return refreshed;
      if (attempt + 1 < PAYMENT_REFRESH_ATTEMPTS) await delay(PAYMENT_REFRESH_DELAY_MS);
    }
    return order;
  }

  async function requestTermsConsent(locale) {
    if (!paymentTerms) return null;
    if (typeof telegram?.showPopup !== "function" || typeof telegram?.openLink !== "function") {
      throw termsConsentError(locale, "payment_terms_ui_unavailable");
    }

    while (true) {
      const choice = await new Promise((resolve, reject) => {
        try {
          telegram.showPopup(
            {
              title: String(paymentTerms.title || "Purchase Terms").slice(0, 64),
              message: String(paymentTerms.prompt || "Read and accept the Purchase Terms before paying.").slice(0, 256),
              buttons: [
                { id: "view", type: "default", text: String(paymentTerms.view_label || "View Terms").slice(0, 64) },
                { id: "agree", type: "default", text: String(paymentTerms.agree_label || "I read & agree").slice(0, 64) },
                { id: "cancel", type: "cancel" }
              ]
            },
            resolve
          );
        } catch (error) {
          reject(error);
        }
      });

      if (choice === "view") {
        telegram.openLink(paymentTerms.url);
        continue;
      }
      if (choice === "agree") {
        return {
          accepted: true,
          version: paymentTerms.version,
          locale: paymentTerms.locale || normalizeLocale(locale)
        };
      }
      throw termsConsentError(locale);
    }
  }

  async function openAuthoritativeInvoice(order, locale) {
    const invoiceLink = order?.attributes?.payment?.invoice_link;
    if (!invoiceLink) return order;
    if (typeof telegram?.openInvoice !== "function") throw paymentUiError(locale);

    const status = await new Promise((resolve, reject) => {
      try {
        telegram.openInvoice(invoiceLink, resolve);
      } catch (error) {
        reject(error);
      }
    });
    if (status === "failed") throw paymentUiError(locale);
    if (status === "paid" || status === "pending") {
      // The Mini App callback is UX-only. Core changes state exclusively after
      // the bot receives Telegram's authoritative successful_payment update.
      return refreshAfterPayment(order).catch(() => order);
    }
    return order;
  }

  return {
    bootstrap({ locale }) {
      bootstrapPromise ||= requestDocument(`/bootstrap?${new URLSearchParams({ locale })}`, { locale })
        .then((document) => {
          const terms = document?.meta?.payment_terms;
          paymentTerms = terms ? Object.freeze({ ...terms }) : null;
          return document;
        })
        .catch((error) => {
          bootstrapPromise = undefined;
          paymentTerms = null;
          throw error;
        });
      return bootstrapPromise;
    },
    replayTrading({ events, options = {} }) { return requestResource("/trading/replays", { method: "POST", body: JSON.stringify({ events, options }) }); },
    // Paper copy of one lead trader's real closed OKX positions; no order is placed.
    async copyTrading({ uniqueCode, options = {} }) {
      const path = "/trading/copy-replay-jobs";
      // A job code this client has no text for must not surface as "HTTP 0" or as raw backend text.
      const fail = (code) => apiError({ code: ERROR_MESSAGES.en_US[code] ? code : "replay_internal_error" }, 0, defaultLocale);
      let job = await requestResource(path, { method: "POST", body: JSON.stringify({ unique_code: uniqueCode, options }) });
      const jobId = job?.job_id;
      if (!/^[0-9a-f]{32}$/.test(jobId || "")) throw fail("copy_job_invalid");
      const deadline = Date.now() + copyPollTimeoutMs;
      let consecutiveFailures = 0;
      while (true) {
        if (job?.job_id !== jobId) throw fail("copy_job_invalid");
        if (job.state === "succeeded") {
          if (!job.data || typeof job.data !== "object" || Array.isArray(job.data)) throw fail("copy_job_invalid");
          return job.data;
        }
        if (job.state === "failed") throw fail(job.error === "invalid_request" ? "copy_job_invalid_request" : job.error || "replay_internal_error");
        if (!["queued", "running"].includes(job.state)) throw fail("copy_job_invalid");
        if (Date.now() >= deadline) throw fail("copy_poll_timeout");
        await delay(copyPollDelayMs);
        if (Date.now() >= deadline) throw fail("copy_poll_timeout");
        try {
          job = await requestResource(`${path}/${jobId}`);
          consecutiveFailures = 0;
        } catch (error) {
          const transient = error?.code === "request_timeout" || error instanceof TypeError || error?.httpStatus >= 500;
          if (!transient || ++consecutiveFailures >= 3) throw error;
        }
      }
    },
    setTraderWatch(code, following) {
      return requestResource("/trading/watch/traders", {
        method: "POST", body: JSON.stringify({ unique_code: code, following })
      });
    },
    traderHistory(code, before) {
      const cursor = before ? "?before=" + encodeURIComponent(before) : "";
      return readResource("/trading/watch/traders/" + encodeURIComponent(code) + "/trades" + cursor);
    },
    demoHistory() { return readResource("/trading/demo"); },
    paperActivity() { return readResource("/trading/activity"); },
    paperSignal(id) { return readResource("/trading/openings/" + encodeURIComponent(id)); },
    changePaperSignal(id, action) {
      return requestResource("/trading/openings/" + encodeURIComponent(id), {
        method: "POST", body: JSON.stringify({ action })
      });
    },
    watchedTraders() { return readResource("/trading/watch/traders"); },
    watchedPositions() { return readResource("/trading/watch/positions"); },
    paperBank() { return readResource("/trading/paper-bank"); },
    liveSpot(body) {
      return requestResource("/trading/live", { method: "POST", body: JSON.stringify(body) });
    },
    quantBoard(beforeRead) {
      return inTurn(() => {
        beforeRead?.();
        return requestResource("/trading/quant");
      });
    },
    setQuantAlerts(enabled) {
      return requestResource("/trading/quant/alerts", { method: "PUT", body: JSON.stringify({ enabled }) });
    },
    paperBudget() { return readResource("/trading/paper-budget"); },
    setPaperBudget(budget) {
      return requestResource("/trading/paper-budget", { method: "PUT", body: JSON.stringify({ budget }) });
    },
    // Read-only OKX leaderboard through the bot's private Trading Lab adapter.
    tradingLeaders(query = {}) {
      const params = new URLSearchParams(Object.entries(query).map(([key, value]) => [key, String(value)]));
      const suffix = params.toString();
      return readResource(`/trading/leaders${suffix ? `?${suffix}` : ""}`);
    },
    reportRuntimeEvent(event) {
      return requestDocument("/runtime-events", { method: "POST", body: JSON.stringify(event) });
    },
    quote({ sku, quantity, recipient, locale }) { return requestResource("/quotes", { method: "POST", body: JSON.stringify({ sku, quantity, recipient, locale }), locale }); },
    async acceptQuote({ quoteId }) {
      const consent = await requestTermsConsent(defaultLocale);
      const order = await requestResource(`/quotes/${encodeURIComponent(quoteId)}/accept`, {
        method: "POST",
        body: JSON.stringify(consent ? { consent } : {})
      });
      return openAuthoritativeInvoice(order, defaultLocale);
    },
    refreshOrder({ orderId }) { return requestResource(`/orders/${encodeURIComponent(orderId)}`); },
    listBrokerListings() { return readResource("/broker/listings"); },
    createBrokerListing({ sku, quantity, priceAmount, currency }) { return requestResource("/broker/listings", { method: "POST", body: JSON.stringify({ sku, quantity, price_amount: priceAmount, currency }) }); },
    updateBrokerListing({ listingId, quantity, priceAmount, currency, version }) { return requestResource(`/broker/listings/${encodeURIComponent(listingId)}`, { method: "PATCH", body: JSON.stringify({ quantity, price_amount: priceAmount, currency, version }) }); },
    withdrawBrokerListing({ listingId, version }) { return requestResource(`/broker/listings/${encodeURIComponent(listingId)}`, { method: "DELETE", body: JSON.stringify({ version }) }); },
    listBrokerOrders() { return readResource("/broker/orders"); },
    acceptBrokerOrder({ orderId, version }) { return requestResource(`/broker/orders/${encodeURIComponent(orderId)}/accept`, { method: "POST", body: JSON.stringify({ version }) }); },
    completeBrokerOrder({ orderId, version, reference, data = {} }) { return requestResource(`/broker/orders/${encodeURIComponent(orderId)}/complete`, { method: "POST", body: JSON.stringify({ version, reference, data }) }); },
    listAdminProducts({ locale }) { return readResource(`/admin/products?${new URLSearchParams({ locale })}`, { locale }); },
    createAdminProduct({ sku, attributes, localization }) { return requestResource("/admin/products", { method: "POST", body: JSON.stringify({ sku, attributes, localization: { locale: localization.locale, full_name: localization.fullName, button_label: localization.buttonLabel } }), locale: localization.locale }); },
    updateAdminProduct({ sku, version, attributes }) { return requestResource(`/admin/products/${encodeURIComponent(sku)}`, { method: "PATCH", body: JSON.stringify({ version, attributes }) }); },
    saveAdminProductLocalization({ sku, locale, fullName, buttonLabel, version }) { return requestResource(`/admin/products/${encodeURIComponent(sku)}/localizations/${encodeURIComponent(locale)}`, { method: "PUT", body: JSON.stringify({ full_name: fullName, button_label: buttonLabel, ...(version === undefined ? {} : { version }) }), locale }); },
    getAdminPriceProposal({ locale }) { return readDocument(`/admin/prices/proposal?${new URLSearchParams({ locale })}`, { locale }); },
    listAdminPriceHistory({ limit = 20 } = {}) { return readDocument(`/admin/prices/history?${new URLSearchParams({ limit: String(limit) })}`); },
    applyAdminPrices({ revision, prices }) { return requestDocument("/admin/prices", { method: "POST", body: JSON.stringify({ revision, prices }) }); }
  };
}
