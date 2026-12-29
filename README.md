# logos-monero-wallet-ui

`monero_wallet_ui` — the Monero wallet, as one app: balances, a reviewed send, receive addresses
with a QR, activity, and the wallet management (create · restore · open · close · change password ·
show seed) that Monero GUI keeps under Settings and every Monero wallet ships in the same window.

## Why one app, when the EVM wallet is three

EVM splits its keystore surface off because one vault holds many accounts, several UIs share it,
and **every signature needs the vault password** — so a separate approval surface is a real gate.
None of that transfers to Monero:

- one wallet file is one seed, and the engine holds exactly one open wallet at a time;
- the password is a once-per-session **unlock**, not a per-signature credential, so once a wallet is
  open there is nothing for a signer surface to approve;
- there is no DApp ecosystem asking this wallet to sign.

What actually lets a second app share the open wallet is the **module layer** — `monero_wallet_backend`
and `monero_wallet_core_module` — not the number of UIs. That is untouched.

## Secrets

The wallet password crosses as a **SLOT argument** only; the seed and view key are **SLOT return
values** only, shown once and dropped, and cleared whenever the wallet closes or the user leaves
Settings. Never a `PROP`: a PROP is cached in the replica and broadcast to every connected replica,
so a secret in one leaks by construction. A transaction key shared through `monero.wallet.tx_key`
never reaches the view at all: the backend puts it straight into the intent's answer, and logs only
the txid.

`scripts/check-rep-passwords.py` in `logos-workspace` owns that rule and lists this repo under
`SECRET_SLOTS` (secret SLOTs permitted, any secret PROP refused). **It does not run against this
repo yet**: the gate reports it as `SKIPPED` until the repo is registered as a workspace submodule,
so treat the rule as agreed and locally tripwired, not as enforced. The doctest carries a
deliberately wider substring check in the meantime. Every password field sets
`passwordMaskDelay = 0`.

The review step governs **broadcast**: the engine signed when it built the preview. Nothing here is
offline signing.

## Intents

The app **provides** seven Monero capabilities so another app can reach this wallet. Every one is
asked through `intents_module` (`request(intent, params)`, then `result(handle, receipt)`), and the
requester declares it under `uses` in its own `metadata.json`.

