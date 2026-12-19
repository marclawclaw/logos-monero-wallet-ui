# ADR-0016: A module asks to use a wallet: `monero.wallet.automate`, one review, one click

- Status: Accepted (testnet only)
- Date: 2026-12-19
- Scope: `monero_wallet_ui` (QML, backend, `metadata.json`); uses `grant_automation` / `automation_status` of marclawclaw's `monero_wallet_backend` (branch `automation`, `docs/automation.md`)

## Context

zXMR's operator has to let its core module `zxmr_module` use one Monero wallet. The module raised `monero.accounts.manage`, which lands on the wallet app's front page; the person then had to find Settings → Automation → "Let a module use this wallet", type the module's name and tick "I understand the risk". People got lost. The requirement: the intent opens the right page directly, everything prefilled, and the person only reviews and approves.

## Decision

A new intent, `monero.wallet.automate { wallet, module, scope, purpose? }`, answered `{ wallet, module, scope, network }` once the person has decided.

- **Straight to a review sheet.** Closed wallet: its password prompt, then the review, with no other navigation (Cancel there declines). Another wallet open: the sheet says so and offers one step, Switch wallet, which closes it and goes on to the prompt.
- **Read-only, and the click is the consent.** No text field, radio or checkbox. The funds-at-risk warning sits right above the two buttons, Decline and "Allow, and make it hot". This replaces the Settings sheet's "I understand the risk" checkbox, which is there because that sheet has a field to fill and a choice to make; a sheet with nothing to do but read and press has no place for a second tick.
- **Attested versus claimed.** *Asked by* is the requester `intents_module` attests (the `requester` of `deliver()`), never a param. The module is a param: the sheet shows both names, says the asking app chose the module and Logos does not check it belongs to it, and calls out two different names. The purpose is shown as the requester's words, not checked.
- **Only what was shown is granted.** The view sends back the wallet, module, scope, network and what the module held, as shown. The backend grants only if the open wallet, its network and the module's grant are still that, and answers with what `grant_automation` says it recorded; an answer that does not confirm is `failed`. A mainnet wallet is a `bad_request`, at the request and again at the click.
- **Already held.** Exactly that grant: nothing is granted again (granting again would drop an end time), the person confirms, the answer is ok. A different scope shows what changes, and the end time the grant has is kept.
- **Strict params.** `module` must match `^[a-z][a-z0-9_]{0,63}$` as given. `purpose` is one line of at most 256 characters with no control, line-break or invisible formatting characters, so a line can't be made to read as another.
- **One at a time, answered once.** With a share or an unlock on screen, a second is `failed` (busy). Unload answers `cancelled`, except a grant already going out, which is answered with how it went.

## Not claimed

The draft LIP for action intents puts standing approvals out of scope; this intent creates one (a grant until revoked). We borrow its attested requester, purpose, refusal on mismatch and "say what the requester receives", and do not claim conformance.

## Consequences

The manual Settings path is unchanged. `grant_automation` needs the wallet app to be the backend's custodian (it is by default). A backend without automation answers `failed`. On mainnet this has to move to Logos core's per-method capability grants (`docs/automation.md` in the backend).
