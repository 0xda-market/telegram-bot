<!-- © 2026 aiaiaiai · aiaiaiai.org -->

# Trader Watch subscriptions

`/legend` opens a guide to the symbols, arrows and trading terms used on Trading Lab cards.
The guide follows the chat language (Ukrainian or English) and appears in the Trading Lab command menu.

Active brokers and admins can use `/watch` in a private Market bot chat to follow or
unfollow OKX lead traders. The bot shows the trader's 90-day summary after each action.
Trading Lab stores the subscription under an opaque owner reference derived separately
from copy-replay jobs. A trader the broker already follows is shown in the menu as
"following" with an unfollow button.

After following, and in `/watch_list` for every trader the broker follows, the bot states the trader's
**record for a follower**: what following him through Trading Lab's signals has paid, not his own
leaderboard record. It is read from Trading Lab's `GET /v1/watch/traders/<code>/scorecard` (one quick read
of its database per trader, reused for a minute) and shows a verdict, with the numbers once there is enough
data: `🟢 rarely misses` (the hit rate's lower bound is at least 60% over 20 or more trades), `🟡 mixed`,
`🔴 not copyable` (a follower loses money however often the trader wins) or `⏳ not enough data (n of 20
trades)`. A record Trading Lab cannot give is left out; it never blocks a screen.

`/bank` shows, to the same active brokers and admins in a private chat, Trading Lab's **paper bank** and its
**screener's choice** in one message: the bank's start and rules, equity and return, closed trades with wins,
losses and drawdown, open copies with their unrealized result and the result per trader
(`GET /v1/paper/bank`), then the traders the latest screening chose with what a follower would have made, the
drawdown and the number of trades (`GET /v1/screen/leaders?limit=10`). The bank is virtual money following the
screener's choice live; the message says so, and that it is no advice. A part Trading Lab cannot give is said to
be unavailable while the other is still shown. `/bank` sends and pins a fresh card even if the previous
card is still editable by the bot after the user clears their history, and removes the previous card only once the
new one is pinned. The shared Prism Bot engine (`prism-bot-core`) decides these steps. While the owner still has
access, the bot checks it every minute and edits the same message when the displayed data changes. If the
message disappears, the chat is deleted or the user blocks the bot, automatic edits stop after Telegram
reports the failure. Running `/bank` in an accessible chat creates a fresh card.

An active admin also sees the BTC five-minute paper experiment there (`GET /v1/paper/quant`): one line with its
result, one with how that compares with luck and which day of the week it is, or that the recording is silent. A
first button opens the experiment's screen in the Mini App. When Trading Lab cannot give the experiment, or nothing
is recorded yet, the admin sees the card of a broker.

`/watch` and `/watch_list` share one other card. Each command sends a new card at the bottom of the chat,
then tries to delete the previous card. Telegram limits message deletion to within 48 hours of sending.
Buttons on the active list edit it in place. The bot also removes the user's `/bank`, `/watch` and `/watch_list`
messages after handling them in the private chat. Every command answers at once with a loading message that is
then edited into the list, or into the Trading Lab error.

Each followed trader in `/watch_list` is a numbered block of text whose name is a link (a button cannot hold the details).
The link opens this bot with `/start watch_<code>`, built from the bot's own configured username
(`TELEGRAM_BOT_USERNAME`), and shows that trader's card; names are HTML-escaped, link previews are off, and the
length limit counts the text without its tags. List actions include discovery, bulk unfollow
with confirmation and the screener. Buttons of lists sent before the cards (follow, unfollow per trader) still work.
A followed trader's block gives his verdict, his latest bet (instrument, side, how long ago, and the
result in USDT; an open bet shows its running result), the share of his newest closed positions that ended in
profit, and his return over 7, 30 and 90 days; an offered trader's block gives his 90 day return, that share and his
latest bet. Bare `/watch` is the same screen as
`/watch_list` and is not in the command menu; the main panel is `/bank`. The numbers come from Trading Lab's
`GET /v1/watch/traders/<code>/activity`, which reads OKX at its own pace, so the list asks for four traders at a
time and waits at most seven seconds: a trader whose activity is not ready is listed without it and has it on the
next view. A long list drops the 7/30/90 day lines, then the latest bets, before the text would pass Telegram's
limit.

The subscription overview does not query the leaderboard. **Find traders** opens a separate
view in the same message. It shows up to three OKX candidates in leaderboard order, excluding
followed traders and recent observability refusals. The candidate name button opens the trader card by callback,
without sending a chat command or subscribing. The follow button refreshes the count and candidates. The Hide button
updates the same message and skips that trader for this broker for seven days without changing any subscription.
Trading Lab stores the preference under the shared Market account, not the Telegram chat. Clients use the same
private Lab hide API. The OKX leaderboard and subscriptions are unchanged. Roll out the Lab API before the bot;
if the saved preferences cannot be read, discovery shows a retry rather than unfiltered recommendations.
**Hidden traders** in the subscription overview lists active hides and expiry times. **Restore** removes only
that trader’s account-wide hide without creating a subscription. A trader card for someone not followed offers
**Follow** and **Hide** side by side (**Restore** once hidden); both edit the card in place.
With 19 of 20 subscriptions the broker can still choose from three. At capacity only the back
button remains on the discovery screen. Missing metrics appear as a dash.

