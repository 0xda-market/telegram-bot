<!-- © 2026 aiaiaiai · aiaiaiai.org -->

# Trader Watch subscriptions

Active brokers and admins can use `/watch` in a private Market bot chat to follow or
unfollow OKX lead traders. The bot shows the trader's 90-day summary after each action.
Trading Lab stores the subscription under an opaque owner reference derived separately
from copy-replay jobs.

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
