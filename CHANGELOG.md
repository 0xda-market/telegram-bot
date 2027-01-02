# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- A person's own paper game for brokers and administrators: `/play` chooses a bank, a stake and a leverage and starts it,
  and Trading Lab repeats its chosen OKX traders with that stake. The bot writes what was opened, what every bet earned
  or lost and why, when the brakes change, how the week went and how the game ended, in Ukrainian, Russian or English.
  The words are a catalogue of their own in `lib/zero_x_da/trading_game`, ready for another bot. Needs Trading Lab's
  `/v1/game`; without it `/play` says that the lab does not answer.
- Mini App, administrators only: the BTC five-minute paper experiment. A card in Trading Lab shows the paper result
  against the reach of luck; its screen adds the line over time, trades, models and the recording's gaps. The card
  says in plain words when there are too few trades, the recorder is silent, nothing is recorded, the balance is
  low or a week is over. It refreshes every five minutes while visible and keeps offline data only in memory. The line reads hour by hour under a
  finger, a mouse or the keyboard. Needs Trading Lab's `GET /v1/paper/quant`.
- The bot writes to an administrator about the BTC paper experiment when asked to. A switch on its screen turns on
  a message when the recording goes silent, when it is back and when a week is recorded, each sent once. `/bank`
  shows administrators the experiment in two lines. Buttons in the chat open its screen.
- A watched or followed position card is a living timeline. On top: the contract's public OKX ticker price, its move
  from the trader's entry and from the price at the signal, and when OKX last updated it. Below: what happened to the
  position, newest first, always starting from "position opened". Every new status (size change, reveal,
  disappearance, close) also arrives once as a reply to the card. After the close a final block with the result and
  how long the trade lasted sits on top. Needs Trading Lab's `quote` and `timeline` in the opening status; without
  them the card falls back to the trader's mark as before.
- Sign in with aiaiaiai from the chat: `/login` (or `/start login`, which `market.nilx.one/bot?provider=telegram`
  opens) connects the person's aiaiaiai account to their market user through core's link endpoint. The link needs
  AIS's `telegram_binding` or this bot's Mini App `initData` for the same Telegram account; core never merges two
  users. Production only.
- The watch list ranks followed traders by 7-day return (ties keep subscription order) and open lists are refreshed in
  place once per UTC day. Up to three traders are offered while any place is free; filling the last one clears the offers.
- Unfollowing from a trader card is two-phase: "Unfollowing…", then "You unfollowed" with a three-second Undo, then
  the card becomes the list. A late or restart-orphaned Undo is answered and re-renders the card.
- Trader cards: `/watch <code>` and the deep link `/start watch_<code>` open one trader's card (verdict, latest bet,
  win share, 7/30/90 day return) with Follow or Unfollow. The card loads first and is then edited in place; a
  malformed code is answered with a usage hint and never reaches Trading Lab.
- A plan Trading Lab refuses because the trader's leverage is above 20× or fewer than 20 of his trades are measured
  now says so on the card, with the lab's own numbers, instead of failing to draw it.

### Fixed

- Trader card subscriptions show loading, the confirmed state or a persistent refusal. If the activity read or final Telegram edit fails, the result retains a usable subscription action. Deep-link commands are cleared like `/watch`.

- `/watch_list` did not answer: reading a suggested trader's activity built an invalid request path, and the
  failure of any such reading took the whole command down. A failed reading now only leaves that trader without the
  extra lines, and the request is built correctly (covered by a test through the real Trading Lab client).

### Changed

- `/watch_list` names each trader as a link to the trader's card, built from the bot's configured
  `TELEGRAM_BOT_USERNAME`, with names HTML-escaped and link previews off. The per-trader Follow and Unfollow buttons
  are gone from new lists (old ones keep working); the list keeps "unfollow all" and the screener. Bare `/watch` is now
  the same list as `/watch_list`; the main panel is `/bank`.
- The paper bank panel follows the shared Prism Bot engine (`aiaiaiai-prism-bot-core`, built from
  `aiaiaiai-org/prism-bot` with Rust and libclang in the image) instead of rules written in this bot. `/bank` removes
  the previous card only after the new one is pinned, retries a failed pin on the same card, never sends a second
  card after a send whose result is unknown, and `/budget`, `/watch` and background refresh no longer edit a card
  whose content did not change. Stored cards keep their message IDs.
- `/watch` shows the same screen as `/watch_list` (one list with the buttons inside) and is no longer in the command
  menu. Each trader's block also gives the share of his newest closed positions that ended in profit; a trader just
  unfollowed is offered with a Follow again button.
- `/watch_list` shows each trader as a numbered block with a button of the same number: for a followed trader his
  verdict, latest bet (how long ago and the result in USDT) and 7, 30 and 90 day return; for an offered one his 90 day
  return and latest bet. Buttons say Follow or Unfollow. Data comes from Trading Lab's trader activity.

### Fixed

- `/watch` and `/watch_list` send a new card before removing the previous watch card. Buttons on the active
  list edit it in place. The bot clears incoming `/bank`, `/watch` and `/watch_list` commands after handling
  them in a private chat.

### Added