Unfollowing a trader shows "You unfollowed" with an Undo button for three seconds, then the same message
turns into the list (the trader is not offered straight back and an older list is replaced); a late Undo is
answered with a notice and the card shows the real state. A button below unfollows everyone, but only after a confirmation that names the
list it was drawn from: an older message whose list has since changed refreshes instead of deleting.
If the bulk removal stops half-way the screen shows what is left. The limit is Trading Lab's per-broker limit
(20 subscriptions, 50 traders in all). All three commands appear in the menu for brokers and admins
when Trading Lab is configured for the bot.

The opening delivery contract uses the Prism feed in Trading Lab and the private Market
route in Prism Hub. Delivery activation depends on the remaining Trading Lab #28 work
and the Market delivery adapter.

## Preview

An operator can run `bundle exec ruby bin/preview_trader_watch` to check the first
ten pending openings against the Hub preview route and its installed Porter.
Set the existing Lab origin and token plus `PRISM_HUB_BASE_URL` and a separate
Market Hub credential in `PRISM_MARKET_HUB_TOKEN`. The command outputs a count
after the batch succeeds. Repeating it can render the same pending rows.
It never acknowledges the feed, resolves users, or sends Telegram messages.

## Prism delivery endpoint

Prism Hub delivers a rendered Trader Watch opening through this bot with
`POST /api/v1/delivery` (Hub's `HttpBotDeliveryGateway` contract). Nothing about it is
configured by hand. At start the bot makes a random secret, keeps it in memory to check
incoming deliveries and registers it with Hub together with its own address
(`PUT /api/v1/delivery-endpoint`, prism-hub#86): the origin and path of `PUBLIC_URL`. Hub stores
the secret sealed and sends it back in `x-prism-bot-delivery-secret`. The only credential is the
one the bot uses to call Hub: `PRISM_MARKET_HUB_TOKEN`, a production Environment secret that the
publication workflow seals into the bot's envelope, and `PRISM_HUB_BASE_URL`, which infra's contract
sets. Its Hub principal needs `delivery_endpoints:manage`. Without those two values the route does not
exist. Publication fails if the secret is missing, like every other production secret.

- A restart makes a new secret and registers it again; deliveries between the restart and the
  registration are refused (401) and retried by Hub. Registration retries with a growing pause
  (up to 5 minutes) until Hub accepts. The bot runs as one process; a second instance would replace
  the first one's registration.
- Only a plain message to a private chat is accepted: `chat_id` (positive), `message_thread_id`
  null, `text` (1–4096 characters) and a 64-hex `idempotency_key`. Edits, deletes, pins and
  group threads are refused with 400.
- The answer is `{"status": "ok", "delivery": {"idempotency_key", "provider_message_id"}}`. A retry
  with the same key returns the first message id without sending again. The record lives in
  memory, so a restart during a retry can deliver twice (at least once).
- Telegram's rate limit is answered with 429 and `retry_after_seconds`. A blocked bot or a
  missing chat gets 400 `bot.telegram.recipient_unavailable`, which Hub treats as final. Any
  other Telegram failure gets 502, which Hub retries.

## Delivery of Trader Watch news (the relay)

`PrismOpeningRelay` carries Trading Lab's news of a followed trader to the brokers who follow that trader. It
asks for schema 2 of Trading Lab's Prism feed, which holds three kinds, each with the trader's record:

- **an opening** (`trading.lead-opening`, v2): the trader's stake (margin, leverage, size, entry), the entry
  a follower could have had at the moment of the signal and how much worse than the trader's own it is;
- **a close** (`trading.lead-close`): once OKX's history confirms it, the trader's result, what a follower
  would have made (or why that is unknown) and how long the trade lasted;
- **a losing streak** (`trading.lead-loss-streak`): consecutive losing closes, newest first.

**Deployment order.** Trading Lab first (it serves schema 2 only on request, so the old feed is unchanged),
then Prism Porter and Prism Hub (which must accept the three kinds), and the bot last: a bot that asks for
schema 2 before Hub accepts it has its news refused as `undeliverable`.

The relay runs only when Trading Lab and Hub are both configured (`TRADING_LAB_ORIGIN`, `TRADING_LAB_TOKEN`,
`PRISM_HUB_BASE_URL`, `PRISM_MARKET_HUB_TOKEN`), as one poller every 15 s. A Hub that has not been updated refuses a v2 opening; the relay then sends the same opening once more in its
original form (without the stake, quote and record), so a Hub that lags behind never costs the openings people
already receive. A close and a losing streak have no older form, so an old Hub's refusal of them stands.

For an opening, as before:

1. It reads pending openings from Trading Lab's Prism feed (`GET /v1/watch/prism-notifications`). Each
   belongs to an opaque owner reference.
2. It finds which active broker or admin that reference is (the same HMAC the subscription uses), who
   must have a private Telegram chat. Trading Lab never learns who it is; Hub never learns the reference.
3. At the broker's first delivery it sets them up in Hub, once and idempotently: a Hub identity and
   personal workspace (`/api/v1/actors/onboard`), the bot's instance there, and the broker's private chat
   bound to the `market.trader-watch` channel. This is the first time a broker exists in Hub, and it
   happens only because they follow a trader and are a broker. It is remembered until Hub refuses it.
4. It sends the opening, rebuilt to its public fields only, to `POST /api/v1/trader-watch/private-delivery`.
   Hub renders it with Prism Porter and sends it to the chat through this bot's `/api/v1/delivery`.
5. It acknowledges to Trading Lab (`POST /v1/watch/prism-notifications/acks`): `sent` once Hub accepted it,
   `undeliverable` when it can never be delivered (the owner is not a broker with a private chat, the
   opening is invalid or expired, Hub refuses the destination twice). If Hub cannot be reached or Market
   cannot be used, nothing is acknowledged and the opening stays pending until Trading Lab's 15-minute window
   closes. After such a failure the poller backs off up to 5 minutes. A credential Hub does not accept leaves
   everything pending.

Any other failure belongs to the one person it happened to. Their news stays pending and is tried again after
30 seconds, then after twice as long each time, up to 5 minutes, while everyone else's news goes on. The log
names it with Hub's stable code (`delivery failed http_503 unavailable hub.bot.delivery.rate_limited`), and
`bin/relay_probe` counts how the running relay's deliveries ended since the bot started (`deliveries`, kept in
`relay-deliveries.json` in `WATCH_LIST_STATE_DIR`). Neither names a person.

The opening card offers **Enter** (uk: «Зайти»), **Follow**, and **Hide**. Enter accepts the
Trading Lab plan, reserves its paper margin, and pins the same card. Follow pins an observation.
When Trading Lab confirms the trader's close, the accepted card shows the exit and the bot sends a
short reply asking the user to close the paper copy. The reply, card and acknowledged summary share a paper estimate using the accepted
entry, margin and leverage at the trader's confirmed exit. Fees and slippage use the plan's per-side
rates on entry and exit notionals. Return is relative to margin. Funding and actual fills are unknown.
Missing rates yield a before-cost figure only. Missing exit or plan data yields no estimate. A pin Telegram refuses at close does not hold back that reply. **I closed it** acknowledges the reminder and unpins the card.

Every opening becomes such a card, even when Hub refuses its record (the refusal is logged and only
the record is skipped). Until someone acts on it, the card refreshes every minute from Trading Lab's
`opening_status`: the public ticker and position-direction move are on separate lines, then the timeline
(newest event groups first), then the original opening text, with the same buttons. The opening group
shows the trader's entry and the signal quote on separate lines; the delay uses the recorded observation
time, not Telegram delivery. The ticker stays visible
when the trader’s entry is unknown. If the card reaches Telegram’s text limit, middle events are omitted
from the card. When the trader closes, the relay replaces the card with the full close and the delivery
endpoint sends a short reply, «⏹ Трейдер … закрив». The persisted receipt deduplicates replies.

Delivery is at least once. Nothing here places or copies an order. Each item is rebuilt from a fixed list of
public fields per kind (nested stake, quote and record included) before it reaches Hub, and one that does not
fit its kind is acknowledged `undeliverable` without being sent. `suggestion` notifications use the other feed
and are not carried by this relay.


## /trades

`/trades <code> [MU] [long|short] [7d|30d|90d]` (brokers and admins, private chat; the words after the code in
any order, each once) shows one page of the trader's closed trades, newest close first, under a summary of every
trade the filter admits. The path is the same as for trader news: Trading Lab gives the page
(`GET /v1/watch/traders/<code>/trades`, `trading-lab.trader-trades.v1`), the bot rebuilds it from a fixed list of
fields and hands it to Prism Hub as a `trading.trader-trades` artifact, Porter renders it, and Hub delivers it back
to this bot's endpoint, which draws **⬇️ Ще 20** (only while older trades exist) and **🔄 Оновити**.

What the page shows (trader, filter, cursor and the message it is in) is a Prism record of kind
`trading.trader-trades`, issued on the first page and superseded on every later one. Its subject is a digest of
the chat and the button's number and names no person. A press reads the record back
(`POST /api/v1/records/read`) and replaces the same message with the next older page, or the newest one again;
the bot keeps no copy. A press on a message that is not the record's page is answered «Ця сторінка вже не
оновлюється». If Prism cannot keep the record, the page is still shown and the failure is logged; only its
buttons will not find it. Pages never repeat or reorder: a trade closed meanwhile shows on top after Оновити.
