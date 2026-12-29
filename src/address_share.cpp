#include "address_share.h"

#include <algorithm>
#include <cmath>
#include <utility>
#include <vector>

#include <QCryptographicHash>
#include <QJsonArray>
#include <QRegularExpression>

namespace address_share {

namespace {

const QString kIntent = QStringLiteral("monero.addresses.share");
// The most a manifest's or provenance's list may hold: the sheet shows every entry.
constexpr int kMaxEntries = 16;
constexpr double kMaxInteger = 9007199254740991.0;

// ── dCBOR ────────────────────────────────────────────────────────────────
void head(QByteArray &out, int major, quint64 n)
{
    const char m = static_cast<char>(major << 5);
    if (n < 24) {
        out.append(static_cast<char>(m | static_cast<char>(n)));
        return;
    }
    const int bytes = n <= 0xff ? 1 : n <= 0xffff ? 2 : n <= 0xffffffffULL ? 4 : 8;
    out.append(static_cast<char>(m | (bytes == 1 ? 24 : bytes == 2 ? 25 : bytes == 4 ? 26 : 27)));
    for (int i = bytes - 1; i >= 0; --i) out.append(static_cast<char>((n >> (8 * i)) & 0xff));
}

void text(QByteArray &out, const QString &s)
{
    const QByteArray u = s.toUtf8();
    head(out, 3, static_cast<quint64>(u.size()));
    out.append(u);
}

bool encode(QByteArray &out, const QJsonValue &v)
{
    switch (v.type()) {
    case QJsonValue::Null: out.append(static_cast<char>(0xf6)); return true;
    case QJsonValue::Bool: out.append(static_cast<char>(v.toBool() ? 0xf5 : 0xf4)); return true;
    case QJsonValue::String: text(out, v.toString()); return true;
    case QJsonValue::Double: {
        const double d = v.toDouble();
        if (std::floor(d) != d || std::fabs(d) > kMaxInteger) return false;
        if (d >= 0) head(out, 0, static_cast<quint64>(d));
        else head(out, 1, static_cast<quint64>(-d) - 1);
        return true;
    }
    case QJsonValue::Array: {
        const QJsonArray a = v.toArray();
        head(out, 4, static_cast<quint64>(a.size()));
        for (const QJsonValue &e : a)
            if (!encode(out, e)) return false;
        return true;
    }
    case QJsonValue::Object: {
        const QJsonObject o = v.toObject();
        // Keys sorted bytewise by their encoded form.
        std::vector<std::pair<QByteArray, QJsonValue>> entries;
        for (auto it = o.begin(); it != o.end(); ++it) {
            QByteArray k;
            text(k, it.key());
            entries.emplace_back(k, it.value());
        }
        std::sort(entries.begin(), entries.end(), [](const auto &a, const auto &b) {
            return std::lexicographical_compare(a.first.begin(), a.first.end(), b.first.begin(), b.first.end(),
                                                [](char x, char y) { return static_cast<unsigned char>(x) < static_cast<unsigned char>(y); });
        });
        head(out, 5, static_cast<quint64>(entries.size()));
        for (const auto &e : entries) {
            out.append(e.first);
            if (!encode(out, e.second)) return false;
        }
        return true;
    }
    default: return false;
    }
}

// ── Reading a request ────────────────────────────────────────────────────

// A line that can be shown as it is: a string of `min` to `max` characters with no control, format
// (zero-width, bidirectional) or line and paragraph separator that would make it read as another.
bool line(const QJsonValue &v, int min, int max)
{
    static const QRegularExpression hidden(QStringLiteral("[\\p{Cc}\\p{Cf}\\p{Zl}\\p{Zp}]"),
                                           QRegularExpression::UseUnicodePropertiesOption);
    if (!v.isString()) return false;
    const QString s = v.toString();
    const qsizetype n = s.toUcs4().size();
    return n >= min && n <= max && !s.contains(hidden);
}

bool word(const QJsonValue &v, const QStringList &among) { return v.isString() && among.contains(v.toString()); }

bool onlyKeys(const QJsonObject &o, const QStringList &keys)
{
    for (auto it = o.begin(); it != o.end(); ++it)
        if (!keys.contains(it.key())) return false;
    return true;
}

bool wholeNumber(const QJsonValue &v)
{
    return v.isDouble() && v.toDouble() >= 0 && v.toDouble() <= kMaxInteger && std::floor(v.toDouble()) == v.toDouble();
}

// A list the params may carry: absent, or an array of at most kMaxEntries objects.
bool objects(const QJsonObject &in, const QString &key, QJsonArray *out)
{
    if (!in.contains(key)) return true;
    if (!in.value(key).isArray()) return false;
    *out = in.value(key).toArray();
    if (out->size() > kMaxEntries) return false;
    for (const QJsonValue &v : std::as_const(*out))
        if (!v.isObject()) return false;
    return true;
}

bool readManifest(const QJsonObject &params, QStringList *claims)
{
    if (!params.contains("manifest")) return true;
    if (!params.value("manifest").isObject()) return false;
    const QJsonObject manifest = params.value("manifest").toObject();
    if (!onlyKeys(manifest, {"requires", "touches"})) return false;
    QJsonArray needs, touches;
    if (!objects(manifest, "requires", &needs) || !objects(manifest, "touches", &touches)) return false;
    for (const QJsonValue &v : std::as_const(needs)) {
        const QJsonObject r = v.toObject();
        if (!onlyKeys(r, {"kind", "name", "party", "target", "remedy"})
            || !word(r.value("kind"), {"module", "environment", "authority", "infra", "capability", "address", "asset"})
            || !word(r.value("party"), {"instance", "requester", "contributor", "counterparty", "payer"})
            || !line(r.value("name"), 1, 128))
            return false;
        for (const char *k : {"target", "remedy"})
            if (r.contains(k) && !line(r.value(k), 1, 128)) return false;
        *claims << QStringLiteral("Needs %1 “%2”, from the %3%4%5")
                       .arg(r.value("kind").toString(), r.value("name").toString(), r.value("party").toString(),
                            r.contains("target") ? QStringLiteral(", at ") + r.value("target").toString() : QString(),
                            r.contains("remedy") ? QStringLiteral(" (met by ") + r.value("remedy").toString() + ")" : QString());
    }
    for (const QJsonValue &v : std::as_const(touches)) {
        const QJsonObject t = v.toObject();
        if (!onlyKeys(t, {"target", "mode"}) || !word(t.value("mode"), {"read", "write"}) || !line(t.value("target"), 1, 256))
            return false;
        *claims << QStringLiteral("%1 %2").arg(t.value("mode").toString() == "read" ? "Reads" : "Changes", t.value("target").toString());
    }
    return true;
}

bool readAgreement(const QJsonObject &params, QStringList *claims)
{
    if (!params.contains("agreement")) return true;
    const QJsonObject a = params.value("agreement").toObject();
    if (!params.value("agreement").isObject() || !onlyKeys(a, {"by", "threshold", "record"}) || !word(a.value("by"), {"self", "group"}))
        return false;
    QString said = a.value("by").toString() == "self" ? QStringLiteral("Decided by you, in that app") : QStringLiteral("Agreed by a group");
    if (a.contains("threshold")) {
        const QJsonObject t = a.value("threshold").toObject();
        if (!onlyKeys(t, {"k", "n"}) || !wholeNumber(t.value("k")) || !wholeNumber(t.value("n"))) return false;
        said += QStringLiteral(", %1 of %2").arg(t.value("k").toDouble(), 0, 'f', 0).arg(t.value("n").toDouble(), 0, 'f', 0);
    }
    if (a.contains("record")) {
        static const QRegularExpression digest(QStringLiteral("^[0-9a-f]{64}$"));
        const QString record = a.value("record").toString();
        if (!digest.match(record).hasMatch()) return false;
        said += QStringLiteral(" (record %1…)").arg(record.left(8));
    }
    *claims << said;
    return true;
}

bool readProvenance(const QJsonObject &params, QStringList *claims)
{
    QJsonArray inputs;
    if (!objects(params, "provenance", &inputs)) return false;
    for (const QJsonValue &v : std::as_const(inputs)) {
        const QJsonObject p = v.toObject();
        if (!onlyKeys(p, {"field", "class", "source", "grade"}) || !line(p.value("field"), 1, 64)
            || !word(p.value("class"), {"person", "group", "read", "derived"})
            || (p.contains("source") && !line(p.value("source"), 1, 128))
            || (p.contains("grade") && !word(p.value("grade"), {"verified", "attested"})))
            return false;
        const QString cls = p.value("class").toString();
        QString from = cls == "person" ? QStringLiteral("you, in that app")
                       : cls == "group" ? QStringLiteral("a member of its group")
                       : cls == "read" ? QStringLiteral("a read of outside state")
                                       : QStringLiteral("its own computing");
        if (p.contains("source")) from += QStringLiteral(" (%1)").arg(p.value("source").toString());
        if (cls == "read") {
            // Every read is shown with its grade.
            if (!p.contains("grade")) return false;
            from += p.value("grade").toString() == "verified" ? ", checked" : ", on the source's word";
        }
        *claims << QStringLiteral("“%1” came from %2").arg(p.value("field").toString(), from);
    }
    return true;
}

}  // namespace

QString effectDigest(const QString &intent, const QJsonObject &effect)
{
    const QJsonArray record{QStringLiteral("logos.action.effect.v1"), QJsonObject{{"intent", intent}, {"effect", effect}}};
    QByteArray bytes;
    if (!encode(bytes, record)) return QString();
    return QString::fromLatin1(QCryptographicHash::hash(bytes, QCryptographicHash::Sha256).toHex());
}

QString chainOf(const QString &network)
{
    if (network == "mainnet") return QStringLiteral("monero:418015bb9ae982a1975da7d79277c270");
    if (network == "testnet") return QStringLiteral("monero:48ca7cd3c8de5b6a4d53d2861fbdaedc");
    if (network == "stagenet") return QStringLiteral("monero:76ee3cc98646292206cd3e86f74d88b4");
    if (network == "regtest") return QStringLiteral("monero:regtest");
    return QString();
}

QString networkOf(const QString &chain)
{
    for (const char *n : {"mainnet", "testnet", "stagenet", "regtest"})
        if (chainOf(n) == chain) return n;
    return QString();
}

QString xmrOf(const QString &atomic)
{
    const QString padded = atomic.rightJustified(13, '0');
    QString whole = padded.left(padded.size() - 12);
    while (whole.size() > 1 && whole.startsWith('0')) whole.remove(0, 1);
    QString frac = padded.right(12);
    while (frac.endsWith('0')) frac.chop(1);
    return frac.isEmpty() ? whole : whole + '.' + frac;
}

QString read(const QJsonObject &params, qint64 now, Request *out, QString *why)
{
    auto bad = [why](const char *what) {
        *why = what;
        return QStringLiteral("bad_request");
    };
    auto cannot = [why](const char *what) {
        *why = what;
        return QStringLiteral("failed");
    };
    Request r;
    if (!line(params.value("purpose"), 1, 256)) return bad("purpose");
    r.purpose = params.value("purpose").toString();

    if (!params.value("effect").isObject()) return bad("effect is not an object");
    const QJsonObject effect = params.value("effect").toObject();
    // Nothing the sheet cannot show decoded.
    if (!onlyKeys(effect, {"schema", "chain", "account", "label", "amount", "reuse"})) return bad("a field monero.address.v1 does not have");
    if (effect.value("schema").toString() != "monero.address.v1") return bad("schema is not monero.address.v1");
    static const QRegularExpression chain(QStringLiteral("^monero:[-_a-zA-Z0-9]{1,32}$"));
    r.chain = effect.value("chain").toString();
    if (!chain.match(r.chain).hasMatch()) return bad("chain is not a monero chain");
    if (effect.contains("account") && !wholeNumber(effect.value("account"))) return bad("account");
    if (effect.contains("label")) {
        // CDDL's .size on a text string counts bytes.
        if (!line(effect.value("label"), 0, 64) || effect.value("label").toString().toUtf8().size() > 64) return bad("label");
        r.label = effect.value("label").toString();
    }
    if (effect.contains("amount")) {
        static const QRegularExpression digits(QStringLiteral("^[0-9]{1,20}$"));
        bool fits = false;
        r.amount = effect.value("amount").toString();
        if (!effect.value("amount").isString() || !digits.match(r.amount).hasMatch()) return bad("amount is not decimal piconero");
        r.amount.toULongLong(&fits);
        if (!fits) return bad("amount is too large");
    }
    // "ask" allows an address used before; this wallet makes a new one either way.
    if (effect.contains("reuse") && !word(effect.value("reuse"), {"never", "ask"})) return bad("reuse");
    r.digest = effectDigest(kIntent, effect);
    if (r.digest.isEmpty()) return bad("a number that is not an integer");

    if (params.contains("expect")) {
        const QJsonObject expect = params.value("expect").toObject();
        if (!params.value("expect").isObject() || !onlyKeys(expect, {"effect", "materialization"})) return bad("expect");
        if (expect.contains("effect") && expect.value("effect").toString() != r.digest) return bad("expect.effect is another effect's");
        // An address share has no materialization a requester could know.
        if (expect.contains("materialization")) return bad("expect.materialization");
    }
    if (params.contains("exact") && !params.value("exact").isBool()) return bad("exact");
    if (params.contains("refs")) {
        const QJsonArray refs = params.value("refs").toArray();
        if (!params.value("refs").isArray() || refs.size() > 8) return bad("refs");
        for (const QJsonValue &v : refs) {
            const qsizetype n = v.toString().toUcs4().size();
            if (!v.isString() || n < 1 || n > 128) return bad("refs");
            r.refs << v.toString();
        }
    }
    if (params.contains("expiresAt")) {
        if (!wholeNumber(params.value("expiresAt"))) return bad("expiresAt");
        r.expiresAt = static_cast<qint64>(params.value("expiresAt").toDouble());
    }
    if (!readManifest(params, &r.claims)) return bad("manifest");
    if (!readAgreement(params, &r.claims)) return bad("agreement");
    if (!readProvenance(params, &r.claims)) return bad("provenance");
    if (params.contains("legs") && !params.value("legs").isArray()) return bad("legs");

    // Well formed from here on; what follows is what this wallet cannot do.
    if (!params.value("legs").toArray().isEmpty()) return cannot("legs: one address a request");
    r.network = networkOf(r.chain);
    if (r.network.isEmpty()) return cannot("a chain this wallet does not serve");
    if (effect.value("account").toDouble(0) != 0) return cannot("only account 0 is shared from");
    if (params.contains("expiresAt") && now >= r.expiresAt) {
        *why = "expired";
        return QStringLiteral("cancelled");
    }
    *out = r;
    return QString();
}

QJsonObject receipt(const Request &request, const QString &address)
{
    QString uri = QStringLiteral("monero:") + address;
    if (!request.amount.isEmpty()) uri += QStringLiteral("?tx_amount=") + xmrOf(request.amount);
    return QJsonObject{{"state", "done"},
                       {"effect", request.digest},
                       {"disclosed", QJsonArray()},
                       {"refs", QJsonArray::fromStringList(request.refs)},
                       {"address", request.chain + ':' + address},
                       {"fresh", true},
                       {"uri", uri}};
}

}  // namespace address_share
