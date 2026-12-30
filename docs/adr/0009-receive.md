# ADR-0009: Receive: a fresh address first, one copy, readable app labels

- Status: Proposed
- Date: 2026-11-30
- Scope: `phi_monero_wallet_ui` (QML only)

## Context

Receive led with the primary address and showed it three times (top line, payment URL, row #0) with two copy buttons. Sub-address labels written by another app showed raw ("muster:req-cb2147c9d0f…"). Every row had two text buttons and the new-address label field was always open.

## Decision

Receive selects the newest sub-address nobody has paid yet, once per open wallet, and says why each payer gets their own address. The engine has no "used" flag, so used means "received a payment" in Activity; sub-addresses another app labelled are never picked. One address, one QR, one primary Copy; "Copy payment request" only once an amount is asked. "Your addresses" lists each with its label, the address under it, a copy icon and a Label link; index 0 reads "Main address". A label shaped "app:rest" shows the app as a badge and the rest as the label. **New address** opens the label field.

## Consequences

Whether apps should create sub-addresses without the person seeing it is a question for the backend (ecosystem #281), not decided here.

## Revised after the walk-through (2026-11-30)

Two blocks instead of one mixed one: **the address** (title, why one per payer, QR, the address, Copy address) and **Request an amount** (the amount, then the request's own QR and Copy request). The QR moves to the request block while an amount is asked, since the backend publishes one QR that follows the amount. The list shows the main address, then the newest first, so a new one is in view. Creating an address and saving a label take seconds in the engine: the button says Creating…, a line with a spinner says it takes a few seconds, the row shows a spinner while its label saves, and the new address is marked "new". Labels are edited in their row, not in an editor at the bottom of the tab.

Second pass, as in the Ethereum wallet's Receive: an address dropdown at the top with **Manage addresses** beside it on the same line. The address block centres its QR, with the whole address under it and Copy as an icon right after; the request block does the same for the request once an amount is entered. Clearing the amount is an icon inside the field, not a button. The list, New address (with its waiting state) and label editing move into the **Your addresses** sheet; tapping an address there selects it and closes the sheet. Activity's transaction ID copy is the same icon.

Third pass: the address dropdown shows two lines per address, the label and the address shortened, in its closed state and in its list (its own picker, styled as LogosComboBox, which draws one line). More space between each QR and its address. In the Your addresses sheet one primary action at a time: New address is a normal button, and opening the new-address row closes a label editor and the other way round, so only Create or Save is primary.
