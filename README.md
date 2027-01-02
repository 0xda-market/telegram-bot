<p align="center">
  <img src="https://raw.githubusercontent.com/0xda-market/.github/master/profile/assets/0xda-market.gif" alt="0xda-market animated logo" width="256">
</p>

# 0xda-market Telegram Bot

Telegram interface for the provider-agnostic [`0xda-market/core`](https://github.com/0xda-market/core).

The bot authenticates Telegram identities through the generic core API, renders
the database-backed catalog and exposes role-gated administrator operations. It
does not connect to PostgreSQL directly and does not own users, roles, products,
prices, orders or permissions.

`client`, `broker` and `admin` are user roles and interaction flows inside one Telegram bot. They are not separate bot components or Ruby namespaces. The canonical Ruby namespace is `ZeroXDA::Market::TelegramBot`, with source files under `lib/zero_x_da/market/telegram_bot/`.

## Runtime

- Ruby `3.3.11`
- Rack + Puma
- Docker Compose on the project VPS
- Caddy routing from `https://0xda-market.nilx.one/bot/*`
- private shared Docker network `zero-x-da-market-edge`

HTTP surface:

- `GET /` — redirect to the configured environment bot
- `GET /health` — bot health and server time
- `POST /telegram/webhook` — Telegram webhook authorized with
  `X-Telegram-Bot-Api-Secret-Token`
- `GET /webapp/` — Telegram Mini App browser shell
- `/webapp/bootstrap`, `/webapp/quotes/*`, `/webapp/orders/*` — signed Mini App BFF

The bot-facing Rack adapter is `TelegramBotHTTPApp`. The browser surface is a
separate `TelegramMiniApp` and imports shared UI and browser behavior from an
immutable `0xda-market/webapp-core` revision. Legacy `HTTPApp` and `WebApp` constants remain aliases only.

The bot username used by `GET /` is resolved once during Rack boot and passed to
the bot HTTP app as immutable configuration. Request handling never calls
Telegram `getMe`.

The public Caddy route strips `/bot`, so
`https://0xda-market.nilx.one/bot/telegram/webhook` reaches the internal
`/telegram/webhook` route and `https://0xda-market.nilx.one/bot/webapp/` reaches
`/webapp/`.

Market API calls retry temporary `502`, `503`, `504`, transport failures and
transient non-JSON responses with exponential backoff. The VPS bot is a persistent
runtime, so upstream latency is reported through the normal result or error path
and is never described as the server starting.

## Trading Lab in the Telegram Mini App

**Signals and my plans** reads the signed account’s recent signals, active plans and up to 20 confirmed paper outcomes from Trading Lab (requires trading-lab #85). One expanded card polls every 15 seconds while visible. The chart only collects fresh quotes during this viewing session. Trader entry, signal quote and frozen plan price remain separate.

Signed GETs use `/webapp/trading/activity` and `/webapp/trading/openings/{id}`. POST on the latter accepts only an action of `accept` or `cancel`. Lab owns authorization of each opening, duplicate acceptance, risk checks and reservations. Acceptance can also create a watch even when risk checks decline the plan. Cancelling ends that watch and permanently cancels entry for this opening without creating a simulated exit. No write is automatically retried. The Mini App does not pin Telegram cards or promise an exit reminder.

Closed results are fixed-size estimates at observed exit quotes net of modeled fees and slippage. Missing observations stay unknown. Funding, stop fills, liquidation and position resizing are excluded.

Open **My subscriptions** to view the bot’s trader and individual position subscriptions, newest subscriptions first. Each list loads independently on expansion and can be refreshed. Counts refer to the last complete trader read. Position timestamps refer to the last observation, not the time of closing. Pending and unconfirmed closes remain distinct from confirmed closes. Use **Find a trader** to select an OKX leader or paste a trader code. Follow and confirmed unfollow use the bot’s subscriptions. Individual position watches are independent. New subscriptions use the OKX code as their label. Expand **Closed trades** for the trader’s observed history, newest first, with a cursor for older pages. Follower figures simulate equal unlevered stakes after fees, not personal account performance.

Signed `POST /webapp/trading/watch/traders` accepts only `unique_code` and boolean `following`. The client rereads subscriptions after a write, including a timeout, without retrying the write. Signed `GET /webapp/trading/watch/traders/{code}/trades` accepts an optional `before` cursor.

The signed read-only routes `GET /webapp/trading/watch/traders` and `GET /webapp/trading/watch/positions` derive ownership from the verified account. No Telegram message ID or client-supplied owner is needed.

The Trading Lab tab is available to active client, broker and admin accounts when Trading Lab is configured. It is paper-only. The shared strategy bank is separate from the user's own virtual budget and accepted paper-plan exposure. Figures are read from Trading Lab, not computed or stored in the browser.

The Mini App uses signed Telegram sessions for `GET /webapp/trading/paper-bank` and `GET /webapp/trading/paper-budget`. `PUT /webapp/trading/paper-budget` changes the same budget as `/budget` in the bot, using the verified Market account for ownership. The browser never supplies an owner or receives raw lab records. Telegram-only card actions, pinning and exit notifications stay in the bot in this slice. No exchange connection or order placement is added.

`GET /webapp/trading/quant` shows administrators the BTC five-minute paper experiment: the running account of each model, the reach of luck, weekly verdicts and what the recording lost. It never places an order.

An administrator can turn on messages about that experiment on its screen: `PUT /webapp/trading/quant/alerts` accepts only a boolean `enabled`, and the document above repeats the choice as `alerts`. Every five minutes the bot reads the same document and writes in the private chat when the recording went silent, is back or has filled a week. Alerts require both `complete` and `scan_fresh` from Trading Lab. Older or unavailable scorers pause delivery. After a pause, completed weeks are reported in order. Each message is sent once, in the person's language, and only while the person is an active administrator. The choice and what was told are kept in `$WATCH_LIST_STATE_DIR/quant` and never leave the bot. Buttons in the chat open the screen with `/webapp/?screen=quant`.

See the [Trading Lab Mini App implementation handoff](docs/README-trading-lab-mini-app.md) for the current contract, remaining parity work and acceptance checks.

## Architecture boundary

```text
Telegram update
  -> TelegramBot
  -> MarketAPI anti-corruption layer
  -> generic external-identity/core contract
  -> internal market user UUID
```

Telegram IDs, usernames, chat IDs and profile copy remain in this adapter. The
core receives provider-neutral identity payloads and internal UUIDs for privileged
actions.

Administrator target references are resolved through the protected generic
external-identity lookup. A Telegram username becomes an opaque provider-data
selector and a Telegram ID becomes `provider_user_id`; the returned internal UUID
is then sent to the separate role-assignment endpoint. The bot never loads the
active-user collection to resolve one target.

A purchase maps to the existing core lifecycle rather than a Telegram-specific
order model:

```text
catalog product
  -> manual.fulfillment intent
  -> expiring quote
  -> explicit acceptance
  -> durable order and manual operator task
  -> pending, succeeded or failed
```

## Telegram commands

The default public scope contains `/start`. After authentication the bot syncs a
private command scope for the current chat.

User commands:

- `/start` — authenticate the Telegram identity
- `/buy` — open the active product catalog
- `/status` — show the persisted role and account status
- `/login` — sign in with aiaiaiai and connect that account to this market user
  (production bot, private chat only; see [Sign in with aiaiaiai](#sign-in-with-aiaiaiai))

Administrator controls are delivered only through role-scoped private command
menus and are intentionally not listed in the public README. Non-admin chats do
not receive those controls, and the core independently checks the internal admin
role for every privileged operation.

## Trading Lab message protocols

In a private chat, an active broker or admin opens the Trading Lab main Slot UI
panel with `/bank` or `/budget`. It shows a personal paper budget, not an exchange
balance, separately from the shared screener simulation. The bottom of this
panel shows active paper positions the user accepted, their occupied margin and
the separate planned loss at each stop. An unset or unavailable exposure is
never used to infer free margin. The shared Prism Bot engine
([`prism-bot-core`](https://github.com/aiaiaiai-org/prism-bot/blob/master/docs/shared-core.md))
decides every send, edit, pin and removal of this panel; the bot renders it,
performs those actions and stores the slot. `/bank` sends a fresh message at the
bottom of the chat, including after the user clears their chat history, and pins
it silently. Only after that pin succeeds does the bot remove the previous card
(or release its pin when Telegram refuses deletion); a failed pin keeps the
previous card and the next request pins the same new one. `/budget`
and background refresh edit the stored card and never send one; unchanged
content is not edited. When Telegram gives no answer to a send, no other card is
sent automatically and `/budget` asks for `/bank`.

The **Subscriptions** button opens a second, optional, unpinned message, with
current subscriptions. **Find traders** opens OKX candidates in that message. Like `/watch_list`, each press
shows the list at the bottom of the chat and replaces the previous list. `/watch` without a code is the same list;
`/watch <code>` or a trader's name in the list opens that trader's card. When an explicit command reuses the main
panel, a short reply points to it.

The main panel has its own identity. The position feed remains separate: a card
is keyed to the position it represents, not to the main panel's Telegram
message ID. Optional messages such as confirmations are separate from both
protocol slots and are not part of this rollout.

## Paper game

`/play`, or the link `/start play`, opens a person's own paper game in the private chat. Buttons choose the bank, the
share of it that goes on each trade and the leverage; `/play 750` names any other bank. One press starts the game and
Trading Lab plays it: it repeats what its chosen OKX traders open with the person's stake, leaves when they do and
applies the brakes by itself. It places no order. The same message then shows the bank, the open bets, which traders earn
and what was not repeated and why, until the person or the last brake ends the game.

Every 15 seconds the bot asks Trading Lab what people were not told yet (`POST /v1/game/news`) and confirms what it told
(`POST /v1/game/news/acks`), so a restart or an outage delays news and loses none. Openings come silently and together.
A result answers the message of its opening, says in a sentence or two why the bet was won or lost and keeps the
arithmetic under it, folded. Of everything that came at once for a person only the first result or brake rings. Which
message told an opening is kept in `$WATCH_LIST_STATE_DIR/game` until the bet is closed.

The game is open to active brokers and administrators; `PaperGame.open_to?` is the one place that decides it.

`lib/zero_x_da/trading_game` has the words and the screens. It knows Trading Lab's documents and nothing of this bot, so
another bot can take the folder as it is. Its `locales/uk.json`, `ru.json` and `en.json` are the shared catalogue, number
formats and plural forms included; everybody else reads English. A new language is one more file, with every key and
placeholder of the others, and its plural rule in `Copy#form`.

## Catalog and purchase journey

`/buy` loads active products and localized USDT prices from
`GET /v1/products?locale=...&currency=USDT`.

The catalog is grouped from database metadata instead of being truncated to a
fixed first page. Category pages show at most six product buttons plus a stable
previous/categories/next navigation row. Every callback carries only a mode and
stable SKU anchor, so navigation survives process restarts without server-local
session state.

Selecting a product creates an immutable purchase intent snapshot and requests a
core quote. The bot shows the product, USDT amount and `expires_at` before an
explicit acceptance button is available. A selection alone is not represented as
a purchase.

After acceptance the bot executes the durable order. Manual fulfillment normally
returns `pending`; the message clearly says that work is in progress and keeps a
refresh button containing the order ID. The same button can be used after leaving
the chat or after a bot restart. Once the operator completes the task, refresh
renders a final receipt from the terminal order.

The initial catalog contains Telegram Premium 3/6/12 months, Telegram Stars
500/1000/3000, TON, BTC and ETH. Currency rows are exposed separately by the core
and are included in the administrator pricing catalog.

## 0x1 Special for seeds

With `NILX_IDENTITY_URL`, `NILX_PARTNER_TOKEN`, `NILX_LINK_URL` and
`CHANNEL_ASSERTION_SECRET` set, a Special term in the 0x1 subscriptions
category can be bought with seeds from the chat:

```text
offer   -> 0x1 Identity partner account (Telegram account that pressed it)
           sign in / "Bond already has another Telegram" / Bond, wallet, Special
buy     -> only when Identity opens a Special purchase and wallet >= Market price
confirm -> signed price + Bond confirmation -> one replayable Market issuer order
status  -> pending (refresh / cancel) -> processing -> fulfilled = "Paid"
```

The bot never holds or computes a balance, never debits and never grants. 0x1
Identity's issuer worker claims the order, debits the wallet and grants
Special in one transaction, and refuses a Bond that already holds Special.
Market's issuer-order routes trust a customer only through the short-lived
`X-Market-Customer-Assertion` the bot signs after verifying the Telegram update.
Exclusive and the USDT path stay preview-only.

Confirmation is private-chat only and expires after 15 minutes. It binds the
sender, message, SKU, price revision, amount and Bond. Core refuses a changed
price or recipient; the person sees a fresh offer and must confirm again.
Repeated taps replay the existing order, including after the balance was debited
or Special became active. Old unsigned confirmation buttons cannot create orders.

Deploy the Core confirmed-terms API first (`price_id` on denomination prices;
`expected_price_id`, `expected_amount_minor`, `expected_recipient_subject` on
issuer orders). Against an older Core, this bot deliberately offers no purchase.
A configured production bot is supported when its verified Bot API username
matches `TELEGRAM_BOT_USERNAME`; the test identity remains development-only.

### Runtime activation prerequisites

Code delivery does not activate checkout. The production publisher now requires
`PARTNER_LOOKUP_TOKEN` and `CHANNEL_ASSERTION_SECRET` (distinct, at least 32 bytes)
in its GitHub production Environment. Infra maps the partner token to
`NILX_PARTNER_TOKEN` and supplies the public 0x1 URLs. Matching Core and Identity
publication/Infra changes must land together before publishing candidates:

| Component | Required configuration |
| --- | --- |
| Bot | `NILX_IDENTITY_URL`, `NILX_LINK_URL`, `NILX_PARTNER_TOKEN`, `CHANNEL_ASSERTION_SECRET` |
| Market Core | `ENABLE_ISSUER_ORDER_ROUTES=1`, `CHANNEL_ASSERTION_PROVIDERS=telegram`, matching `CHANNEL_ASSERTION_SECRET`, `ISSUER_DIRECTORY_URL`, `ISSUER_DIRECTORY_TOKEN`, `ISSUER_DIRECTORY_PROVIDERS=telegram` |
| 0x1 Identity | `PARTNER_LOOKUP_TOKEN` matching both partner clients, active issuer worker using the same Market environment |
| Catalog | Active Special terms and authoritative seeds denomination prices |

The directory URL ends in `/api/v1/partner/provider-lookup`; the bot identity
URL is the base origin used for `/api/v1/partner/provider-account`.
Set the same `PARTNER_LOOKUP_TOKEN` production secret in `nilx-one/web`,
`0xda-market/core` and `0xda-market/telegram-bot`. Set the same separate
`CHANNEL_ASSERTION_SECRET` in Core and Bot only. Do not reuse the issuer's
`NILX_BROWSER_HANDOFF_TOKEN`: the bot must never receive settlement authority.
Missing settings stop candidate publication before rollout; no placeholders.

Keep development wallet/issuer traffic separate from production. Provision secrets
through the environment's secret delivery mechanism, never in repository files.
Before activation, verify one isolated purchase through the real issuer worker:
correct term, exactly one wallet debit, one receipt and one entitlement; repeat
confirmation and refresh, then verify insufficient funds and existing Special.
The chat purchase does not require an xPing flight, visit or return callback.
The existing production catalog activator selects Special 1 month only; longer
terms stay unavailable unless their catalog policy is separately authorized.


## Telegram Mini App

The Mini App imports `webapp-core` from an exact reviewed Git commit. Opening the
Mini App makes exactly one complete catalog bootstrap request and stores the complete
product array as an immutable snapshot.

Successful Mini App POST responses include top-level `status: "ok"`; failures include
`status: "error"`. The browser verifies that contract and makes the complete owning
section inert with a visible loading state until each write settles.

```text
open Mini App
  -> GET /webapp/bootstrap once
  -> all products loaded
  -> page/search/category/viewport changes in memory
```

Portrait displays six products. Landscape displays twelve, or eighteen on wide
landscape screens. A catalog with 1,488 products therefore has 248 portrait pages,
and moving to page two or page three does not issue another HTTP request.

The BFF validates raw `Telegram.WebApp.initData` on every server action. The
browser never receives the bot token or `MARKET_API_TOKEN`. Explicit quote,
acceptance and order refresh requests reuse the existing `PurchaseFlow`, so core
revalidates the current product, price, quote expiry and internal user ownership.

The Mini App can be exposed through Telegram's private-chat menu button. Runtime
registration is deliberately separate from deployment and gated by
`REGISTER_TELEGRAM_WEBAPP=1`; the default `0` never mutates Telegram settings.

See [`docs/architecture/telegram-mini-app.md`](docs/architecture/telegram-mini-app.md).

## Sign in with aiaiaiai

`/login`, or the deep link `/start login`, connects the person's aiaiaiai account
to the market user of their Telegram account, so signing in at `market.nilx.one`
with aiaiaiai reaches the same user as the bot. Only the production bot offers it:
AIS registers the callback for that bot alone.

```text
/login (private chat)
  -> one-time transaction (10 minutes) on the state volume
  -> Mini App button: auth.aiaiaiai.org/market, OIDC code + PKCE, scope telegram_binding
  -> market.nilx.one/bot?provider=telegram&code=…&state=…  (the bot sees /?provider=telegram…)
  -> code redeemed, EdDSA id_token checked against AIS's JWKS
  -> proof that this Telegram account signed in (below), else nothing is linked
  -> core POST /v1/auth/external/link
  -> the chat is told the outcome; the page closes the Mini App
```

The link needs proof that the person who signed in is the Telegram account that
sent `/login`: AIS's `telegram_binding` claim (the aiaiaiai account is linked to
that Telegram account), or Telegram `initData` from the Mini App, signed for this
bot, naming that account and opened after `/login`. A sign-in button sent on to
someone else proves neither.

Core never merges users. An aiaiaiai account that already has its own market
user, or a market user that already has another aiaiaiai account, is refused
with 409 and the person is told why.

`market.nilx.one/bot?provider=telegram` without a state opens the bot on
`/start login`; every other provider answers 404. Transactions are files under
`$WATCH_LIST_STATE_DIR/sign-in`, named by a hash of the state and taken by an
atomic rename, so a state is spent once even across restarts. No new secret is
needed.

## Localization and pricing replies

Supported interface locales are English, Ukrainian, Russian, French, Spanish and
German. Unknown languages fall back to `en_US`.

The localized administrator pricing form renders current and previous prices,
application timestamps and clickable editor identities without exposing internal
UUIDs in Telegram messages.

Interactive price entry does not use in-process dialog state. The bot sends a
Telegram force-reply prompt containing the selected SKU context. A reply remains
recoverable after a restart, while an unmatched numeric message receives an
explicit instruction to start or resume the pricing command.

## One-click development stack deployment

The manual GitHub Actions **Deploy complete Market development stack** workflow in
`.github/workflows/deploy-stack.yml` coordinates the producer-owned manual
deployments in dependency order:

1. `core`: API, migrations, FX and pricing workers;
2. `webapp-core`: its isolated, private static service through infra.

The bot itself (`market-bot-test`) is not dispatched: infra delivers it automatically
from its `master` CI (see *Automatic development delivery*). The orchestrator still
refuses to run unless the bot's exact `master` CI is green and `webapp/app.js` pins
the `webapp-core` master SHA.

Before any activation, the orchestrator checks each repository's current
`master` commit and successful **push-triggered Full CI for that exact SHA**. It
also refuses deployment unless `webapp/app.js` pins the exact `webapp-core`
master SHA. Each dispatch carries a per-run correlation ID; the orchestrator
waits for that particular downstream workflow to complete successfully before
proceeding. The existing manual producer workflows remain usable individually.

Configure GitHub Environment `development` in `telegram-bot` with the secret
`MARKET_ORCHESTRATION_TOKEN`: a fine-grained GitHub token with **Actions: read/write** and **Contents: read** on the three
`0xda-market` repositories (the bot is only read). GitHub supplies repository metadata access
implicitly. No VPS SSH secret is used by this orchestrator. Core and WebApp
continue to own their scoped `INFRA_DEPLOY_TOKEN` and delegate
activation to `aiaiaiai-org/infra`, which owns the target server and SSH
credentials.

**Required merge order:** infra workload/correlation support → Core and WebApp
producer workflows → this orchestrator. Refresh and review the pinned WebApp
revision in `webapp/app.js` after merging the WebApp changes. Deployment
remains an explicit, separate, manual operation and currently targets
**development only**; production release activation is out of scope.

## Automatic development delivery

`market-bot-test` is delivered by infra on its own (`aiaiaiai-org/infra`
`docs/automatic-delivery.md`); the bot needs no `INFRA_DEPLOY_TOKEN` for it.

- After push CI passes on `master`, the `publish-development` job in `ci.yml`
  (Environment `development`) pushes `ghcr.io/0xda-market/telegram-bot:<sha>` and the
  envelope `:<sha>.secrets`, and attests both.
- The envelope holds exactly the names in the `market-bot-test` contract:
  `TELEGRAM_BOT_TOKEN`, `TELEGRAM_WEBHOOK_SECRET`, `MARKET_API_TOKEN`, `TRADING_LAB_TOKEN`,
  `TELEGRAM_BOT_USERNAME`, `PUBLIC_URL` and `MARKET_API_URL`. It is encrypted with `age` to
  the `edge-prod-1` `encryptionRecipient`.
- One-time setup: in the package settings, under *Manage Actions access*, give
  `aiaiaiai-org/infra` **Read**.
- **Reconcile deliveries** in infra deploys the head every 15 minutes, or on dispatch.
- The former manual `deploy-vps.yml` dispatch path and its `INFRA_DEPLOY_TOKEN` are removed.

## VPS deployment

The VPS is the canonical runtime. The old Render Blueprint is not part of the
supported deployment path.

Current automation is development-only:

- `master` deploys to the GitHub `development` environment after green CI;
- the runtime file is
  `/opt/0xda-market-bot/environments/development/shared/.env`;
- the bot binds to `127.0.0.1:10001` and joins the private edge network as
  `market-bot`;
- an inactive environment is staged without switching the active marker;
- an active refresh is health-gated and attempts to restart the previous release
  on failure.

Production directories remain reserved, but production deployment is not enabled
by the current workflow. Enabling it requires a separate reviewed change paired
with the core release path.

See [`deploy/vps/README.md`](deploy/vps/README.md) and the core
[`deploy/vps/OPERATIONS.md`](https://github.com/0xda-market/core/blob/master/deploy/vps/OPERATIONS.md).

## Environment variables

The active bot runtime file contains:

- `DEPLOY_ENV` — `development` or `production`, matching its directory
- `PORT` — internal Puma port, normally `10000`
- `TELEGRAM_BOT_TOKEN` — token for the exact environment bot
- `TELEGRAM_BOT_USERNAME` — bot username without `@`; recommended for stable
  runtimes so Rack boot does not depend on Telegram availability
- `TELEGRAM_WEBAPP_AUTH_MAX_AGE_SECONDS` — maximum accepted age of signed Mini
  App init data, default `3600`
- `TELEGRAM_WEBHOOK_SECRET` — webhook request secret
- `MARKET_API_URL` — matching core URL, normally
  `https://0xda-market.nilx.one`
- `MARKET_API_TOKEN` — matching core `PUBLIC_API_TOKEN`
- `PUBLIC_URL` — `https://0xda-market.nilx.one/bot`
- `REGISTER_TELEGRAM_WEBHOOK` — explicit webhook registration gate
- `REGISTER_TELEGRAM_WEBAPP` — explicit global Mini App menu-button registration
  gate, default `0`

When `TELEGRAM_BOT_USERNAME` is absent, the process calls Telegram `getMe` once
during boot, validates the returned username and then serves a static redirect.
Production and development must use distinct Telegram, webhook and core API
tokens.

Runtime values live only in protected VPS `.env` files.

## Scheduled price digest

`bin/send_price_digest` sends the price proposal to active administrators at
07:00 Central European time. The script itself chooses the correct 05:00 or 06:00
UTC candidate run for CET/CEST.

The VPS systemd timer runs both candidate hours. It executes only when
`production` is the active environment and the production bot container is
healthy. Development runs are skipped without sending anything.

Install or refresh the timer on the VPS:

```sh
cd /opt/0xda-market-bot/environments/development/current/deploy/vps
sudo ./install-systemd.sh
systemctl list-timers 0xda-market-price-digest.timer
```

Inspect a run:

```sh
journalctl -u 0xda-market-price-digest.service --since today
```

Manual application-level run:

```sh
FORCE_PRICE_DIGEST=1 bundle exec ruby bin/send_price_digest
```

## Local development

```sh
bundle install
bundle exec rake

DEPLOY_ENV=development \
TELEGRAM_BOT_TOKEN=... \
TELEGRAM_BOT_USERNAME=market_development_bot \
TELEGRAM_WEBAPP_AUTH_MAX_AGE_SECONDS=3600 \
TELEGRAM_WEBHOOK_SECRET=... \
MARKET_API_URL=https://0xda-market.nilx.one \
MARKET_API_TOKEN=... \
PUBLIC_URL=http://localhost:9292 \
REGISTER_TELEGRAM_WEBHOOK=0 \
REGISTER_TELEGRAM_WEBAPP=0 \
bundle exec rackup
```

The Mini App shell imports one exact `webapp-core` revision. Core serves only the
backend bootstrap and lifecycle APIs; it does not serve browser assets.

Check health:

```sh
curl http://localhost:9292/health
```

## Versioning and releases

Stable releases use Semantic Versioning tags such as `v0.1.0`. Notable changes
are curated in [CHANGELOG.md](CHANGELOG.md); promotion and rollback are documented
in [RELEASING.md](RELEASING.md).

### Trading Lab weekly digest preview

`bin/send_weekly_digest_preview` reads a one-message preview intent from
`prism-hub-preview-trading-digest --workspace market --channel
weekly-digest-preview` on stdin. The bot accepts only that context, and Hub
keeps no client default, so the operator passes it. By default it reports only the
number of active Market brokers/admins with a matching private Telegram
identity and chat binding; it does not call Telegram. `--send` is a manually
authorized one-off and requires a Telegram token. Receipts go to
`WEEKLY_DIGEST_PREVIEW_RECEIPTS_PATH`, or by default to
`weekly-digest-receipts.pstore` in `WATCH_LIST_STATE_DIR`. `--audience admins`
sends to active admins only, for a test; the default `brokers` means every active
broker and admin. Chats a test already reached are not sent the same issue again. Keep the same
intent and receipt file when checking the run. An ambiguous send is never
retried automatically (exit 3). A send Telegram refused, such as 429, counts as
`failed` (exit 4), and running the same intent again tries only those chats. No schedule or other recipients are enabled here.
