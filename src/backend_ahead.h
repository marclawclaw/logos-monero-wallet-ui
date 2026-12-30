#pragma once

#include <functional>
#include <type_traits>
#include <utility>

#include <QString>

// Calls into a phi_monero_wallet_backend newer than upstream's (README, "Needs from the backend"). The
// typed client is generated from the backend this app is built against, so each call is made only
// where that client has the method; built against one without, the feature says it is unavailable.

// ---- monero.wallet.tx_key: reveal_tx_key(password, txid) ----
// A custodian pass-through to the engine's revealTxKey, as reveal_view_key is to revealViewKey.

template <typename Backend, typename = void>
struct CanRevealTxKey : std::false_type {};

template <typename Backend>
struct CanRevealTxKey<Backend, std::void_t<decltype(std::declval<Backend &>().reveal_tx_key(
                                   std::declval<const QString &>(), std::declval<const QString &>()))>>
    : std::true_type {};

template <typename Backend>
constexpr bool canRevealTxKey = CanRevealTxKey<Backend>::value;

// `{ ok, txid, txKey }`, or `{ ok: false, error }`.
template <typename Backend>
QString revealTxKey(Backend &backend, const QString &password, const QString &txid) {
    if constexpr (canRevealTxKey<Backend>) return backend.reveal_tx_key(password, txid);
    else {
        (void)backend; (void)password; (void)txid;
        return QStringLiteral("{\"ok\":false,\"error\":\"this wallet's backend cannot reveal transaction keys\"}");
    }
}

// ---- automation: grant_automation(doc), revoke_automation(wallet, module), automation_status() ----
// A custodian lets a named module use ONE wallet, while it is open, without a person confirming:
// scope "duties", or "duties+payouts". automation_status() lists every grant, each hot.

template <typename Backend, typename = void>
struct CanAutomate : std::false_type {};

template <typename Backend>
struct CanAutomate<Backend, std::void_t<
    decltype(std::declval<Backend &>().grant_automation(std::declval<const QString &>())),
    decltype(std::declval<Backend &>().revoke_automation(std::declval<const QString &>(), std::declval<const QString &>())),
    decltype(std::declval<Backend &>().automation_status())>>
    : std::true_type {};

template <typename Backend>
constexpr bool canAutomate = CanAutomate<Backend>::value;

// Whatever the event carries.
struct AnyPayload {
    template <typename... A> void operator()(A &&...) const {}
};

template <typename Backend, typename = void>
struct CanWatchAutomation : std::false_type {};

template <typename Backend>
struct CanWatchAutomation<Backend, std::void_t<decltype(std::declval<Backend &>().onAutomation_changed(AnyPayload{}))>>
    : std::true_type {};

namespace automation {
inline QString unavailable() {
    return QStringLiteral("{\"ok\":false,\"error\":\"this wallet's backend cannot automate a wallet\"}");
}

// `{ wallet, module, scope, expiresAt? }` → `{ ok, … }`.
template <typename Backend>
QString grant(Backend &backend, const QString &doc) {
    if constexpr (canAutomate<Backend>) return backend.grant_automation(doc);
    else { (void)backend; (void)doc; return unavailable(); }
}

// `module` empty revokes every grant on `wallet`.
template <typename Backend>
QString revoke(Backend &backend, const QString &wallet, const QString &module) {
    if constexpr (canAutomate<Backend>) return backend.revoke_automation(wallet, module);
    else { (void)backend; (void)wallet; (void)module; return unavailable(); }
}

// `{ ok, grants: [{ wallet, module, scope, grantedAt, expiresAt?, hot, open }] }`.
template <typename Backend>
QString status(Backend &backend) {
    if constexpr (canAutomate<Backend>) return backend.automation_status();
    else { (void)backend; return unavailable(); }
}

// `changed()` on every automation_changed event, where the backend has the event.
template <typename Backend>
void watch(Backend &backend, std::function<void()> changed) {
    if constexpr (CanWatchAutomation<Backend>::value)
        backend.onAutomation_changed([changed](auto &&...) { changed(); });
    else { (void)backend; (void)changed; }
}
}  // namespace automation
