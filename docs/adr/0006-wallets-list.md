# ADR-0006: Wallets: Add wallet, cards, open by tap

- Status: Proposed
- Date: 2026-11-30
- Scope: `phi_monero_wallet_ui` (QML only)

## Context

Five buttons in a row (Create, Restore phrase, Restore keys, Node, Refresh), all disabled with no reason while setup was needed; wallet rows with an Open button; an Open dialog that repeated the picked wallet's name as an editable field and had no Cancel.

## Decision

Until the network is set up, only the first-visit question shows (ADR-0003). Then: a "Wallets" heading with **Add wallet** (primary while the list is empty), which opens a sheet with three choices, each with one line of what it needs. A card per wallet, tapped or its Open pressed. The Open dialog names the picked wallet and asks only for the password ("Password (empty if it has none)"), with Cancel and a primary Open; it still asks for a name when opened without a pick (another app's request without a name, or a driver). The list reloads when shown instead of a Refresh button: wallet files can change outside the app.

## Consequences

`newWalletButton`, `restoreSeedOpen`, `restoreKeysOpen` move into `addWalletSheet`; `openSheet("add")` opens it; `openWalletNamed(name)` is the one way to open the dialog for a wallet.

## Revised after the walk-through (2026-11-30)

The description typed at Create (the backend's registry `label`, shown nowhere before) now shows under the wallet's name on its card, and the Create field says where it goes ("Description (optional)", with one line). Bug fixed: the field kept the last wallet's text, because the sheet cleared name and passwords on open but not the label.
