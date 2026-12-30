# ADR-0012: Activity: a card per payment

- Status: Proposed
- Date: 2026-11-30
- Scope: `phi_monero_wallet_ui` (QML only)

## Context

Rows showed raw confirmation counts ("11 conf", "26142 conf"), 12 decimals, a truncated txid and a Details button; a payment to yourself showed only "to yourself · fee …".

## Decision

A card per payment: Received / Sent / To yourself, the date, the amount (green when received; for yourself, the fee that left), and the state in words: Pending, Confirming · n of 10, Confirmed, Failed. Tap the card for the details (unchanged, amounts trimmed). No Refresh: history follows the sync height on the backend's poll.

## Consequences

The confirmation count stays in the details.
