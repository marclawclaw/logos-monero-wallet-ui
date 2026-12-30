# ADR-0001: Frame: title row and a 560 column

- Status: Proposed
- Date: 2026-11-30
- Scope: `phi_monero_wallet_ui` (QML only)

## Context

The view ran full width with a plain "Monero" heading, then "No wallet open" and a second "Wallets" heading. The Bitcoin (#33), Ethereum (#44), Keys (#34), Keycard and Signer apps share one frame: a title with help and a line under it, content capped and centred at 560.

## Decision

Title row "Monero Wallet" with a help button and one line under it; the whole content column capped at 560 and centred (`width: Math.min(560, parent.width - 32)`). The extra headings go.

## Consequences

The wallet reads as part of the same family. A phone-width window gets the full width minus 16 px margins.

## Revised after the walk-through (2026-11-30)

The title row spans the window, as in the Bitcoin wallet; only the content under it (tabs, notices, the Wallets screen) is capped and centred at 560 (`Layout.maximumWidth`). On a phone-width window (< 480) the chip and the wallet menu move to a row under the title.

Second pass: the tab bar spans the window too. Each tab's scroll area is full width and centres a 560 column inside it, as in the Bitcoin wallet, so the scroll bar sits at the window's edge instead of over the cards; Activity's cards are centred the same way.

Third pass: Settings fits a phone: the password rows stack below 480 px, long node addresses wrap inside the column, and the Which Tor row (radio, state chip, Manage Tor) wraps instead of setting a minimum width wider than the window.
