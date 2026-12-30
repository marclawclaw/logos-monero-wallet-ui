# ADR-0002: One network chip, and the Network sheet

- Status: Proposed
- Date: 2026-11-30
- Scope: `phi_monero_wallet_ui` (QML only)

## Context

The header had a network dropdown, a sync chip with block heights, a node chip with milliseconds, and a status line repeating the wallet name and percentage. The same state was said three times, in engine terms.

## Decision

One `LogosBadge` chip, as in the Bitcoin wallet: "<network> · <state>" with state in words (Not set up, Catching up 99%, Syncing, Waiting for Tor, Over Tor, Synced, Your node, Not connected, Unreachable). Green on mainnet, orange on test networks, yellow while something waits, red when it fails. Heights and the node line move to its tooltip. It opens the sheet, renamed **Network**, which now holds the network picker. The status line goes; the route line stays only while it holds sends back (catching up, waiting for Tor).

## Consequences

The tests read the chip (`networkChip`) instead of `syncChip` / `nodeChip` / `statusLine`. `nodeLine()` stays for the tooltip and Settings details.

Revised after the walk-through: nothing that comes and goes sits between the title row and the tabs, so opening a wallet no longer makes the layout jump. The route line (catching up directly, waiting for Tor) moves into the Balance tab under the card, and Send keeps its own "You can send once the wallet has moved to Tor." The notices and the error line sit under the tab bar, above the Wallets screen and the tab content.

Revised: while the node route waits for Tor to start (the node module answers reachable:false with a "waiting for Tor" / "Tor has not started yet" reason), the chip says "Connecting over Tor 40%" in the warning colour and the node line "Starting Tor to reach the node (40%)." Unreachable (error colour) is kept for a dial that actually failed. Before the first health answer the chip says "Connecting…".

Revised after reviewing the demo frame by frame: an open wallet drops its connection for 5 to 10 s while it reconnects, e.g. moving from the direct catch-up to Tor. The chip read that as a red "Not connected". Now: "Moving to Tor…" once caught up and switching, "Connecting over Tor…" (or "Connecting…") while it reconnects, both in the waiting colour. "Not connected" (error colour) shows only after 30 s without a connection. A "0%" Tor progress is left out ("Connecting over Tor…").
