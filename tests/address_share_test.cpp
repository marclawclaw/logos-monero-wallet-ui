// monero.addresses.share (src/address_share.*): what a request may say, the effect digest and the
// receipt. The digests are fixed vectors, computed apart from this code.
#include <QtTest>

#include <QJsonArray>
#include <QJsonDocument>

#include "address_share.h"

using namespace address_share;

namespace {
QJsonObject obj(const char *json) { return QJsonDocument::fromJson(json).object(); }
const QString kIntent = QStringLiteral("monero.addresses.share");
constexpr qint64 kNow = 1797768000;

QJsonObject params(const QJsonObject &more = {}, const QJsonObject &effect = {})
{
    QJsonObject e{{"schema", "monero.address.v1"}, {"chain", "monero:regtest"}};
    for (auto it = effect.begin(); it != effect.end(); ++it) e.insert(it.key(), it.value());
    QJsonObject p{{"purpose", "Be paid back"}, {"effect", e}};
    for (auto it = more.begin(); it != more.end(); ++it) p.insert(it.key(), it.value());
    return p;
}
QString code(const QJsonObject &p)
{
    Request r;
    QString why;
    return read(p, kNow, &r, &why);
}
}

class AddressShareTest : public QObject {
    Q_OBJECT
private slots:
    void the_effect_digest_is_over_dcbor()
    {
        QCOMPARE(effectDigest(kIntent, obj(R"({"schema":"monero.address.v1","chain":"monero:418015bb9ae982a1975da7d79277c270"})")),
                 QStringLiteral("364f253e222b89b207f3b404c690b5c08de4d43c5204ab71dfd82dd9202bc2b4"));
        QCOMPARE(effectDigest(kIntent, obj(R"({"reuse":"never","label":"zXMR redemption","chain":"monero:regtest","schema":"monero.address.v1"})")),
                 QStringLiteral("beee432df47c5f3833eb4da192ab3959db9cf60adb1b8bb87fe5fdde648f0509"));
        // A number, and a label beyond ASCII.
        QCOMPARE(effectDigest(kIntent, obj("{\"schema\":\"monero.address.v1\",\"chain\":\"monero:regtest\",\"account\":0,"
                                           "\"label\":\"loyer \xc3\xa9\",\"amount\":\"500000000000\",\"reuse\":\"ask\"}")),
                 QStringLiteral("eab11c6bd77128bb3d3a8af5059ca02d28f16c28e4ed75537eabbab7e9cb0413"));
        QCOMPARE(effectDigest(kIntent, obj(R"({"account":0.5})")), QString());
    }

    void chains_are_genesis_hashes_and_regtest_is_not_mainnet()
    {
        QCOMPARE(chainOf("mainnet"), QStringLiteral("monero:418015bb9ae982a1975da7d79277c270"));
        QCOMPARE(chainOf("testnet"), QStringLiteral("monero:48ca7cd3c8de5b6a4d53d2861fbdaedc"));
        QCOMPARE(chainOf("stagenet"), QStringLiteral("monero:76ee3cc98646292206cd3e86f74d88b4"));
        QCOMPARE(chainOf("regtest"), QStringLiteral("monero:regtest"));
        QCOMPARE(chainOf("other"), QString());
        for (const char *n : {"mainnet", "testnet", "stagenet", "regtest"}) QCOMPARE(networkOf(chainOf(n)), QString(n));
        QCOMPARE(networkOf("monero:0000"), QString());
    }

    void piconero_in_xmr()
    {
        QCOMPARE(xmrOf("500000000000"), QStringLiteral("0.5"));
        QCOMPARE(xmrOf("1"), QStringLiteral("0.000000000001"));
        QCOMPARE(xmrOf("12000000000000"), QStringLiteral("12"));
        QCOMPARE(xmrOf("0"), QStringLiteral("0"));
    }

    void the_receipt_says_the_subaddress_and_nothing_of_the_wallet()
    {
        Request r;
        QString why;
        QCOMPARE(read(params({{"refs", QJsonArray{"inv-7"}}}, {{"amount", "250000000000"}}), kNow, &r, &why), QString());
        const QJsonObject got = receipt(r, "8NEW");
        QCOMPARE(got, (QJsonObject{{"state", "done"}, {"effect", r.digest}, {"disclosed", QJsonArray()}, {"refs", QJsonArray{"inv-7"}},
                                   {"address", "monero:regtest:8NEW"}, {"fresh", true}, {"uri", "monero:8NEW?tx_amount=0.25"}}));
        QCOMPARE(read(params(), kNow, &r, &why), QString());
        QCOMPARE(receipt(r, "8NEW").value("uri").toString(), QStringLiteral("monero:8NEW"));
    }

