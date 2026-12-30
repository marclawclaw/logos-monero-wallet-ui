# ADR-0011: Use Tor for: say it was saved; your own Tor behind a link

- Status: Proposed
- Date: 2026-11-30
- Scope: `phi_monero_wallet_ui` (QML only)

## Context

A click on a Use Tor for option stores it at once (as designed), but the sheet only swapped Save for Done; nothing said it was stored or that Tor was starting. Choosing a Tor mode also opened "Which Tor" with both options, a third decision for everyone.

## Decision

After a click is stored: a green line "Saved for <network>. It applies when a wallet opens." for a few seconds. Which Tor shows the built-in Tor with its state chip and Manage Tor; "Your own Tor" appears behind "Use your own Tor instead…", or when it is the stored choice.

## Consequences

The behaviour (store on click) is unchanged; only what the person is told.
