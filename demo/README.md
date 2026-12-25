# OKX demo copy

Acceptance contract in `0xda-market/docs` under `trading-lab/00-okx-single-trade-demo.md`.
Market owns this standalone Python 3.12 process in telegram-bot/demo.
Rack only sees a private Unix socket. The worker must run even when chat delivery is down.
No workload, live mode, credential provisioning or deployment is enabled by this PR.

## Isolated test

Run python3 -m unittest discover -s demo from the repository root.
The synthetic tests require no network or credentials. Run the existing bin/ci for Ruby and browser coverage.

## Pilot environment

Use the production Telegram bot (@zeroxda_market_bot) and production Trading Lab
for the authorized pilot. With `DEPLOY_ENV=production`, config.ru enables
`/login` through production 4x-ais. Pairing depends on that verified identity.
Leave the demo socket and chat settings unset on other bot deployments.

Only the designated private chat participates. The worker publishes the validated
DEMO_CHAT beside its Unix socket after checking the account and the ledger binding.
The production bot reads this file through a read-only volume. An optional
OKX_DEMO_CHAT on the bot must match. Execution stays on OKX Demo
Trading with virtual funds throughout the pilot.

## Integration under review

Use a dedicated empty OKX demo account, net mode, isolated 1×, one linear USDT swap.
Do not share the account with other executors or manual orders. Only the internal
50 USDT experiment ledger can allocate margin. Profit cannot increase that ceiling.
The account may have more demo funds. One operator and one deployment per ledger.

Run python3 demo/service.py under supervision. Provide a persistent private DEMO_DIR
and DEMO_SOCKET in a separate shared runtime directory. Mount only the socket directory
read-only in Rack. The worker drops to UID 10001. Only the existing root bot container may read the IPC volume. Set DEMO_CHAT,
DEMO_UID, DEMO_SYMBOL, DEMO_KEY, DEMO_SECRET and DEMO_PASSPHRASE in the worker only.
Use demo API keys with read and trade permissions. Reject withdrawal permission.
All private order requests use x-simulated-trading 1. Public leader reads are separate.

Policy inputs are positive integers with the DEMO_ prefix. QUOTE_MS, SIGNAL_MS,
ALERT_MS and TTL_MS are freshness, escalation and confirmation limits in milliseconds.
DRIFT_BPS, STOP_BPS and SLIP_BPS are basis points. LOSS and TOTAL_LOSS are USDT.
Missing policy stops startup. Protection is mandatory on the first reconciled snapshot.
Create a pause file in DEMO_DIR to inhibit queued entries. Leave reconciliation running.
After timeouts inspect the journal and exchange orders by client ID. Never delete
the database or replay an unknown write. A blocked copy retains its slot.
Order requests expire on OKX after 5 seconds. If OKX still reports that an order does
not exist 15 seconds after submission, the write is known to have failed. A failed exit
is sent again under a new client ID until OKX accepts it. A failed entry releases the
slot only with no position, pending order, stop or fill. Other errors stay blocked.
Keep the worker clock synchronized.
Confirm actual positions and pending orders independently before recovery.

Set OKX_DEMO_SOCKET on the production bot. The pilot stays hidden until the chat file exists and the worker accepts connections.
Use /okx to start native AIS sign-in or registration, then /okx for explicit pairing.
Use /okx_status for a fresh copy of the last card if the original was deleted.
The bot supplies a digest of the verified pairwise subject only after Core accepts
the Telegram binding. The worker binds it to a single preconfigured chat, opaque
Market owner and verified demo account. No email matching, password import or
automatic reassignment. A key rotation affecting the owner reference requires review.
Preprovisioned demo pairing does not prove ownership of a personal OKX login.

Optional OAuth requires OKX broker approval. Set OKX_UID to the expected personal
UID before first pairing and provide OKX_CLIENT_ID, OKX_CLIENT_SECRET, OKX_AUTH_PATH,
OKX_TOKEN_PATH, OKX_REDIRECT and OKX_READ_SCOPE in the worker. Register the exact HTTPS
callback ending in /bot/okx/callback and redact its query in proxy logs.
Verify the approved paths, form exchange, read scope, returned token schema and
account/config UID against the partner contract before enabling. No Fast API key
creation. Return to /okx and confirm the masked UID. The OAuth token is discarded.
This is a Market binding. AIS remains the issuer and owns signup. OKX is not a
standalone AIS sign-in provider. Changing account mappings requires a reviewed migration.

## Demo acceptance still required

Select the separate OKX DEMO button on a fresh opening. Choose 5, 10 or 20 USDT,\nor enter a custom margin from 5 to 20 USDT (up to two decimal places). The bot\naccepts a private reply to its signed amount prompt for ten minutes. The worker\nindependently checks the same bounds, minimum order size and risk budget.\nReview the actual preview and explicitly confirm it; amount selection alone\nnever queues an entry. Back discards the preview and returns to amount selection.\nPublish the matching worker before activating the bot's custom amount flow.
Record the leader ID, observation, approval, order/fill timestamps, stop evidence,
leader history close and final account snapshot privately. Verify no residuals.
The entry uses fill-or-kill. A changed price invalidates terms. Leader reductions
do not resize this copy. Missing history retains protection and manual exit.
Only matched fills and posted bills settle a copy. Missing evidence, more than
one page of private fills/bills, conflicting positions or unknown order outcomes
may require operator investigation. Credits outside USDT execution fees and
funding are excluded. Verify late funding, stop-generated order identifiers,
fee groups and attached stop support on the selected demo instrument. Test
callback redelivery and deleted messages in the designated production chat.
Verify restart recovery locally with simulated responses. During an authorized
pilot worker restart, verify that the same ledger resumes reconciliation.
The Mini App shows read-only history on load and manual refresh. Confirm the
pilot's account mapping and end-to-end results before enabling for anyone.

## Container delivery

The manual Publish OKX demo worker workflow requires the current master push CI.
It builds only demo/Dockerfile and attests ghcr.io/0xda-market/okx-demo and its
separate encrypted envelope. Configure DEMO_CHAT, DEMO_UID, DEMO_KEY, DEMO_SECRET
and DEMO_PASSPHRASE as production environment secrets for this preprovisioned
pilot. Partner OAuth is outside this deployment. Never put keys into the bot
image, its runtime environment or its release envelope.

Infra owns market-okx-demo on edge-dev-1. Its two named volumes must be mounted
before startup. The pilot binding survives replacement and refuses a different
chat, demo UID or instrument. The Docker health probe checks socket responsiveness
and recent reconciliation progress. It does not certify trading profitability
or exchange availability. CI runs bin/test-okx-demo-worker with Docker networking
disabled and a stubbed account read to exercise the real bot-to-worker socket,
read-only permissions and pairing across container replacement.