    void expect_binds_the_effect()
    {
        Request r;
        QString why;
        QCOMPARE(read(params(), kNow, &r, &why), QString());
        QCOMPARE(code(params({{"expect", QJsonObject{{"effect", r.digest}}}, {"exact", true}})), QString());
        QCOMPARE(code(params({{"expect", QJsonObject{{"effect", QString(64, '0')}}}})), QStringLiteral("bad_request"));
        QCOMPARE(code(params({{"expect", QJsonObject{{"materialization", "ab"}}}})), QStringLiteral("bad_request"));
    }

    void malformed_requests_are_bad_requests_data()
    {
        QTest::addColumn<QJsonObject>("p");
        auto row = [](const char *name, const QJsonObject &p) { QTest::newRow(name) << p; };
        QJsonObject none = params();
        none.remove("purpose");
        row("no purpose", none);
        row("empty purpose", params({{"purpose", ""}}));
        row("long purpose", params({{"purpose", QString(257, 'a')}}));
        row("two-line purpose", params({{"purpose", "a\nb"}}));
        row("no effect", QJsonObject{{"purpose", "p"}});
        row("another schema", params({}, {{"schema", "monero.transfer.v1"}}));
        row("another family", params({}, {{"chain", "lez:local"}}));
        row("unknown field", params({}, {{"wallet", "w"}}));
        row("account not whole", params({}, {{"account", 1.5}}));
        row("label over 64 bytes", params({}, {{"label", QString::fromUtf8("\xc3\xa9").repeated(33)}}));
        row("amount in XMR", params({}, {{"amount", "0.5"}}));
        row("amount a number", params({}, {{"amount", 5}}));
        row("reuse", params({}, {{"reuse", "always"}}));
        row("exact", params({{"exact", "yes"}}));
        row("nine refs", params({{"refs", QJsonArray{"a", "a", "a", "a", "a", "a", "a", "a", "a"}}}));
        row("empty ref", params({{"refs", QJsonArray{""}}}));
        row("expiresAt", params({{"expiresAt", "soon"}}));
        row("manifest", params({{"manifest", QJsonObject{{"requires", QJsonArray{QJsonObject{{"kind", "luck"}}}}}}}));
        row("agreement", params({{"agreement", QJsonObject{{"by", "nobody"}}}}));
        row("a read with no grade", params({{"provenance", QJsonArray{QJsonObject{{"field", "label"}, {"class", "read"}}}}}));
        row("legs", params({{"legs", "two"}}));
    }
    void malformed_requests_are_bad_requests()
    {
        QFETCH(QJsonObject, p);
        QCOMPARE(code(p), QStringLiteral("bad_request"));
    }

    void what_this_wallet_cannot_do_fails_and_what_expired_is_cancelled()
    {
        QCOMPARE(code(params({}, {{"chain", "monero:0123456789abcdef0123456789abcdef"}})), QStringLiteral("failed"));
        QCOMPARE(code(params({}, {{"account", 1}})), QStringLiteral("failed"));
        QCOMPARE(code(params({{"legs", QJsonArray{QJsonObject{{"effect", QJsonObject()}}}}})), QStringLiteral("failed"));
        QCOMPARE(code(params({{"legs", QJsonArray()}})), QString());
        QCOMPARE(code(params({{"expiresAt", static_cast<double>(kNow)}})), QStringLiteral("cancelled"));
        QCOMPARE(code(params({{"expiresAt", static_cast<double>(kNow + 1)}})), QString());
    }

    void what_the_requester_says_is_listed()
    {
        Request r;
        QString why;
        const QJsonObject p = params(
            {{"manifest", obj(R"({"requires":[{"kind":"address","name":"xmr","party":"counterparty"}],"touches":[{"target":"monero:w","mode":"write"}]})")},
             {"agreement", obj(R"({"by":"group","threshold":{"k":2,"n":3}})")},
             {"provenance", QJsonDocument::fromJson(R"([{"field":"amount","class":"read","source":"rpc","grade":"attested"}])").array()}});
        QCOMPARE(read(p, kNow, &r, &why), QString());
        QCOMPARE(r.claims, (QStringList{QString::fromUtf8("Needs address “xmr”, from the counterparty"), QStringLiteral("Changes monero:w"),
                                        QStringLiteral("Agreed by a group, 2 of 3"),
                                        QString::fromUtf8("“amount” came from a read of outside state (rpc), on the source's word")}));
    }
};

QTEST_GUILESS_MAIN(AddressShareTest)
#include "address_share_test.moc"
