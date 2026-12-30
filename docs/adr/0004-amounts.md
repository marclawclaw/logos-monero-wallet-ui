# ADR-0004: Amounts without trailing zeros

- Status: Proposed
- Date: 2026-11-30
- Scope: `phi_monero_wallet_ui` (QML only)

## Context

Every amount showed the engine's 12 decimals ("0.001000000000 XMR").

## Decision

`trimXmr()` drops trailing zeros, keeping one decimal ("0.001", "1.0"). Display only: what is sent and stored is unchanged.

## Consequences

Applies to Balance, Send (available, confirm card), Activity rows and details.
