# ADR-0016: A module asks to use a wallet: `monero.wallet.automate`, one review, one click

- Status: Accepted (testnet only); amended 2026-12-20 (one choice on the sheet: how long; see "Amendment: access ends")
- Date: 2026-12-19
- Scope: `monero_wallet_ui` (QML, backend, `metadata.json`); uses `grant_automation` / `automation_status` of marclawclaw's `monero_wallet_backend` (branch `automation`, `docs/automation.md`)

## Context

zXMR's operator has to let its core module `zxmr_module` use one Monero wallet. The module raised `monero.accounts.manage`, which lands on the wallet app's front page; the person then had to find Settings → Automation → "Let a module use this wallet", type the module's name and tick "I understand the risk". People got lost. The requirement: the intent opens the right page directly, everything prefilled, and the person only reviews and approves.

## Decision

A new intent, `monero.wallet.automate { wallet, module, scope, purpose? }`, answered `{ wallet, module, scope, network, address, expiresAt }` once the person has decided.

- **Straight to a review sheet.** Closed wallet: its password prompt, then the review, with no other navigation (Cancel there declines). Another wallet open: the sheet says so and offers one step, Switch wallet, which closes it and goes on to the prompt.
- **Prefilled, and the click is the consent.** No text field and no checkbox. The funds-at-risk warning sits right above the two buttons, Decline and "Allow, and make it hot". This replaces the Settings sheet's "I understand the risk" checkbox, which is there because that sheet has a field to fill; a sheet that is read and pressed has no place for a second tick. (The first version had no choice at all; it now has the one below, see "Amendment: access ends".)
- **Attested versus claimed.** *Asked by* is the requester `intents_module` attests (the `requester` of `deliver()`), never a param. The module is a param: the sheet shows both names, says the asking app chose the module and Logos does not check it belongs to it, and calls out two different names. The purpose is shown as the requester's words, not checked.
- **Only what was shown is granted.** The view sends back the wallet, module, scope, network, what the module held (its scope and the date it ends) and the choice of how long with its date, as shown. The backend grants only if the open wallet, its network, the module's grant and the date are still that, and answers with what `grant_automation` says it recorded, the end included; an answer that does not confirm is `failed`. A mainnet wallet is a `bad_request`, at the request and again at the click.
- **Already held.** Raised again for a module that holds the wallet, the request is a renewal. It always shows the sheet, never answers by itself, and always grants afresh (see below). A different scope shows what changes; a narrower one says what the module can no longer do, and nothing is ever granted beyond what was asked and shown.
- **Strict params.** `module` must match `^[a-z][a-z0-9_]{0,63}$` as given. `purpose` is one line of at most 256 characters with no control, line-break or invisible formatting characters, so a line can't be made to read as another.
- **One at a time, answered once.** With a share or an unlock on screen, a second is `failed` (busy). Unload answers `cancelled`, except a grant already going out, which is answered with how it went.

## Amendment: access ends (2026-12-20)

**Decision.** Access lasts 90 days unless the person picks "No end date". The sheet (and Settings' grant sheet) has one choice, how long: **90 days**, chosen, with the date it ends on written beside it, or **No end date**, with one plain sentence: access lasts until you remove it. Nothing else on the sheet is a field. The answer to the requester carries `expiresAt` (Unix seconds, or null for no end date). The 90 days is the app's default, which it always sends to the backend explicitly; the backend's `grant_automation` is unchanged (no `expiresAt`, no end date).

**Why.** A permission that is given for a job and never taken back is a standing hole. The Ronin bridge theft (March 2022) used one: a temporary permission given to another party in late 2021 was not withdrawn when the need was over, and months of quiet made it easy to forget. A wallet that a module may spend from, or sign with, is the same risk. People forget Revoke; they do not forget a date they were shown. So the safe path is the default (access that ends by itself), the unsafe path is one explicit click away (No end date), and nothing about either is hidden.

**How.**
- **The end is read at the click.** The date beside "90 days" is what 90 days from the press gives. The sheet can stay up for ten minutes, so the view sends back the date it showed, and the backend refuses (the sheet then shows the new date) if 90 days from the press falls on another day. What is shown is what is granted. Dates are written `20 Mar 2027`, in English, in the machine's time zone, so the same instant reads the same in any locale; the end itself is 90 x 86400 seconds on, not a calendar guess across a clock change.
- **A renewal always starts at 90 days from now,** also when the grant had no end date, and the sheet says the end it has now and the end it would have. It is never answered without the sheet, and the scope granted is the one asked and shown: a narrower or equal scope widens nothing.
- **Decided in C++, laid out in QML.** `src/access_end.*` (Qt Core only, the clock and zone passed in, unit-tested in `tests/access_end_test.cpp`) decides the dates and the words: no end date, until 20 Mar 2027, ends in N days or hours, ended on. From 14 days before the end the label is a warning, from 3 days a strong one. The view only picks a colour for a state.
- **A label wherever the wallet is shown:** the Wallets card, the open wallet's title line and its notice, and the Settings row say which module may use it and when that ends, with Renew and Revoke beside it. Each label line is one line that elides at its end, so a refresh does not move the page. A greyed Renew says why (a grant is only made on a wallet the person has unlocked).
- **After the end the grant admits nothing, and the wallet is no longer hot.** The backend keeps it listed as ended (`automation_status().expired`, saved) until it is renewed, dismissed or the wallet is forgotten; the app says access ended, that the module can no longer sign with the wallet, and offers Renew and Dismiss. The app also counts a grant past its end as ended by its own clock, in the gap before the backend has moved it.
- **Settings' manual grant keeps its power to keep the date.** The old "Keep its end date" checkbox is the third choice there ("Keep its end, ..."), offered only when the module holds an end. It is not the default: 90 days is.

**Cost.** The sheet is no longer purely read-and-press; it has one choice, which has a default and which the warning above the buttons does not depend on. "No end date" is still a standing approval, as this ADR already says; it is now one the person chose by name.

## Amendment: the answer carries the main address (2026-12-29)

`monero.wallet.receive_address` is gone: its place is taken by the Monero profile's `monero.addresses.share` (LIP 601), which hands out new subaddresses only. A reserve needs the wallet's **main address** (account 0, index 0: Monero sends change there), so this intent's answer carries it, as `address`, and no other intent hands it out. It is the address the backend records on the grant, read from the engine; a grant reply without one is `failed`. The review sheet says before the click that the requester is given it. A requester therefore learns a wallet's main address only by being allowed to use the wallet.

## Not claimed

The draft LIP for action intents puts standing approvals out of scope; this intent creates one (a grant until revoked). We borrow its attested requester, purpose, refusal on mismatch and "say what the requester receives", and do not claim conformance.

## Consequences

The manual Settings path keeps its sheet, with the same how-long choice. `grant_automation` needs the wallet app to be the backend's custodian (it is by default). A backend without automation answers `failed`. On mainnet this has to move to Logos core's per-method capability grants (`docs/automation.md` in the backend).
