#pragma once

#include <type_traits>
#include <utility>

#include <QString>

// monero.wallet.tx_key needs monero_wallet_backend.reveal_tx_key(password, txid): a custodian
// pass-through to the engine's revealTxKey, as reveal_view_key is to revealViewKey. Neither the
// backend nor upstream monero_wallet_core_module has it yet (README, "Needs from the backend"), and
// the typed client is generated from the backend this app is built against, so the call is made
// only where that client has it. Built against one without, the intent answers failed at once.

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
