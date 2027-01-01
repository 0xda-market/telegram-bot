# OKX live spot pilot

Disabled by default. This is a single operator's dedicated OKX account. The paper engine, demo worker, leader signals and Telegram payments have no execution authority. There is no automatic copy, stop, short, withdrawal or conversion. An IOC order tries the quoted best price or better once. An old price may yield no fill. The one exception is a stop, which the owner confirms once and the worker then finishes on its own. Check actual holdings directly on OKX if the app is unavailable.

## Private deployment contract

Build the worker with the live directory as its Docker context. Run one instance and one bot notification loop. Mount a durable, private local volume at /state for SQLite and its lock. Share only /run/live with the bot, read-only on the bot side. Use the same numeric UID for the socket and prepare both directories with owner-only access. Do not expose a network listener. Keep the worker state and socket separate from demo.

- Worker only — LIVE_ENABLED=yes, LIVE_UID (OKX UID), LIVE_CHAT (owner's private Telegram ID), LIVE_CAP_USDT (required positive rolling 24 h gross request cap up to 100), LIVE_KEY, LIVE_SECRET and LIVE_PASSPHRASE. Use a dedicated IP-restricted key with read and trade only, borrowing off, spot mode, www.okx.com region. Inject secrets at runtime. Never mount them into the bot.
- Bot only — production, Trading Lab configured, OKX_LIVE_ENABLED=yes, OKX_LIVE_CHAT matching LIVE_CHAT and OKX_LIVE_SOCKET=/run/live/worker.sock. Only an active admin with a verified Telegram session up to ten minutes old can use it. The chat code is a confirmation in the same Telegram account, not independent authentication.

## Operation and recovery

External deposits start inside OKX. Every poll checks the latest 100 USDT deposits for newly successful records timestamped since initialization. A long outage or a deposit initiated earlier can miss this window. Funding → Trading moves existing USDT within the account. All requested amounts including transfers, sells, unfilled or rejected attempts count toward the shared cap for 24 hours. It measures requested notional before fees, not maximum loss. Only a stop is exempt from the cap.

**Stop.** The owner confirms one code. The worker then sells all available BTC in the Trading account at the best bid, one IOC order at a time and without a price floor, and moves all available USDT from Trading to Funding. It takes whatever that account holds, so use a dedicated one. BTC below the OKX minimum stays. A stop can be confirmed while an earlier request is unresolved, and starts once that request is settled. It survives restarts and blocks buys, sells and transfers while it runs. Each bot poll checks the administrator role before allowing another step. Revocation cancels the stop, while outstanding requests still reconcile. After 20 requests it reports the remaining balance. After one hour it stops submitting and asks the operator to verify holdings, even when an earlier request remains unresolved. The USDT stays inside OKX, and withdrawing it is always manual.

Polls reconcile using clientId or clOrdId. Unknown writes block further submissions across restarts. Only explicit refusals of the original write, a matching terminal status or the owner's release close the pending request. A lookup error, missing history or an empty bill page cannot prove non-execution. See the [OKX error codes](https://www.okx.com/docs-v5/en/#error-code). Never resend, reset the database or change its owner to clear a pending request. If the venue cannot establish a terminal state, disable entry, preserve the database and reconcile manually with OKX history and support.

**Release.** Check the exact request in OKX order, fill and transfer history. A private code allows the owner to record non-execution manually from one minute until six days after submission. Both preview and confirmation require the displayed ID and a fresh order miss (51603 with an empty list) or a successful empty transfer lookup. OKX does not document an unknown-transfer response. An empty lookup alone never proves non-execution. Check the account independently and keep the lock if uncertain. Errors, expired history and previously acknowledged requests remain locked for reconciliation. A waiting stop resumes automatically after release. Pre-upgrade pending requests have no recorded eligibility and require reconciliation.

The bot retries unacknowledged messages and may duplicate one after a delivery timeout. Ending the bot loop also pauses reconciliation. Disabling the feature does not close any holdings.

Run python3 -m unittest discover -s live from the repository root. Tests use a fake venue. Before activation verify socket permissions, owner binding, account permissions, durable state and notification delivery in isolation. Deployment and any real-money test require separate authorization.

<!-- © 2026 aiaiaiai · aiaiaiai.org -->