- `/bank` for brokers and admins: Trading Lab's paper bank (virtual 1000 USDT following the screener's choice
  live: equity, return, closed and open copies, result per trader) and the screener's latest choice of traders
  with what a follower would have made. The bot checks the card every minute and edits it when the data
  changes. If Telegram reports that the message or chat is unavailable, the bot waits for a new `/bank`
  command before resuming updates. The card describes the results as simulated.
- Trader Watch states how following a trader has paid a follower, not only his own 90-day record: after
  following and in `/watch_list`, a verdict (rarely misses, mixed, not copyable, not enough data) with the
  hit rate's lower bound and the average result per trade, from Trading Lab's scorecard. The relay now also
  carries the trader's stake and the entry a follower could have had with each opening, a confirmed close
  with its result, and a losing streak (Trading Lab Prism feed, schema 2).

- 0x1 Special for seeds in the chat. The offer asks 0x1 Identity about the
  Telegram account that pressed it: an unconnected account is sent to sign in to
  0x1, and is told when its Bond already has another Telegram account; a
  connected one sees its Bond, wallet and Special. Buy appears only while 0x1
  opens a Special purchase for the Bond and the wallet covers Market's seeds
  price. Confirming places one Market issuer order signed as the verified
  customer; it can be refreshed, or cancelled until 0x1 claims it, and shows
  "Paid" only once Market reports it fulfilled. Exclusive stays a preview.
- Mini App design token layer (`webapp/design-tokens.css`) declaring surfaces,
  edges, text tones, geometry, spacing, motion and accessibility targets, so the
  fluid design direction references named values instead of adjectives.
- One travelling accent lens in the workspace navigation, positioned from the
  selected tab with `:has()` and needing neither a script nor a change to the
  navigation markup owned by `webapp-core`.
- Daypart: the Mini App follows the device's local hour through three discrete
  states that modulate material intensity and accent temperature only. Surfaces,
  text tones, focus and touch targets are identical in every state, so no
  contrast contract depends on the hour. `__ZERO_X_DA_MARKET__.daypart` pins the
  state for reproduction.

### Changed

- The Mini App Trading workspace and its Trading Lab calls (paper replay, OKX
  leaders, copy simulation) are limited to active `broker` and `admin` accounts.
  `paper_trading_enabled` is false for clients, and the server refuses their
  Trading requests instead of relying on the hidden tab.

- The Mini App base surface is now brand-owned and always dark; only the accent,
  the lens and the material highlights derive from the active Telegram theme.
  The app no longer follows a light Telegram theme.
- Fluid material backgrounds declare an opaque colour before any `color-mix()`
  value, so a WebView without `color-mix()` renders an opaque control plane
  rather than one with no background at all.
- `webapp/styles.css` now owns layout and `webapp/fluid-controls.css` owns
  material for the workspace navigation and keyboard confirmation; no selector
  declares the same property in both, so rendering no longer depends on
  stylesheet order.
- Full-height Mini App surfaces use the Telegram viewport height with a `100dvh`
  fallback instead of `100vh`.
- `/apply_price` with a missing or malformed product/amount now starts a short
  dialog instead of a usage hint: the bot asks for the amount when only the
  product is given, and walks through product selection (catalog buttons or a
  typed sku/position/short name) and then the amount when arguments are absent
  or invalid.

### Fixed

- Keyboard focus is now visible in the Mini App: interactive controls render a
  `:focus-visible` ring that does not depend on the fluid material.
- Dialog close and locale-chip controls now meet the 44px minimum touch target.
- Interactive boundaries meet 3:1 against their surface. Two near-black surfaces
  cannot reach that ratio against each other, so inputs, selects, secondary
  buttons and product cards use a stronger control edge while cards and sections
  keep the quieter hairline.
- Prices, quantities, balances and revisions use tabular numerals so operational
  figures stay column-aligned.

## [0.1.0] - 2026-07-19

### Added

- Passwordless Telegram authentication with contextual `/status` responses and
  role-specific command scopes.
- Database-driven `/buy` catalog and admin-only user, server, role and pricing
  commands backed by the market API.
- `/apply_prices` and `/apply_price` workflows plus a daylight-saving-aware
  daily price digest for active admins.
- Retry and cold-start handling for temporary market API failures.
- Separate Render test and production web services and a production digest
  cron service.
- Exact-commit Render deployment verification for both test and production bot
  services, backed by the revision reported from `/health`.

### Changed

- **Breaking:** replaced the `premium_9m` product callback/SKU with
  `premium_12m` to match the core catalog.
- Product and price-form rows now come entirely from the database-backed core
  catalog instead of a duplicated bot template.
- Added `uk_UA` interface and product localization with `en_US` as the default
  fallback.
- Price application forms now show short names, timestamps and internal editor
  UUIDs supplied by the core.

### Fixed

- Kept Telegram webhook handling responsive while the market core wakes up and
  retried transient upstream and non-JSON failures.
- Aligned production/test branch mapping and production environment URLs.

### Security

- Verified Telegram webhook secrets, hid privileged commands from non-admins
  and retained core-side authorization for every admin operation.

[Unreleased]: https://github.com/0xda-market/telegram-bot/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/0xda-market/telegram-bot/releases/tag/v0.1.0
