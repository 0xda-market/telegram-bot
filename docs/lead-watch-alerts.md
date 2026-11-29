<!-- © 2026 aiaiaiai · aiaiaiai.org -->

# Trader Watch subscriptions

Active brokers and admins can use `/watch` in a private Market bot chat to follow or
unfollow OKX lead traders. The bot shows the trader's 90-day summary after each action.
Trading Lab stores the subscription under an opaque owner reference derived separately
from copy-replay jobs.

The opening delivery contract uses the Prism feed in Trading Lab and the private Market
route in Prism Hub. Delivery activation depends on the remaining Trading Lab #28 work
and the Market delivery adapter.

An operator can run `bundle exec ruby bin/preview_trader_watch` to check the first
ten pending openings against the Hub preview route and its installed Porter.
Set the existing Lab origin and token plus `PRISM_HUB_BASE_URL` and a separate
Market Hub credential in `PRISM_MARKET_HUB_TOKEN`. The command outputs a count
after the batch succeeds. Repeating it can render the same pending rows.
It never acknowledges the feed, resolves users, or sends Telegram messages.
