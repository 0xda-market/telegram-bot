<!-- © 2026 aiaiaiai · aiaiaiai.org -->

# Lead trader alerts

Brokers and admins can follow OKX lead traders and get a Telegram message when one opens a
position. Trading Lab watches the traders, decides whether something is worth telling and keeps
an outbox; the bot decides who is told and how it reads (`LeadWatchAlerts`). Nothing places or
copies an order: a message states facts and the person decides.

- **Who.** Only active `broker` and `admin` accounts with a Telegram chat receive alerts or may
  press a button. Trading Lab knows each of them only as `HMAC(TRADING_LAB_TOKEN,
  "lead-watch-owner:v1:<user id>")`, a domain separate from copy-replay jobs.
- **Delivery.** One background poller (the bot runs one Puma process) reads
  `/v1/watch/notifications` every 15 s, sends each alert and acknowledges it as `sent`. An owner
  who is no longer allowed, or a chat that blocked the bot, is acknowledged `undeliverable`; a
  passing Telegram failure stays pending and is retried until Trading Lab stops handing it out
  (15 minutes). After a failure the poller backs off up to 5 minutes. A kind the bot does not
  know yet is never sent half-understood.
- **Messages and buttons.**
  - `opened`: trader, side, instrument, leverage, entry, size, OKX open time and how late the lab
    saw it; [Unfollow] [Open Mini App].
  - `loss_streak`: the losing trades and the 90-day return; [Unfollow] [Keep].
  - `suggestion`: last-day and 90-day return, win ratio, track record and recent activity;
    [Follow] [Hide] (or [Unfollow] if the broker already follows the trader).
- **Pressing Follow or Unfollow** subscribes or unsubscribes through Trading Lab and edits the
  same message into the result with the trader's 90-day record (return, PnL, profitable days,
  win ratio, last-day change) and the opposite button. Limits and unobservable traders are
  answered in the person's language and leave the message unchanged.

Without `TRADING_LAB_ORIGIN` and `TRADING_LAB_TOKEN` nothing starts and buttons are only
acknowledged. The Trading Lab side is `0xda-market/trading-lab` (subscriptions, freshness policy,
outbox); it must be deployed before this adapter does anything.