**What a requester gets back.** `ok` with the answer's data, or an error. `intents_module` passes a
provider's `cancelled`, `bad_request` and `failed` on, and turns any other refusal into `failed`; the
reason is in this app's log (`monero_wallet_ui: answered failed: <reason>`), never in the answer. It
adds its own: `unavailable` (no Monero wallet installed, or not allowed), `not_declared` (your
manifest doesn't list the intent in `uses`) and `timeout`. So `failed` says only "not done": each
intent below says what to check before trying again.

**The person decides here, in this app.** A request that needs the person waits on screen until they
answer it, or `intents_module` gives up on it (10 minutes). If this app closes first, it is answered
`cancelled` (`failed` for an unlock waiting on its open). Amounts are **strings**, XMR with at most 12
decimal places (`"0.0005"`), never floats. Addresses are checked against the open wallet's network.

| intent | params | answer (`ok`) | needs the person |
|---|---|---|---|
| `monero.wallet.unlock` | `{ wallet }` | `{}` once that wallet is open | the password, on the open sheet |
| `monero.accounts.manage` | `{}`, hand-off | `{}` on arrival | – (the app comes forward) |
| `monero.wallet.send` | `{ address, amount }`, hand-off | `{}` on arrival | Review, then Send, in the Send tab; nothing comes back |
| `monero.wallet.review_send` | `{ requestId, exactAmount? }` | `{ requestId, txids }` once broadcast | Send or Cancel on the review sheet |
| `monero.addresses.share` | `{ purpose, effect, ... }` (the envelope) | `{ state, effect, disclosed, refs, address, fresh, uri }` | Share or Decline, on the share sheet |
| `monero.wallet.tx_key` | `{ txid, wallet? }` | `{ txid, txKey, wallet }` | the password, and Share, on the share sheet |
| `monero.wallet.automate` | `{ wallet, module, scope, purpose? }` | `{ wallet, module, scope, network, address, expiresAt }` | the review, how long (90 days or no end date), and Allow or Decline, on the review sheet (the wallet's password first if it is closed) |

### `monero.wallet.unlock { wallet }`

Opens the password sheet for `wallet` (the backend registry's name, as `monero_wallet_backend.list_wallets`
gives it).

- **ok** `{}` once that wallet is open: at once if it already is, or when an open running for it settles.
- **cancelled**: the person closed the sheet without opening, or the app's tab closed.
- **bad_request**: `wallet` missing or empty.
- **failed**: the open failed (not on a wrong password: the sheet stays, saying to try again), or the app
  closed while the open ran. A second unlock ends the first on screen.

### `monero.accounts.manage {}` (hand-off)

Brings the app forward on its wallet management (Settings with a wallet open, the Wallets screen
without). Answered `ok` on arrival.

### `monero.wallet.send { address, amount }` (hand-off)

Fills the Send tab with that address and amount and shows it, under a line saying which app filled it.
The person presses Review, checks and confirms here; **the request sends nothing and returns nothing
about the payment**: it is answered on arrival. For a payment the requester must hear about, use
`review_send`.

- **ok** `{}`: filled, or held. With no wallet open the fill waits for one, but only for ten minutes and
  only on the network it arrived on; after that, or if the wallet that opens is view-only, it is dropped.
  Address and amount typed but not yet reviewed are replaced.
- **bad_request**: a missing or non-string param, an address that is empty, contains whitespace or is over
  256 characters, or an amount that fails the Send form's pattern or is zero. The address is checked against
  the active network when the person presses Review, by `prepare_send`.
- **failed**: the open wallet can't spend (view-only), or a send is on screen, which is never overwritten.
- It is not published to the web (`"web"` is not set), so a `basecamp://` link cannot raise it.

### `monero.wallet.review_send { requestId, exactAmount? }`

Puts a send the requester prepared on the review sheet, saying which module prepared it. The requester
never confirms: the person does, here.

1. Call `monero_wallet_backend.prepare_send({ address, amountXmr | amount, priority?, accountIndex? })`
   from the same module that will raise this intent: the backend records who prepared a send, and only
   that module may hand it over. A wallet must be open (raise `monero.wallet.unlock` first if
   `wallet_status().state` isn't `ready` or `syncing`).
2. Raise this intent right away: a preview expires 120 s after it is built.

- **`exactAmount`** (optional, XMR string): the requester needs **one transaction paying exactly this
  amount** to the send's address, the fee on top (a deposit to a bridge, say). The sheet then says "One
  transaction for exactly … XMR". A preview that needs several transactions (`preview.txCount > 1`: wallet2
  splits a payment whose inputs don't fit in one) or pays another amount is never shown: the wallet cancels
  it at `monero_wallet_backend` and answers `failed`, and the Send tab says why. Read
  `send_status(requestId).preview` to tell which (a split leaves `txCount`); to pay it, the person can
  consolidate their outputs first (a send to their own address), or pay from another wallet. Without
  `exactAmount` a split send is shown, with "It goes out as N transactions.", and `txids` lists them all.
- **ok** `{ requestId, txids }` once broadcast: `txids` is the backend's string, comma-separated
  transaction ids (one with `exactAmount`).
- **cancelled**: the person cancelled or dismissed it, or closed the wallet first.
- **bad_request**: no `requestId` string, or an `exactAmount` that isn't an amount (the pattern above, more
  than zero).
- **failed**: no wallet is open; a send is already on the sheet, or another hand-over is being taken; the
  backend doesn't know the request, or it is no longer preparing or previewed; another module prepared it;
  it isn't exact as asked; the send failed (`preview expired`, …); or the backend forgot it. **It also
  covers a broadcast that may or may not have gone out**: `failed` is no proof that nothing was sent.
  Before preparing the payment again, ask `send_status(requestId)`; if it is `unknown`, or the backend no
  longer knows it, look for the payment in the wallet's history. Never retry on `failed` alone, or the
  person may pay twice.
- **On any refusal, call `cancel_send(requestId)`.** The backend holds one send in flight, so an
  abandoned one blocks every send, this wallet's own included, until it expires.
- Closing the app first cancels a send not yet confirmed and answers `cancelled` (`failed` if that cancel
  is refused or gets no answer); one confirmed is answered as its status then reads: ok once sent, `failed`
  while it may still go out.
- While the hand-over is on the sheet, the Send form above it is hidden: its fields hold what the person
  typed, not what they are approving. The sheet says **"Prepared by <module>"** from the backend's own
  record (`send_status.requester`); a backend too old to record it reports none, and the sheet says only
  which app sent it here.

### `monero.addresses.share { purpose, effect, ... }`

Asks the person for an address to be paid to: the `monero.addresses.share` intent of the Monero wallet
profile of LIP 601 ([logos-co/logos-lips#601](https://github.com/logos-co/logos-lips/pull/601), read at
`2477e2bd`), on its action envelope. **The answer is always a new subaddress**, made when the person presses
Share: never the main address, never one already used. The share sheet shows who asks (as Logos reports it),
the purpose and anything else the requester says, labelled as its words, then **Share address** or
**Decline**. No address is picked and no wallet is opened for the person.

- `purpose` (string, required): one line of 1 to 256 characters, no control or invisible characters.
- `effect` (object, required): `{ schema: "monero.address.v1", chain, account?, label?, amount?, reuse? }`.
  - `chain`: `monero:` and the first 32 hex characters of the genesis block hash (mainnet
    `418015bb9ae982a1975da7d79277c270`, testnet `48ca7cd3c8de5b6a4d53d2861fbdaedc`, stagenet
    `76ee3cc98646292206cd3e86f74d88b4`), or **`monero:regtest`**. Regtest starts from mainnet's genesis
    block, so by the hash rule it could not be told from mainnet; it is named apart.
  - `account`: only 0, the account this app shows. `label`: at most 64 bytes, the new address's label.
    `amount`: decimal piconero, put in `uri`. `reuse`: `never` (default) or `ask`; a new address either way.
- `manifest`, `agreement`, `provenance`: shown as the requester's claims. `expect.effect` is checked;
  `expect.materialization` is refused (an address share has none). `exact` changes nothing. `refs` (at most 8
  of 128 characters) are returned in the answer and kept nowhere else. `expiresAt`: after it, `cancelled`.
  `legs`: one address a request, so a non-empty list is `failed`.
- **ok** `{ state: "done", effect, disclosed: [], refs, address, fresh: true, uri }`: `effect` the effect
  digest (SHA-256 over the dCBOR of the intent and effect), `address` as CAIP-10 (`<chain>:<address>`),
  `uri` `monero:<address>` with `?tx_amount=` when an amount was given. Nothing else of the wallet is said.
  `disclosed` is empty: making a subaddress is local to the wallet.
- **cancelled**: declined, expired, or the app closed. **bad_request**: malformed, an unknown effect field,
  or `expect` that does not match. **failed**: a chain or account this wallet does not serve, `legs`, or
  another request to share waits (one at a time, this kind or `tx_key`).
- **Waiting**: with no wallet open, the Wallets screen says an address was asked for, with Decline. With a
  wallet of another network open, the sheet says so, greys **Share address** and offers to close it. If
  making the address fails, the sheet says why and keeps the request.

### `monero.wallet.tx_key { txid, wallet? }`

Asks the person to share the secret key of a transaction their wallet sent: wallet RPC's `get_tx_key`. With
it anyone can check what that transaction paid to an address (`check_tx_key`), which is how a payment is
proven to a third party. It can't spend anything, but it shows whom the person paid and how much, so the
sheet says so, names the transaction (with its amount and date from Activity), and asks for the wallet's
**password**, which unlocks the key here, in this app; the requester never sees it.

- `txid` (string, 64 hex characters): a transaction this wallet sent. `wallet` (string, optional): the
  wallet that sent it; left out, the open one.
- **ok** `{ txid, txKey, wallet }`: `txKey` is hex, the main key followed by one key per output when the
  transaction paid a subaddress, 32 bytes (64 hex characters) each, byte for byte `get_tx_key`'s `tx_key`.
- **cancelled**: the person declined, or the app closed.
- **bad_request**: `txid` missing or not 64 hex characters, or `wallet` not a string.
- **failed**: another request to share waits; the wallet has no key for that transaction (another wallet
  sent it, or it was restored from the seed after sending: wallet2 keeps tx keys only in the wallet file
  that built them); or **this app's `monero_wallet_backend` can't reveal transaction keys yet** (see
  "Needs from the backend": until then every `tx_key` is answered `failed` at once).
- A wrong password, or a wallet busy building a transaction, leaves the sheet up, saying so, to try again.
  Waiting works as for `addresses.share`.

**Why a separate intent, not a key returned by `review_send`.** The key needs the password, which this
app holds for no longer than a call (the engine re-checks it for every secret, as for the seed and the
view key). Returning it from `review_send` would mean asking for the password on the review sheet and
holding it through the broadcast, or asking after "Sent" inside an intent that is about broadcasting. As
its own intent the consent is about exactly one thing: this transaction's key, for this app. It also
works for any payment the wallet sent (one made from the Send tab after `monero.wallet.send`, or found
again after a crash), and a requester whose `review_send` answer was lost can still get the key, since
it knows the txid. The cost is a second sheet in a pay-and-prove flow.

### `monero.wallet.automate { wallet, module, scope, purpose? }`

Asks the person to let one **module** use one **wallet**, without anyone confirming, so a node module such as
zXMR's `zxmr_module` can do an operator's duties (see "Automation"). **Testnet only**: the wallet becomes
*hot*, its funds at risk from that module. The request lands on a review sheet, prefilled; the
person reads it and presses **Decline** or **Allow, and make it hot**. There is no field to fill and no extra
checkbox: pressing Allow, under the funds-at-risk warning, is the consent. The one choice on the sheet is how
long: **90 days** (chosen, with the date it ends on beside it) or **No end date** ("Access lasts until you
remove it."). Nothing is granted before that press.

- `wallet` (string, required): the backend registry's name, as `monero_wallet_backend.list_wallets` gives it.
- `module` (string, required): the module that would get access. A module name: `^[a-z][a-z0-9_]{0,63}$`,
  exactly as given (no trimming).
- `scope` (string, required): `"duties"`, or `"duties+payouts"`. Duties: the module reads the wallet's view
  key, transaction keys, received outputs and key images, signs with its spend key, and builds payouts, which
  still wait for the person to confirm them. With payouts, it also sends the payouts it built itself, with no
  one confirming.
- `purpose` (string, optional): why, in the requester's words. One line of at most 256 characters (counted as
  characters), with no control, line-break or invisible formatting characters (zero-width, bidirectional).
  Shown labelled as the requester's words and not checked.
- **ok** `{ wallet, module, scope, network, expiresAt }`: the values granted, which are the ones the sheet showed.
  `expiresAt` is Unix seconds, an integer, or `null` when the person chose no end date. Raised again for a module that
  already holds the wallet (a **renewal**), it always shows the sheet, which says the end it has now and the end
  it would have, and is always granted afresh: 90 days from the press, also when the grant had no end date.
  It never widens: the scope granted is the one asked and shown (a narrower or equal one removes or keeps, never adds).
- **cancelled**: the person declined, dismissed the sheet (Escape, outside), cancelled the wallet's password
  prompt, or the app closed.
- **bad_request**: a param missing or of the wrong type; a `module` that fails the check; a `scope` that is
  neither; a `purpose` too long or with those characters; a `wallet` this app does not know; a wallet on
  **mainnet** (also when it turns out to be on mainnet once opened).
- **failed**: another request waits for the person (this kind, a share, or an unlock on screen: one at a
  time); this app's `monero_wallet_backend` has no automation (see "Needs from the backend"); the backend
  refused the grant (`not authorized`, say) or did not answer. **`failed` after the person allowed it may
  still have been granted** when the backend did not answer: read `monero_wallet_backend.automation_status()`
  before asking again.
- **Where the person goes.** With the wallet open, straight to the review. With it **closed**, straight to
  that wallet's password prompt (it says another app asked, and that nothing is allowed yet), then the review:
  no other navigation. Cancelling the prompt declines. With **another wallet open**, the sheet says so
  plainly and offers one step, **Switch wallet**: it closes the open wallet, asks for the named wallet's
  password, then shows the review.
- **What the review says.** *Asked by* is the requester as Logos reports it (the intent's attested caller),
  never a param. *Module that would get access* is the `module` param, and says the asking app chose the name
  and Logos does not check it belongs to that app; when the two names differ, a line says so. Then the wallet
  and network, the purpose as the requester's words, what the module could do at that scope in plain words, and
  the funds-at-risk warning above the two buttons. If the module already holds exactly that grant, the sheet
  says so and the button reads **Confirm**; if it holds the other scope, the sheet says what changes (**Allow
  this change**; the end time the grant already has stays).
- **Only what was shown is granted.** At the press the view sends back the wallet, module, scope and network it
  showed, what the module held (scope and the date it ends) and the choice of how long, with the date shown beside
  90 days. The backend grants only if the open wallet, its network, what the module holds and that date are still
  exactly that, and refuses (the request stays, the sheet says why) if not: 90 days from the press can fall on the
  next day than the sheet showed, and then the sheet shows the new date. A wallet on mainnet is never granted.
- Answered exactly once. One request waits at a time; `intents_module` gives up on it after 10 minutes; if the
  app closes first it is `cancelled`, except a grant already going out, which is answered with how it went.
- **Not a standing approval in the LIP's sense.** The draft LIP for action intents puts standing approvals
  (a grant that outlives the request) out of scope, and this intent creates one: a grant that holds until the
  person revokes it, or, by default, for 90 days. This app does not claim conformance to that LIP. It borrows from it the attested
  requester shown apart from the claims, a purpose in the requester's words, refusing when what is shown
  differs from what is granted, and a prompt that says what the requester receives.
- Not a hand-off: it is answered when the person has decided, not on arrival.

A requester's flow, for zXMR: let the person choose the reserve wallet by name, raise
`monero.wallet.automate { wallet, module: "zxmr_module", scope, purpose }`, and on `ok` use
`monero_wallet_backend`'s automation calls as `module`. The answer's `address` is the wallet's main address
(account 0, index 0), where Monero also returns its change: **only this intent hands it out**, and the review
sheet says the requester will be given it. On `cancelled`, do not ask again unprompted.

### For zXMR: pay and prove a deposit, choose a payout address, choose a reserve account

Pay and prove a deposit (one module of zXMR's makes every call below: the one that prepares the send
must be the one that hands it over):

1. If `monero_wallet_backend.wallet_status().state` is neither `ready` nor `syncing`, raise
   `monero.wallet.unlock { wallet }` (a name from `list_wallets`), or `monero.accounts.manage` to let the
   person open one.
2. `monero_wallet_backend.prepare_send({ address: <reserve address>, amount: "<atomic units>" })` →
   `{ requestId }` (`{ ok: false, code: "waiting_for_tor" }`: try again once the wallet has moved to Tor).
3. Optionally poll `send_status(requestId)` until `previewed`, and stop early if `preview.txCount` isn't 1.
4. Raise `monero.wallet.review_send { requestId, exactAmount: "<the same amount in XMR>" }` → ok
   `{ requestId, txids }`, `txids` one txid. On any refusal: `cancel_send(requestId)`; on `failed`, read
   `send_status(requestId)` before preparing again.
5. Raise `monero.wallet.tx_key { txid }` → ok `{ txid, txKey, wallet }`. On `cancelled` the payment is made
   but not provable yet: offer to ask again (the txid is all it needs).
6. Prove it with `txid` and `txKey` once it is deep enough: `zxmr_module.prove_deposit(deposit, txid,
   reserve, tx_key, "")`, the password left empty. No wallet password crosses zXMR.

Choose a reserve account (an operator's vault): the person picks the wallet by name, then
`monero.wallet.automate` (above) answers its main `address`.

Choose a payout address:

1. Raise `monero.addresses.share { purpose, effect: { schema: "monero.address.v1", chain, label:
   "zXMR redemption" } }` → ok `{ state, effect, address, uri, ... }`.
2. Check `effect` is the digest of what was asked and `address` is on that chain, then use it.

### What this app uses

Of the seven it provides it **uses** none: managing wallets is a screen here, not a trip to a second app. A
self-provided intent would dispatch to itself anyway, and the shell raises a chooser for every other case.

It **uses** `monero.node.configure`: the node sheet's **Open Monero Node…** hands off to the
app that runs the local node (`monerod_ui`). It also **uses** `tor.manage`: **Manage Tor…**, beside
the Tor that comes with Logos, hands off to the Tor app.

### Through intents_module

Every intent goes through `intents_module` and this app's **backend**, `monero_wallet_ui_backend`;
the view neither asks nor answers (`ci/no-qml-intents.sh`, run in CI, fails if it does).

- The seven it provides reach the backend's `deliver()`, which answers them and shows the person
  what arrived through the view: the open sheet, the Send tab filled in, the send on the review
  sheet, the share sheet. `intents_module` passes on only `cancelled`, `bad_request` and `failed`, so every other
  refusal or outcome reaches the requester as `failed`, its reason in the log. Closing the open
  sheet without opening, or Basecamp closing the app's tab, answers an unlock `cancelled`, and a
  second unlock ends the first on screen. An unlock for the wallet whose open is already running
  is answered by that open, and one whose open is running is not ended by a second. An open that
  fails on a wrong password answers none of them: they go back on the sheet, which says to try
  again; any other failed open answers them `failed`. One still on screen when `intents_module`
  gives up on it (10 minutes) leaves the screen unanswered: the sheet closes, unless the person
  already sent an open, which answers it. An answer whose call fails is sent again, three tries
  in all; one `intents_module` refuses, as it no longer waits for that delivery, is logged and
  dropped.
- Unloading the backend answers every delivery it holds, once each: an unlock on screen `cancelled`,
  as no open was sent for it; one waiting on an open `failed`, as nobody will hear how the open
  went; a hand-over on the sheet as `review_send` says above. A send still to be decided, handed
  over or the person's own, is cancelled at `monero_wallet_backend`, so it doesn't hold its one send
  for the preview's 120 s. A delivery taken just before, or arriving while it unloads, is taken and
  answered `cancelled`: `intents_module` ends a request only on its answer. Once the unload is done,
  one is refused (`deliver()` answers `{"ok":false}`), as the host may tear the backend down before
  its answer could go out. The unload is done once every delivery's answer has had its reply,
  answers already on their way and their retries included (one try of 2 s each during the unload),
  and nothing new starts meanwhile: no read, poll, job, send or ask.
- The two it uses are asked by the backend (`askNodeConfigure`, `askTorManage`), each reported in
  its `*AskJson` (`asking`, `waiting`, then `refused`, `unknown`, `ok`, `error` or `cancelled`); the
  view says when one did not go through, or got no answer (`unknown`: intents_module may hold it,
  so the other app may still open), and the local node is read again once the Monero Node app
  answers.
  Each is asked straight from the click on its button, so Basecamp, which opens a request only
  just after a click in the asking app's screen, opens it. A newer ask withdraws the older, whose
  late answer is dropped; one intents_module no longer knows, or held when it started over, ends
  as `failed`; unloading the backend withdraws what is still open (`src/ask_book.*`, checked by
  `nix flake check`: `ask-book`).

Releases of `monerod_ui` and `tor_ui` that still answer only from their views don't answer this
app, and an app that still asks this one from its view gets no answer: release them together.

## Needs from the backend

What the intents above need from `monero_wallet_backend` and `monero_wallet_core_module` that they don't
have upstream yet. This app is built for them already; nothing here forks them.

1. **`monero_wallet_backend.reveal_tx_key(password, txid)`**, for `monero.wallet.tx_key`. A custodian
   method passing through to the engine, as `reveal_view_key` does: `{ ok, txid, txKey }`, or
   `{ ok: false, error }` (`wrong password`, `no tx key for this transaction`, the engine's busy refusal).
   It needs the engine's **`revealTxKey(password, txid)`** → `{ txid, txKey }` (main key then additional
   keys, as `get_tx_key`), which upstream `monero_wallet_core_module` lacks: asked for in
   logos-co/logos-monero-wallet-core-module#25, and in marclawclaw's fork (9014f8c). The typed client is
   generated from the backend this app is built against (`src/backend_ahead.h`), so `tx_key` answers `failed` at
   once until `flake.lock` brings in a backend with the method; then it works with no change here.
2. **`prepare_send`'s `singleTransaction: true`** (wanted, not needed). wallet2's `create_transactions_2`
   splits a payment it can't fit in one transaction, and the backend only reports `txCount` in the
   preview. With the option, the engine's `create_transaction` would dispose of a build with
   `txCount > 1` and fail with "this payment needs N transactions", so the requester hears it before
   asking the person anything. Until then `review_send`'s `exactAmount` keeps a split payment off the
   sheet and cancels it. Neither the backend nor the engine has a sweep or fee-from-amount option today:
   the amount paid is the amount asked, the fee on top; if one is added, it must stay off unless asked.

3. **Automation** (testnet only), for a node module doing a custodian's duties, such as zXMR's. Being
   added in marclawclaw's backend fork, branch `automation` (not pushed when this was written; coded
   against its contract):
   - `grant_automation(doc)`, `doc` = `{ wallet, module, scope: "duties" | "duties+payouts", expiresAt? }`,
     and `revoke_automation(wallet, module)` (`module` "" revokes every grant on the wallet): custodian
     only, `{ ok }` or `{ ok: false, error }`.
   - `automation_status()` → `{ grants: [{ wallet, module, scope, grantedAt, expiresAt?, hot: true, open }],
     dropped: [{ wallet, module, scope, why }], unsaved: [grant], expired: [{ wallet, module, scope, grantedAt,
     expiresAt }] }`. `unsaved`: revoked, but the backend
     could not write `automation.json`, so the grant comes back at its next start; `dropped`: taken away
     because the wallet now under that name has another address, or it was made before grants carried one;
     `expired`: reached their end, admit nothing, kept (saved) until granted again, revoked or dismissed
     (`revoke_automation` dismisses), or the wallet is forgotten. A backend without `expired` lists none; this app
     also counts a grant past its end, by its own clock, as ended.
   - the `automation_changed` event.
   - a grant is tied to the wallet's address, not its name, and `grant_automation` needs that wallet open;
     granting a module again replaces its grant, **end time included**. The app always sends an end
     explicitly (as a whole number of seconds: a float is refused): 90 days from the press by default, the end it
     has when the person keeps it, and none for "No end date".
   - **The engine.** What the sheets say, that a granted module's payouts "still wait for you to confirm
     them", is true only when no other module can build and commit a transaction itself. That is the
     engine fork at `f40ff07` or later (`create_transaction`, `commit_transaction`, `dispose_transaction`
     and `deleteWallet` answer `monero_wallet_backend` only); an older engine lets any installed module
     spend from an open wallet, whatever this app says. Ship the two together.

   The calls are made only where the typed client has them (`src/backend_ahead.h`); built against
   upstream's backend, Settings offers no automation and no wallet shows hot.

## Backend

The backend runs as the core module `monero_wallet_ui_backend` (`"backend": "module"`), not in
ui-host, and only this app's view and `intents_module` may call it. `monero_wallet_backend` takes
that backend as its custodian and approver (open, create, restore, Use Tor for, broadcast,
close…); a release that still names `monero_wallet_ui` refuses those calls as `not authorized`.

`nix run .#ui-tests` runs `tests/*.mjs` in Basecamp: the backend loads as a restricted core module
(`backend-module.mjs`), `intents_module` delivers the seven intents to it and the backend asks the
two it uses (`intents.mjs`, with the fixture apps in `tests/fixtures/intent-probe`, which asks, and
`tests/fixtures/intent-provider`, which answers), and at a phone's width the Wallets screen and its
sheets fit (`narrow-width.mjs`). `nix flake check` checks that the backend takes deliveries and
declares its intents, that the view makes no intent call (`intent-provider`), and the unlock
requests' and the asks' bookkeeping without Qt (`unlock-book`, `ask-book`). Every request opens
only just after a click in the asking app's screen (`--intents-attention interactive`), so the
tests click as a person would.

The view reads the backend's state late, so a second press can reach a slot before its button
hides: a second Review, Send or wallet action while the first is out starts nothing. A job
`monero_wallet_backend` no longer knows ends as failed, and a send's status read with no reply
is read again. A send it no longer knows (it started over) ends too: one the person confirmed
with its outcome unknown, one still to be decided with the form back. `nix flake check` drives these slots, and each delivery through to its answer,
against a fake `monero_wallet_backend` and `intents_module` (`backend`, `tests/backend`).

`monero_node_module`'s flake publishes no `config`, so the runners (`nix run`, `.#ui-tests`,
`.#ui-dev`, `.#ui-dev-portable`) hand Basecamp its `tor_module`, the portable build to the
portable one (`nix flake check`: `runners`).

## Automation (testnet only)

A custodian can let a node module (zXMR's `zxmr_module`, say) use **one** wallet without a person:
while that wallet is open, the module reads what its duties need (view key, transaction keys,
received outputs, key images, signatures) and builds payouts, and with the `duties+payouts` scope it
also sends the payouts it built, with no one confirming. `monero_wallet_backend` keeps the grants
("Needs from the backend", 3); this app shows them and makes them.

- **Hot, everywhere.** A wallet with a grant says "Hot · automated by <module>. Its funds are at risk
  while it is open." on its card. Open, it has a red **HOT** badge in the title and,
  on every tab, a notice saying which module uses it for what, until when, without anyone confirming, and to keep
  in it only what the duties need, with **Renew** and **Revoke** (every grant on it). Settings lists each grant with
  its scope and when it was granted, each with its own Renew and Revoke. Wherever a grant is made or revoked, one
  sentence says what revoking cannot undo: the module may keep the wallet's view key (it still sees what
  the wallet receives) and anything it already signed or sent. The list is read when a wallet opens,
  on every refresh and on `automation_changed`; a read that fails keeps what is shown, so a hot wallet
  is never shown cold for want of an answer.
- **Access ends, and the account says when.** Access lasts **90 days** unless the person picks **No end date**
  (the choice is on the review sheet and on Settings' grant sheet, see below). The wallet carries a label
  wherever it is shown: its card in the Wallets list, a line under the open wallet's title, its notice, and its
  row in Settings. It says which module may use it and: **until 20 Mar 2027**, **ends in 5 days** (from 14 days
  before the end, in a warning colour; from 3 days, in red and bold), **no end date**, or **ended on 2 Mar 2027**,
  with **Renew** and **Revoke** next to it. A Renew that is greyed says why: a grant is only made on a wallet
  you have unlocked. **After the end** the module can no longer sign with the wallet and nothing else it could do
  works: the wallet is no longer hot because of it. The app says so (a notice on the open wallet, a row in
  Settings, a line on the card) and offers **Renew** and **Dismiss** (the backend keeps it listed until then,
  saved, so it survives a restart). Dates are `20 Mar 2027`: English, in the machine's time zone, whatever the
  locale. The decisions (what the label says, its state, the dates, 90 days of seconds from the press) are
  `src/access_end.*`, tested in `tests/access_end_test.cpp` with the clock and the zone passed in; the view only
  lays them out. Every label line is one line that elides at its end, so a refresh does not move the page.
- **Granting.** Settings → **Let a module use this wallet** opens a sheet on the **open** wallet only
  (the person unlocked it: for another, close this one and open that). It takes the module's name, the
  scope (duties first; what each lets the module do, said under it), how long (**90 days, until 20 Mar 2027**,
  chosen; **No end date**: "Access lasts until you remove it."; and, when the module already holds the wallet with
  an end, **Keep its end**), a warning that the funds are at
  risk and that what the module does can't be undone, and "I understand the risk" before **Make it
  hot**. Refused on mainnet, here and in the backend slot. When the module already holds the wallet, the
  sheet says what it holds and until when: granting again replaces that, and 90 days starts from now. **Renew**
  opens this sheet filled in with that module and its scope.
- **A revoke that is not saved.** If the backend cannot write the revoke to disk it says so: the app
  shows "Revoked for now, but not saved", keeps the wallet hot, and says the grant comes back when the
  wallet backend restarts; Revoke again retries. **A grant that was dropped** (another wallet now
  under that name, or an old grant without an address) is listed in Settings, with why, until dismissed.
- **Asked by a module.** `monero.wallet.automate` (see "Intents") puts the same grant on a review sheet,
  prefilled by the module's request, with the same warning: who asks as Logos reports it, the module named,
  the wallet and network, the purpose in the requester's words, and what it could do. The person only
  reviews and presses Decline or **Allow, and make it hot**; a closed wallet goes straight to its password
  prompt first, and how long is the one choice on it (90 days by default). Settings → Let a module use this wallet
  works as it did, with the same choice.
- Testnet only, and nothing more than this: Logos core's per-method permissions replace it before
  mainnet.

## Networks

The network chip in the title row shows the network and its state ("stagenet · Over Tor",
"stagenet · Catching up 99%"); it opens the **Network** sheet, whose picker selects the network. The
picker is enabled only while no wallet is open, opening or closing. The Wallets screen lists wallets for the selected network. Select Stagenet to
open a Stagenet wallet; opening it by name while Mainnet is selected is refused. Unverified wallet
files remain visible until the engine checks their network when opened. The picker and Settings show
the open wallet's network.

## Where the chain comes from

The node sheet (Node, on the Wallets screen) is one decision, read top to bottom, kept per network
by `monero_node_module`, "Use Tor for" included. It is the one place this is set, in words
shared with the Bitcoin and Zcash wallets. Only what the choice uses is shown under it, and the radios are the state:
there is no "Use it" or "Connect to".

- **Your own node** (Most private), its benefits and costs behind an "i":
  - **In Logos:** the node `monerod_module` runs (local mode), with its state and **Open Monero
    Node…**. Offered when it can serve the network. The wallet's connection never leaves the
    computer, so there is no Tor here; the node's peer connections are set in the Monero Node app.
    Start the node before opening a wallet: the engine connects when a wallet opens.
  - **At an address:** a node you run elsewhere, with an optional login. The address decides,
    shown under the field: on your network "Reached directly. Tor can't reach your network.", an
    onion "Always reached through Tor.", anywhere else a **Reach it through Tor** switch, on by
    default. Which Tor shows where Tor is used. Stored with `own: true` and `reachThroughTor`; "Use
    Tor for" does not apply to it. **Trusted daemon** shows only for a loopback address, the only
    place the engine honours it.
  - **Sending payments**, for the node stored, while the form shows it and the node module sends
    `sends`: **Through a public node, over Tor** (the network's onion node; none on regtest) or
    **Through your node**, each with an "i". Recommended follows `localSendsRecommended`: your node
    in Logos while the Monero Node app sends over Tor, else the public node. A pick is stored at
    once (`setLocalSends`, the backend's `set_local_sends`), as Use Tor for is; a refusal shows
    under it.
  - **Your node is waiting for Tor**, above the tabs, while your node in Logos sends over Tor but
    has no Tor peer yet or needs a restart for a moved Tor port (its status `txProxyWaiting`; the
    notice shows its `txProxyReason`) and payments go through
    it. A payment sent then is accepted by your node and held in its pool until it reaches Tor,
    never sent over the ordinary network; the wallet lists it as pending, and the Send tab says
    "Handed to your node, which holds it until it reaches Tor." **Open Monero Node** raises
    `monero.node.configure`.
- **Public sources**, nodes run by other people:
  - **A node picked for you:** the node module's seeded node, moved by health on mainnet. Saved as
    `source: "default"`, so the node module, not this form, supplies the address.
  - **A node you choose:** a direct address and an optional address over Tor. A login stored for
    that address stays with it; a new address drops it. An address on your own network with no
    address over Tor is saved as your own node.
  - **Use Tor for:** Everything (`all`), Only what identifies you (`identifying`, recommended),
    Nothing (`none`), each with what happens, pros and cons behind its "i", worded for the choice above. It is
    kept for the active network and stored at once.
  - **Which Tor**, unless Nothing: the Tor that comes with Logos, with its status from
    `node_health` and **Manage Tor…**, or your own Tor's SOCKS address. Tor routes refuse to
    connect without Tor.
- **Done** stores the choice on screen if it changed, then closes Node; a refused save shows on
  the Wallets screen. A hidden field sends what is stored, never its edits, and never blocks Done: In Logos keeps the stored remote half, and an empty own Tor matters only
  while Which Tor shows. The sheet is read-only, with "Close the wallet to change this.",
  while a wallet is open, opening or closing. Settings shows the stored choice in the sheet's shape, read-only.
- **One question first, per network:** while the node says `torUseChosen: false` for the active
  network, the Wallets screen asks "Connect to stagenet" with **Use recommended** (one tap: Only what
  identifies you, or Everything when that is stored) and **Customise…** (the Network sheet); Add wallet
  waits until then. An install that connected directly before is told so, in both places. In the
  sheet the choice isn't saved yet and its button reads **Save**: it stores the checked Use Tor for, the node's current `torUse` (a fresh
  install's Only what identifies you, or an existing install's routing, so a first save never
  weakens it), then the node on screen, and closes. Picking another mode saves it at once. A
  refusal shows in the sheet, which stays open. A backend without `tor_use` never asks.
- **An open wallet** shows its route in the network chip; catching up directly and waiting for Tor
  also get a line under the title, since they hold sends back. While it
  catches up or waits, Send says "You can send once the wallet has moved to Tor." and
  Review is off; the backend refuses `prepare_send` with `waiting_for_tor` either way.

`ci/states.qml` drives these states against a fake backend (CI Gate C), with the Qt that
`flake.lock` pins through logos-nix, and then every open-wallet screen, sheet and the address menu at
a phone's width. `doctests/assert_local_node.py` drives In Logos against a
running `monerod_module`, and without it (`--absent`).

## QR

Drawn as plain `Rectangle`s from a module matrix computed with nayuki's `qrcodegen` (MIT, vendored):
the design system has no QR control, Basecamp's `ui_qml` sandbox blocks every URL import (`data:`
URIs included, so an `Image` cannot show one), and a `Canvas` never receives `paint()` inside a
Basecamp plugin view.
