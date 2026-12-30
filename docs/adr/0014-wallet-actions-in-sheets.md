# ADR-0014: Change password and the recovery phrase in sheets

- Status: Proposed
- Date: 2026-11-30
- Scope: `phi_monero_wallet_ui` (QML only)

## Context

Settings carried password fields on the page: current and new password with a Change button, and a "password to reveal" field with Show seed / Show view key, whose secret then showed in a box on the page until Hide was pressed or the tab changed. Fields that take a password and a secret left on screen sit badly on a settings page, and they made it overflow on a phone.

## Decision

Settings lists the wallet's actions as rows, each with Open: **Change password** and **Recovery phrase and keys**. Each opens its sheet.

- Change password: current password, new password, the new one repeated (Change waits until they match). It waits for its job and shows a failure inside itself (ADR-0013).
- Recovery phrase and keys: one line on what each secret can do, the wallet password, then **Show recovery phrase** (primary) or **Show view key**; a view-only wallet offers only the view key. A wrong password shows in the sheet. The secret shows in the sheet with Copy and Done, and closing the sheet forgets both the password and the secret.

## Consequences

`oldPasswordField`, `newPasswordField`, `revealPasswordField`, `changePasswordButton`, `revealSeedButton`, `revealViewKeyButton` keep their names inside `passwordSheet` and `secretsSheet`; `newPasswordRepeatField`, `secretsError`, `copySecretButton` are new.
