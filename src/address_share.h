#pragma once

#include <QJsonObject>
#include <QString>
#include <QStringList>

// monero.addresses.share of the Monero profile of the draft LIP 601 (monero-wallet-intents.md, on the
// envelope of action-intents.md): what a request may say, the effect's digest and the receipt.
// Qt Core alone: tests/address_share_test.cpp.
namespace address_share {

// SHA-256(dCBOR(["logos.action.effect.v1", {"intent": intent, "effect": effect}])) in hex, "" when the
// effect holds a number that is not an integer.
QString effectDigest(const QString &intent, const QJsonObject &effect);

// The CAIP-2 chain of a wallet network (mainnet, stagenet, testnet, regtest), "" for another name.
// The first 32 hex characters of the genesis block hash, except regtest: it starts from mainnet's
// genesis block, so by that rule it would be mainnet. It is "monero:regtest", which no hash can be.
QString chainOf(const QString &network);
// The other way round, "" for a chain this wallet does not serve.
QString networkOf(const QString &chain);

// Piconero (decimal digits) as XMR with no trailing zeros: "500000000000" is "0.5".
QString xmrOf(const QString &atomic);

struct Request {
    QString purpose, chain, network, label;
    // Piconero, "" when none was given.
    QString amount;
    QString digest;
    QStringList refs;
    // Unix seconds, 0 for none.
    qint64 expiresAt = 0;
    // What the requester says about the request (manifest, agreement, provenance), one line each, to
    // show as its claims.
    QStringList claims;
};

// "" when `params` can be served, else the answer's error: bad_request, failed (well formed, and this
// wallet cannot do it) or cancelled (expired at `now`). `why` says which, for the log.
QString read(const QJsonObject &params, qint64 now, Request *out, QString *why);

// The receipt for a subaddress made for `request`.
QJsonObject receipt(const Request &request, const QString &address);

}  // namespace address_share
