# ADR-0015: Forget a wallet, behind a warning

- Status: Proposed (UI ready; waits for the backend)
- Date: 2026-11-30
- Scope: `phi_monero_wallet_ui` (QML); needs logos-monero-wallet-backend and logos-monero-wallet-core-module

## Context

There was no way to remove a wallet. The list comes from the wallet files on disk (`list_wallets` discovers them), so dropping a registry entry alone would bring the wallet back on the next read; neither the backend nor the core module can delete a wallet.

## Decision

Forgetting deletes the wallet's files for good (decided 2026-11-30). Each wallet card gets a trash icon, which opens a `LogosWarningDialog` in the error colour: what is deleted, that it can't be undone, that the money stays on the chain and only the 25-word recovery phrase reaches it again, and the wallet's name typed back before **Forget wallet** wakes up. It runs as a sheet job (ADR-0013): Forgetting…, a failure in the sheet, closes on success.

The button and dialog show only when the backend offers `forgetWallet` (`canForget`); today it doesn't, so nothing shows. Expected contract, filed upstream (https://github.com/logos-co/logos-monero-wallet-backend/issues/15, https://github.com/logos-co/logos-monero-wallet-core-module/issues/21): the UI backend slot `forgetWallet(name)` → `forget_wallet(name)` on the wallet backend (custodian only), `{ ok, jobId }`, job kind `forget`; refused while that wallet is open, opening or closing; the core module deletes `<name>`, `<name>.keys` and `<name>.address.txt`; the registry entry goes.

## Consequences

The UI backend (`src/`, `.rep`) needs the `forgetWallet` slot once the wallet backend has the call; that lands with this PR or a follow-up, depending on order.
