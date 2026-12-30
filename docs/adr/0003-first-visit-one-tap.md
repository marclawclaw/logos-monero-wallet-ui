# ADR-0003: First visit: Use recommended, or Customise

- Status: Proposed
- Date: 2026-11-30
- Scope: `phi_monero_wallet_ui` (QML only)

## Context

A network's first visit showed a notice "Set up Node for stagenet" with **Open Node**, which opened a settings sheet, not a node, while the app also has **Open Monero Node** that does open the Node app. The sheet then asked up to four decisions (source, which public node, Use Tor for, which Tor) before any wallet could open. An install from before Use Tor for came back as `torUse: none, existing: true, torUseChosen: false`: "Nothing" preselected next to a RECOMMENDED badge on another option, and Save kept Tor off without saying why.

## Decision

The Wallets screen asks one thing, as the Bitcoin wallet does: "Connect to <network>", one sentence on what recommended means, **Use recommended** (primary) and **Customise…** (the sheet). Recommended is never weaker than what is stored: Everything stays Everything, anything else becomes Only what identifies you. An install that connected directly is told so ("This wallet connected directly so far.") on the Wallets screen and in the sheet, with a one-tap way to Tor. The sheet itself still preselects what is stored, so nothing changes without a click.

## Consequences

`saveNodeSetup(mode)` takes the mode. `nodeSetupNotice` / `nodeSetupButton` become `quickSetup` / `quickSetupCustomise`; the doctest and state test follow.
