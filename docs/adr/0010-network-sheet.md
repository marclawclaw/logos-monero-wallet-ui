# ADR-0010: Network sheet: one recommendation, the node's state, plain words

- Status: Proposed
- Date: 2026-11-30
- Scope: `phi_monero_wallet_ui` (QML only)

## Context

Two green badges on different axes (MOST PRIVATE on a source, RECOMMENDED on a Tor mode), the own node in Logos offered without its state although `localNodeJson` has it, and a status line in engine terms ("Reachable · height 2261806 · direct · 387ms").

## Decision

Keep one badge, RECOMMENDED on the Tor mode; "the most private" becomes plain text beside Your own node. The In Logos option shows the node's state as a badge when the Monero Node app reports one. The sheet's and Settings' status line reads "Connected to a public node, over Tor · 649 ms"; the heights are in its tooltip.

## Consequences

No backend change: everything shown comes from what the backend already publishes.
