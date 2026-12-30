# ADR-0007: Balance tab

- Status: Proposed
- Date: 2026-11-30
- Scope: `phi_monero_wallet_ui` (QML only)

## Context

The Home tab showed "Wallet: test", the balance with 12 decimals, "Unlocked: …" and a Refresh button.

## Decision

The tab is **Balance**, as in the Bitcoin wallet: one stat card (balance; caption "All of it is available" or "Available now: N XMR"). When part of it is locked, one line says money just received can be spent after 10 confirmations, about 20 minutes, with an (i) on why. No Refresh: balances follow the backend's balance events and its 3 s poll.

## Consequences

"Unlocked" (Monero's term) becomes "Available". `balanceText` / `unlockedText` stay as hidden items for drivers.

Third pass: Balance centres its column the way the other tabs do (it sat left: a layout alignment did not apply to the stat card).
