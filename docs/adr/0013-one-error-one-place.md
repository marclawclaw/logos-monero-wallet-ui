# ADR-0013: One error, one place

- Status: Proposed
- Date: 2026-11-30
- Scope: `phi_monero_wallet_ui` (QML only)

## Context

Open, Create, Restore from phrase and Restore from keys closed their sheet the moment the job was sent. A failure ("open: invalid password") then landed on the page's error line, which sat behind the sheet when the person tried again, and stayed there after: the error appeared under the modal, in engine words.

## Decision

The rule the Signer, Keys, Keycard, Ethereum and Bitcoin apps already follow. A sheet that starts a job stays open until the job settles (`sheetJob`): its button reads Opening… / Creating… / Restoring… and Cancel waits. Success closes it. A failure shows inside the sheet, in words ("Wrong password. Try again.", "A wallet with this name already exists…", "That recovery phrase isn't valid…"), and the page line is cleared so it doesn't repeat it later. A refusal before any job starts (only `lastError`) is caught the same way. The page's error line hides while any sheet is open.

## Consequences

Each job sheet has its own error line (`openSheetError`, `createSheetError`, `seedSheetError`, `keysSheetError`). The password field empties on submit, so a wrong password is retyped. Not changed: the Network sheet already kept its own notes; Settings' actions are inline, not sheets.

Revised: a sheet keeps the typed password (as dots, the field locked) while its job runs, so it no longer flashes empty; a failure clears it to retype, success closes the sheet, which clears it.
