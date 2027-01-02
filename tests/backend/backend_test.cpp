// MoneroWalletUiBackend's slots and deliveries, driven end to end against a fake
// phi_monero_wallet_backend and intents_module (fakes/logos_sdk.h). The view is a replica: what it
// shows of the backend's state arrives late, so a second press reaches a slot before its button
// hides, and the slot has to hold. An answer to intents_module reports what already happened, so
// it has to arrive.
#include <QtTest>

#include "logos_sdk.h"
#include "monero_wallet_ui_backend.h"
#include "backend_ahead.h"

namespace {
QJsonObject parse(const QString &s) { return QJsonDocument::fromJson(s.toUtf8()).object(); }
const QString kOpen = QStringLiteral("{\"ok\":true,\"state\":\"ready\",\"wallet\":\"w\",\"network\":\"stagenet\"}");
const QString kClosed = QStringLiteral("{\"ok\":true,\"state\":\"no_wallet\"}");

const QString kWallets = QStringLiteral("{\"ok\":true,\"wallets\":[{\"name\":\"w\",\"network\":\"stagenet\"},{\"name\":\"savings\",\"network\":\"testnet\"},"
                                        "{\"name\":\"main\",\"network\":\"mainnet\"},{\"name\":\"fresh\",\"network\":\"\"}]}");
const QString kSavings = QStringLiteral("{\"ok\":true,\"state\":\"ready\",\"wallet\":\"savings\",\"network\":\"testnet\"}");
// monero.wallet.automate's params, as a requester sends them.
QString automateParams(const QString &wallet = QStringLiteral("w"), const QString &module = QStringLiteral("zxmr_module"),
                       const QString &scope = QStringLiteral("duties"), const QString &purpose = QString()) {
    QJsonObject o{{"wallet", wallet}, {"module", module}, {"scope", scope}};
    if (!purpose.isNull()) o.insert("purpose", purpose);
    return QString::fromUtf8(QJsonDocument(o).toJson(QJsonDocument::Compact));
}
const QString kAutomate = QStringLiteral("monero.wallet.automate");
// What phi_monero_wallet_backend answers a grant: the grant it recorded.
// `expiresAt` 0: it records no end date, as the backend answers (null).
QString granted(const QString &scope, const QString &module = QStringLiteral("zxmr_module"), const QString &wallet = QStringLiteral("w"),
                qint64 expiresAt = 0) {
    return QStringLiteral("{\"ok\":true,\"grant\":{\"wallet\":\"%1\",\"module\":\"%2\",\"scope\":\"%3\",\"grantedAt\":1,\"expiresAt\":%4}}")
        .arg(wallet, module, scope, expiresAt > 0 ? QString::number(expiresAt) : QStringLiteral("null"));
}
// The clock every test reads: 2026-12-20 12:00 UTC. 90 days on is 20 Mar 2027.
constexpr qint64 kNow = 1797768000;
constexpr qint64 kDay = 86400;
constexpr qint64 kIn90 = kNow + 90 * kDay;
const QString kIn90Date = QStringLiteral("20 Mar 2027");
// The body of automation_status for one grant on w.
QString heldGrant(const QString &module, const QString &scope, qint64 expiresAt) {
    return QStringLiteral("{\"wallet\":\"w\",\"module\":\"%1\",\"scope\":\"%2\",\"grantedAt\":1,\"expiresAt\":%3}")
        .arg(module, scope, expiresAt > 0 ? QString::number(expiresAt) : QStringLiteral("null"));
}
QString statusOf(const QStringList &grants, const QStringList &expired = {}) {
    return QStringLiteral("{\"ok\":true,\"grants\":[%1],\"expired\":[%2]}").arg(grants.join(','), expired.join(','));
}

QStringList g_log;
QtMessageHandler g_prev = nullptr;
void capture(QtMsgType type, const QMessageLogContext &context, const QString &message) {
    g_log << message;
    if (g_prev) g_prev(type, context, message);
}
bool logged(const QString &text) {
    for (const QString &l : g_log)
        if (l.contains(text)) return true;
    return false;
}
// What a sync call does while it waits for its reply: runs the event loop, where timers, events and
// the view's calls start other work.
void spin(int ms) {
    QEventLoop loop;
    QTimer::singleShot(ms, &loop, &QEventLoop::quit);
    loop.exec();
}
}

class BackendTest : public QObject {
    Q_OBJECT

    LogosModules *m = nullptr;
    MoneroWalletUiBackend *b = nullptr;

    FakeWalletBackend &wallet() { return m->phi_monero_wallet_backend; }
    FakeIntents &intents() { return m->intents; }
    void start() {
        b->_logosCoreSetLogosModulesPtr_(m);
        b->_logosCoreSetContext_({}, {}, {});
    }
    // A send prepared as s1 and previewed.
    void previewed() {
        wallet().answer("prepare_send", "{\"ok\":true,\"requestId\":\"s1\"}");
        wallet().answer("send_status", "{\"ok\":true,\"requestId\":\"s1\",\"state\":\"previewed\"}");
        b->prepareSend("{\"address\":\"5A\",\"amountXmr\":\"0.1\"}");
        QTRY_COMPARE_WITH_TIMEOUT(parse(b->sendStatusJson()).value("state").toString(), QStringLiteral("previewed"), 5000);
    }

    // A handed-over send reaches `state`, and the person takes it off the screen (Done, View in
    // Activity, Dismiss) while the reads that follow are out, as each spins the event loop. The
    // review is answered with how the send settled: it read as cancelled, a payment that went out too.
    void dismissDuringTheReadsAfter(const QString &dispatch, const QString &state, const QString &reply) {
        start();
        wallet().answer("send_status", "{\"ok\":true,\"requestId\":\"s7\",\"requester\":\"probe_backend\",\"state\":\"previewed\"}");
        b->deliver(dispatch, "monero.wallet.review_send", "{\"requestId\":\"s7\"}", "probe_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->sendRequestId(), QStringLiteral("s7"), 5000);
        wallet().answer("confirm_send", "{\"ok\":true,\"jobId\":\"b1\"}");
        b->confirmSend();
        bool dismissed = false;
        wallet().answers["balances"] = [this, &dismissed, state](const QVariantList &) {
            if (!dismissed && parse(b->sendStatusJson()).value("state").toString() == state) { dismissed = true; b->dismissSend(); }
            return QStringLiteral("{\"ok\":true}");
        };
        wallet().answer("send_status", reply);
        QTRY_VERIFY_WITH_TIMEOUT(dismissed, 5000);
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QTest::qWait(200);
        QCOMPARE(intents().responds.size(), 1);
        QCOMPARE(intents().responds.at(0).dispatch, dispatch);
    }

    // An unload that begins during the first of a read's two calls (a host that unloads from inside a
    // running event loop) starts no second one. The second still went out.
    void unloadDuringTheFirstCall(const QString &first, const QString &second) {
        start();
        b->_logosCoreSetUnloadFinished_([] {});
        const int before = wallet().count(second);
        const auto plain = wallet().answers.value(first);
        bool unloaded = false;
        wallet().answers[first] = [this, plain, &unloaded](const QVariantList &a) {
            if (!unloaded) { unloaded = true; b->_logosCoreAboutToUnload_(); }
            return plain ? plain(a) : QStringLiteral("{\"ok\":true}");
        };
        b->refresh();
        QVERIFY(unloaded);
        QCOMPARE(wallet().count(second), before);
    }

private slots:
    void init() {
        m = new LogosModules;
        b = new MoneroWalletUiBackend;
        wallet().answer("wallet_status", kOpen);
        b->setClock([] { return kNow; }, QTimeZone::UTC);
        g_log.clear();
        g_prev = qInstallMessageHandler(capture);
    }
    void cleanup() {
        // A reply to an answer just recorded is still on its way (the fake delivers each from the event
        // loop), to a backend that must still be there when it arrives.
        spin(30);
        qInstallMessageHandler(g_prev);
        delete b;
        delete m;
    }

    // A second Review while the first prepares is refused by phi_monero_wallet_backend ("a send is
    // already in flight"); that refusal used to sit under the send that was going fine.
    void prepareTwiceKeepsTheFirst() {
        start();
        int n = 0;
        wallet().answers["prepare_send"] = [&n](const QVariantList &) {
            return ++n == 1 ? QStringLiteral("{\"ok\":true,\"requestId\":\"s1\"}")
                            : QStringLiteral("{\"ok\":false,\"error\":\"a send is already in flight (s1: preparing)\"}");
        };
        b->prepareSend("{\"address\":\"5A\",\"amountXmr\":\"0.1\"}");
        b->prepareSend("{\"address\":\"5A\",\"amountXmr\":\"0.1\"}");
        QCOMPARE(wallet().count("prepare_send"), 1);
        QCOMPARE(b->sendRequestId(), QStringLiteral("s1"));
        QCOMPARE(b->sendError(), QString());
    }

    // The same, with the second press dispatched while the first's call is still out.
    void prepareReenteredKeepsTheFirst() {
        start();
        int n = 0;
        wallet().answers["prepare_send"] = [this, &n](const QVariantList &) {
            if (++n > 1) return QStringLiteral("{\"ok\":false,\"error\":\"a send is already in flight (s1: preparing)\"}");
            b->prepareSend("{\"address\":\"5A\",\"amountXmr\":\"0.1\"}");
            return QStringLiteral("{\"ok\":true,\"requestId\":\"s1\"}");
        };
        b->prepareSend("{\"address\":\"5A\",\"amountXmr\":\"0.1\"}");
        QCOMPARE(wallet().count("prepare_send"), 1);
        QCOMPARE(b->sendRequestId(), QStringLiteral("s1"));
        QCOMPARE(b->sendError(), QString());
    }

    // A send handed over while the person's own is being prepared waits: adopted, it would be
    // replaced on screen as the prepare answers.
    void aHandedOverSendWaitsForAPrepareOut() {
        start();
        QString handedOver;
        wallet().answer("send_status", "{\"ok\":true,\"requestId\":\"s9\",\"state\":\"previewed\"}");
        wallet().answers["prepare_send"] = [this, &handedOver](const QVariantList &) {
            handedOver = b->reviewSend("s9", "probe_backend");
            return QStringLiteral("{\"ok\":true,\"requestId\":\"s1\"}");
        };
        b->prepareSend("{\"address\":\"5A\",\"amountXmr\":\"0.1\"}");
        QCOMPARE(handedOver, QStringLiteral("busy"));
        QCOMPARE(b->sendRequestId(), QStringLiteral("s1"));
    }

    // A second Send is refused ("send is committing, not previewed"); that refusal used to stay
    // on screen through "Sent".
    void confirmTwiceSendsOnce() {
        start();
        previewed();
        int n = 0;
        wallet().answers["confirm_send"] = [&n](const QVariantList &) {
            return ++n == 1 ? QStringLiteral("{\"ok\":true,\"jobId\":\"b1\"}")
                            : QStringLiteral("{\"ok\":false,\"error\":\"send is committing, not previewed\"}");
        };
        b->confirmSend();
        b->confirmSend();
        QCOMPARE(wallet().count("confirm_send"), 1);
        wallet().answer("send_status", "{\"ok\":true,\"requestId\":\"s1\",\"state\":\"sent\",\"txids\":\"t1\"}");
        QTRY_COMPARE_WITH_TIMEOUT(parse(b->sendStatusJson()).value("state").toString(), QStringLiteral("sent"), 5000);
        QCOMPARE(b->sendError(), QString());
    }

    // A send the person confirmed is sent once, and a new one can be confirmed after it.
    void confirmAgainForTheNextSend() {
        start();
        previewed();
        wallet().answer("confirm_send", "{\"ok\":true,\"jobId\":\"b1\"}");
        b->confirmSend();
        wallet().answer("send_status", "{\"ok\":true,\"requestId\":\"s1\",\"state\":\"sent\",\"txids\":\"t1\"}");
        QTRY_COMPARE_WITH_TIMEOUT(parse(b->sendStatusJson()).value("state").toString(), QStringLiteral("sent"), 5000);
        b->dismissSend();
        previewed();
        b->confirmSend();
        QCOMPARE(wallet().count("confirm_send"), 2);
    }

    // A second Close wallet started a second job, which fails once the first has closed it; it
    // replaced the first as the one followed, so a close that worked read as failed.
    void closeTwiceClosesOnce() {
        start();
        int n = 0;
        wallet().answers["close_wallet"] = [&n](const QVariantList &) {
            return QStringLiteral("{\"ok\":true,\"jobId\":\"b%1\"}").arg(++n);
        };
        wallet().answers["job_status"] = [](const QVariantList &a) {
            return a.value(0).toString() == QLatin1String("b1")
                ? QStringLiteral("{\"ok\":true,\"jobId\":\"b1\",\"state\":\"done\"}")
                : QStringLiteral("{\"ok\":true,\"jobId\":\"b2\",\"state\":\"failed\",\"error\":\"no wallet is open\"}");
        };
        b->closeWallet();
        b->closeWallet();
        QCOMPARE(wallet().count("close_wallet"), 1);
        QTRY_VERIFY_WITH_TIMEOUT(!b->busy(), 5000);
        QCOMPARE(parse(b->lastJobJson()).value("state").toString(), QStringLiteral("done"));
        QCOMPARE(b->lastError(), QString());
    }

    // A job phi_monero_wallet_backend no longer knows (it started over) never settles: following it
    // kept busy set, and every wallet action disabled, for good.
    void aJobTheBackendLostEnds() {
        start();
        wallet().answer("open_wallet", "{\"ok\":true,\"jobId\":\"b1\"}");
        wallet().answer("job_status", "{\"ok\":false,\"error\":\"unknown jobId\"}");
        b->openWallet("w", "pw");
        QVERIFY(b->busy());
        QTRY_VERIFY_WITH_TIMEOUT(!b->busy(), 5000);
        QCOMPARE(b->pendingJobId(), QString());
        const QJsonObject last = parse(b->lastJobJson());
        QCOMPARE(last.value("kind").toString(), QStringLiteral("open"));
        QCOMPARE(last.value("state").toString(), QStringLiteral("failed"));
        // And the next one starts.
        wallet().answer("open_wallet", "{\"ok\":true,\"jobId\":\"b2\"}");
        b->openWallet("w", "pw");
        QCOMPARE(b->pendingJobId(), QStringLiteral("b2"));
    }

    // A status read that got no reply is not an answer: the poll stopped on it, and the send
    // stayed on screen as it was.
    void theSendPollOutlivesANoReply() {
        start();
        wallet().answer("prepare_send", "{\"ok\":true,\"requestId\":\"s1\"}");
        int n = 0;
        wallet().answers["send_status"] = [&n](const QVariantList &) {
            return ++n == 1 ? QString() : QStringLiteral("{\"ok\":true,\"requestId\":\"s1\",\"state\":\"previewed\"}");
        };
        b->prepareSend("{\"address\":\"5A\",\"amountXmr\":\"0.1\"}");
        QTRY_COMPARE_WITH_TIMEOUT(parse(b->sendStatusJson()).value("state").toString(), QStringLiteral("previewed"), 5000);
        QCOMPARE(b->sendError(), QString());
    }

    // phi_monero_wallet_backend started over and forgot a send still to be decided: it never went out,
    // so the form comes back. Kept on screen, it wedged the Send tab: the form stayed hidden.
    void aForgottenUndecidedSendBringsTheFormBack() {
        start();
        previewed();
        wallet().answer("send_status", "{\"ok\":false,\"error\":\"unknown requestId\"}");
        QTRY_COMPARE_WITH_TIMEOUT(b->sendRequestId(), QString(), 5000);
        QCOMPARE(b->sendStatusJson(), QStringLiteral("{}"));
        QCOMPARE(b->sendError(), QStringLiteral("unknown requestId"));
        // The next send prepares.
        wallet().answer("prepare_send", "{\"ok\":true,\"requestId\":\"s2\"}");
        wallet().answer("send_status", "{\"ok\":true,\"requestId\":\"s2\",\"state\":\"previewed\"}");
        b->prepareSend("{\"address\":\"5A\",\"amountXmr\":\"0.1\"}");
        QCOMPARE(b->sendRequestId(), QStringLiteral("s2"));
    }

    // One the person confirmed may have gone out: its outcome is unknown, as when the engine dies
    // mid-broadcast, until the person dismisses it.
    void aForgottenConfirmedSendIsUnknown() {
        start();
        previewed();
        wallet().answer("confirm_send", "");  // no reply: it may have broadcast
        b->confirmSend();
        wallet().answer("send_status", "{\"ok\":false,\"error\":\"unknown requestId\"}");
        QTRY_COMPARE_WITH_TIMEOUT(parse(b->sendStatusJson()).value("state").toString(), QStringLiteral("unknown"), 5000);
        QCOMPARE(parse(b->sendStatusJson()).value("error").toString(), QStringLiteral("unknown requestId"));
        QCOMPARE(b->sendRequestId(), QStringLiteral("s1"));
        QCOMPARE(b->sendError(), QString());
        b->dismissSend();
        QCOMPARE(b->sendRequestId(), QString());
    }

    // One that settled stays as it settled when a later read (an event) finds it forgotten: a failure
    // stays a failure, with its reason. It turned into unknown.
    void aSettledSendStaysSettledWhenForgotten() {
        start();
        previewed();
        wallet().answer("confirm_send", "{\"ok\":true,\"jobId\":\"b1\"}");
        b->confirmSend();
        wallet().answer("send_status", "{\"ok\":true,\"requestId\":\"s1\",\"state\":\"failed\",\"error\":\"not enough money\"}");
        QTRY_COMPARE_WITH_TIMEOUT(parse(b->sendStatusJson()).value("state").toString(), QStringLiteral("failed"), 5000);
        wallet().answer("send_status", "{\"ok\":false,\"error\":\"unknown requestId\"}");
        const int reads = wallet().count("send_status");
        wallet().sendStatusChanged(QStringLiteral("s1"), QStringLiteral("failed"));
        QTRY_VERIFY_WITH_TIMEOUT(wallet().count("send_status") > reads, 5000);
        QTest::qWait(100);
        QCOMPARE(parse(b->sendStatusJson()).value("state").toString(), QStringLiteral("failed"));
        QCOMPARE(parse(b->sendStatusJson()).value("error").toString(), QStringLiteral("not enough money"));
        QCOMPARE(b->sendRequestId(), QStringLiteral("s1"));
    }

    // Two opens that end alike (a mistyped password twice) each reach the view. With the same text,
    // the second set nothing a replica hears, and its sheet waited for good.
    void twoOpensThatFailAlikeEachSettle() {
        start();
        int n = 0;
        wallet().answers["open_wallet"] = [&n](const QVariantList &) { return QStringLiteral("{\"ok\":true,\"jobId\":\"b%1\"}").arg(++n); };
        wallet().answers["job_status"] = [](const QVariantList &a) {
            return QStringLiteral("{\"ok\":true,\"jobId\":\"%1\",\"state\":\"failed\",\"error\":\"invalid password\"}").arg(a.value(0).toString());
        };
        QSignalSpy settled(b, SIGNAL(lastJobJsonChanged(QString)));
        b->openWallet("w", "nope");
        QTRY_VERIFY_WITH_TIMEOUT(!b->busy(), 5000);
        b->openWallet("w", "nope again");
        QVERIFY(b->busy());
        QTRY_VERIFY_WITH_TIMEOUT(!b->busy(), 5000);
        QCOMPARE(settled.count(), 2);
        QCOMPARE(parse(b->lastJobJson()).value("state").toString(), QStringLiteral("failed"));
        QCOMPARE(parse(b->lastJobJson()).value("jobId").toString(), QStringLiteral("b2"));
    }

    // Job ids start over with phi_monero_wallet_backend, so two settles of b1 that end alike are told apart
    // by their number. By the id alone, the second set the same text, and its sheet waited for good.
    void eachSettleHasItsOwnNumber() {
        start();
        wallet().answer("open_wallet", "{\"ok\":true,\"jobId\":\"b1\"}");
        wallet().answer("job_status", "{\"ok\":true,\"jobId\":\"b1\",\"state\":\"failed\",\"error\":\"invalid password\"}");
        QSignalSpy settled(b, SIGNAL(lastJobJsonChanged(QString)));
        b->openWallet("w", "nope");
        QTRY_VERIFY_WITH_TIMEOUT(!b->busy(), 5000);
        const QJsonValue first = parse(b->lastJobJson()).value("n");
        b->openWallet("w", "nope");
        QVERIFY(b->busy());
        QTRY_VERIFY_WITH_TIMEOUT(!b->busy(), 5000);
        QCOMPARE(settled.count(), 2);
        QVERIFY(first.isDouble());
        QVERIFY(parse(b->lastJobJson()).value("n") != first);
    }

    // ---- reads: a call spins the event loop until it answers, so the same read can start inside it ----

    // A job replaced while its read was out: the reply about the first settled the second, under the
    // second's kind, and the second was never followed again.
    void aJobReplacedDuringItsReadDoesNotSettleTheNext() {
        start();
        wallet().answer("open_wallet", "{\"ok\":true,\"jobId\":\"b1\"}");
        wallet().answer("create_wallet", "{\"ok\":true,\"jobId\":\"b2\"}");
        bool replaced = false;
        wallet().answers["job_status"] = [this, &replaced](const QVariantList &a) {
            if (a.value(0).toString() == QLatin1String("b1")) {
                if (!replaced) { replaced = true; b->createWallet("v", "pw", ""); }
                return QStringLiteral("{\"ok\":true,\"jobId\":\"b1\",\"state\":\"failed\",\"error\":\"invalid password\"}");
            }
            return QStringLiteral("{\"ok\":true,\"jobId\":\"b2\",\"state\":\"running\"}");
        };
        QSignalSpy settled(b, SIGNAL(lastJobJsonChanged(QString)));
        b->openWallet("w", "pw");
        QTRY_VERIFY_WITH_TIMEOUT(replaced, 5000);
        QTest::qWait(100);
        QCOMPARE(settled.count(), 0);
        QCOMPARE(b->pendingJobId(), QStringLiteral("b2"));
        QVERIFY(b->busy());
        wallet().answer("job_status", "{\"ok\":true,\"jobId\":\"b2\",\"state\":\"done\"}");
        QTRY_VERIFY_WITH_TIMEOUT(!b->busy(), 5000);
        QCOMPARE(parse(b->lastJobJson()).value("jobId").toString(), QStringLiteral("b2"));
        QCOMPARE(parse(b->lastJobJson()).value("kind").toString(), QStringLiteral("create"));
    }

    // A send's status event while its read is out starts no second read inside it.
    void aSendIsReadOnceAtATime() {
        start();
        wallet().answer("prepare_send", "{\"ok\":true,\"requestId\":\"s1\"}");
        int out = 0, most = 0, more = 2;
        wallet().answers["send_status"] = [this, &out, &most, &more](const QVariantList &) {
            most = qMax(most, ++out);
            if (more > 0) { --more; wallet().sendStatusChanged(QStringLiteral("s1"), QStringLiteral("previewed")); spin(200); }
            --out;
            return QStringLiteral("{\"ok\":true,\"requestId\":\"s1\",\"state\":\"previewed\"}");
        };
        b->prepareSend("{\"address\":\"5A\",\"amountXmr\":\"0.1\"}");
        QTest::qWait(2000);
        QCOMPARE(most, 1);
        QCOMPARE(parse(b->sendStatusJson()).value("state").toString(), QStringLiteral("previewed"));
    }

    // A send dismissed while its status read was out stays off: the late reply put it back on screen.
    void aSendDismissedDuringItsReadStaysOff() {
        start();
        previewed();
        bool dismissed = false;
        wallet().answers["send_status"] = [this, &dismissed](const QVariantList &) {
            if (!dismissed) { dismissed = true; b->dismissSend(); }
            return QStringLiteral("{\"ok\":true,\"requestId\":\"s1\",\"state\":\"previewed\"}");
        };
        QTRY_VERIFY_WITH_TIMEOUT(dismissed, 5000);
        QTest::qWait(100);
        QCOMPARE(b->sendRequestId(), QString());
        QCOMPARE(b->sendStatusJson(), QStringLiteral("{}"));
    }

    // Sync events while the status read one started is out start no second read: during a long sync
    // each event stacked another read inside the last.
    void syncEventsReadOnceAtATime() {
        start();
        int out = 0, most = 0, more = 2;
        wallet().answers["wallet_status"] = [this, &out, &most, &more](const QVariantList &) {
            most = qMax(most, ++out);
            if (more > 0) { --more; wallet().syncProgress(QStringLiteral("{}")); spin(200); }
            --out;
            return kOpen;
        };
        wallet().syncProgress(QStringLiteral("{}"));
        QTest::qWait(1000);
        QCOMPARE(most, 1);
    }

    // The person switches network while a status read is out: its reply, for the network before,
    // came back last and put that network back on screen.
    void aStatusReadFromBeforeASwitchIsDropped() {
        int n = 0;
        wallet().answers["wallet_status"] = [this, &n](const QVariantList &) {
            if (++n == 1) {
                b->setActiveNetwork("mainnet");
                return QStringLiteral("{\"ok\":true,\"state\":\"no_wallet\",\"activeNetwork\":\"stagenet\"}");
            }
            return QStringLiteral("{\"ok\":true,\"state\":\"no_wallet\",\"activeNetwork\":\"mainnet\"}");
        };
        start();
        QCOMPARE(wallet().count("set_active_network"), 1);
        QCOMPARE(parse(b->statusJson()).value("activeNetwork").toString(), QStringLiteral("mainnet"));
    }

    // The person saves the node while its read is out: the older read's reply came back last, and the
    // sheet showed the node from before the save. Dropped too when the save's own read gets no reply.
    void aNodeReadFromBeforeASaveIsDropped_data() {
        QTest::addColumn<QString>("after");
        QTest::newRow("read again") << QStringLiteral("{\"ok\":true,\"host\":\"new\"}");
        QTest::newRow("no reply") << QString();
    }
    void aNodeReadFromBeforeASaveIsDropped() {
        QFETCH(QString, after);
        int n = 0;
        wallet().answers["node_config"] = [this, &n, after](const QVariantList &) {
            if (++n == 1) {
                b->saveNodeConfig("{\"host\":\"new\"}");
                return QStringLiteral("{\"ok\":true,\"host\":\"old\"}");
            }
            return after;
        };
        start();
        QCOMPARE(wallet().count("set_node_config"), 1);
        QVERIFY(parse(b->nodeConfigJson()).value("host").toString() != QLatin1String("old"));
    }

    // ---- answers to intents_module ----

    // An answer whose call failed (no reply in time) is sent again, and arrives.
    void anAnswerIsSentAgainWhenItsCallFailed() {
        start();
        intents().replies = {FakeIntents::Fail};
        QCOMPARE(b->deliver("d1", "monero.accounts.manage", "{}", "probe_backend"), QStringLiteral("{\"ok\":true}"));
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 2, 5000);
        for (const FakeIntents::Respond &r : intents().responds) {
            QCOMPARE(r.dispatch, QStringLiteral("d1"));
            QVERIFY(r.ok);
        }
        QVERIFY(logged("the answer to monero.accounts.manage d1 (ok) did not reach intents_module"));
        QTest::qWait(3000);
        QCOMPARE(intents().responds.size(), 2);
    }

    // A refusal is final: intents_module no longer waits for the delivery. It is logged, and not
    // sent again.
    void aRefusedAnswerIsNotSentAgain() {
        start();
        intents().replies = {FakeIntents::Refuse};
        b->deliver("d2", "monero.accounts.manage", "{}", "probe_backend");
        QTRY_VERIFY_WITH_TIMEOUT(logged("intents_module refused the answer to monero.accounts.manage d2 (ok)"), 5000);
        QTest::qWait(3000);
        QCOMPARE(intents().responds.size(), 1);
    }

    // Three tries in all, then it is given up, and the log says so.
    void anAnswerIsGivenUpAfterThreeTries() {
        start();
        intents().replies = {FakeIntents::Fail, FakeIntents::Fail, FakeIntents::Fail, FakeIntents::Fail};
        b->deliver("d3", "monero.accounts.manage", "{}", "probe_backend");
        QTRY_VERIFY_WITH_TIMEOUT(logged("gave up on the answer to monero.accounts.manage d3 (ok) after 3 tries"), 10000);
        QCOMPARE(intents().responds.size(), 3);
    }

    // An ask whose call got no reply may be held by intents_module, and its app may still open:
    // unknown, not unavailable, which the view words as the app not being installed.
    void anAskWithNoReplyIsUnknown() {
        start();
        intents().requestReplies = {FakeIntents::Fail};
        b->askNodeConfigure("stagenet");
        QTRY_COMPARE_WITH_TIMEOUT(parse(b->nodeAskJson()).value("state").toString(), QStringLiteral("unknown"), 5000);
        QVERIFY(!parse(b->nodeAskJson()).contains("error"));
        QCOMPARE(intents().requests, QStringList{"monero.node.configure"});
        // One intents_module refused is said as it was.
        b->askNodeConfigure("stagenet");
        QTRY_COMPARE_WITH_TIMEOUT(parse(b->nodeAskJson()).value("state").toString(), QStringLiteral("refused"), 5000);
        QCOMPARE(parse(b->nodeAskJson()).value("error").toString(), QStringLiteral("unavailable"));
    }

    // monero.wallet.review_send end to end: delivered, on the sheet until the person decides, sent
    // once however often Send is pressed, and answered with its txids though the first answer's
    // call fails.
    void aReviewedSendIsAnsweredWithItsTxids() {
        start();
        wallet().answer("send_status", "{\"ok\":true,\"requestId\":\"s7\",\"requester\":\"probe_backend\",\"state\":\"previewed\"}");
        QSignalSpy shown(b, SIGNAL(reviewRequested()));
        b->deliver("d7", "monero.wallet.review_send", "{\"requestId\":\"s7\"}", "probe_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->sendRequestId(), QStringLiteral("s7"), 5000);
        QCOMPARE(shown.count(), 1);
        QCOMPARE(parse(b->reviewJson()).value("requester").toString(), QStringLiteral("probe_backend"));
        QTest::qWait(1500);
        QVERIFY(intents().responds.isEmpty());
        intents().replies = {FakeIntents::Fail};
        wallet().answer("confirm_send", "{\"ok\":true,\"jobId\":\"b1\"}");
        b->confirmSend();
        b->confirmSend();
        QCOMPARE(wallet().count("confirm_send"), 1);
        wallet().answer("send_status", "{\"ok\":true,\"requestId\":\"s7\",\"requester\":\"probe_backend\",\"state\":\"sent\",\"txids\":\"t7\"}");
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 2, 8000);
        for (const FakeIntents::Respond &r : intents().responds) {
            QCOMPARE(r.dispatch, QStringLiteral("d7"));
            QVERIFY(r.ok);
            QCOMPARE(parse(r.dataJson).value("txids").toString(), QStringLiteral("t7"));
        }
        QCOMPARE(b->sendError(), QString());
    }

    void aSentSendDismissedDuringItsRefreshIsAnsweredSent() {
        dismissDuringTheReadsAfter("d60", "sent", "{\"ok\":true,\"requestId\":\"s7\",\"requester\":\"probe_backend\",\"state\":\"sent\",\"txids\":\"t7\"}");
        if (QTest::currentTestFailed()) return;
        QVERIFY(intents().responds.at(0).ok);
        QCOMPARE(parse(intents().responds.at(0).dataJson).value("txids").toString(), QStringLiteral("t7"));
    }
    void anUnknownSendDismissedDuringItsRefreshIsAnsweredFailed() {
        dismissDuringTheReadsAfter("d61", "unknown", "{\"ok\":true,\"requestId\":\"s7\",\"requester\":\"probe_backend\",\"state\":\"unknown\",\"error\":\"the daemon went away\"}");
        if (QTest::currentTestFailed()) return;
        QVERIFY(!intents().responds.at(0).ok);
        QCOMPARE(intents().responds.at(0).error, QStringLiteral("failed"));
    }
    // The same when phi_monero_wallet_backend forgot the confirmed send (sendForgotten): its outcome is unknown.
    void aForgottenSendDismissedDuringItsRefreshIsAnsweredFailed() {
        dismissDuringTheReadsAfter("d62", "unknown", "{\"ok\":false,\"error\":\"unknown requestId\"}");
        if (QTest::currentTestFailed()) return;
        QVERIFY(!intents().responds.at(0).ok);
        QCOMPARE(intents().responds.at(0).error, QStringLiteral("failed"));
    }

    // A second read of a send that went out, while the reads after it are out (an event, in the event
    // loop they spin), finds phi_monero_wallet_backend has forgotten it. That changes nothing: the send
    // stays sent, with its txids, and the review is answered with them. It was shown as unknown, and
    // answered failed.
    void aSentSendForgottenDuringItsRefreshStaysSent() {
        start();
        wallet().answer("send_status", "{\"ok\":true,\"requestId\":\"s7\",\"requester\":\"probe_backend\",\"state\":\"previewed\"}");
        b->deliver("d67", "monero.wallet.review_send", "{\"requestId\":\"s7\"}", "probe_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->sendRequestId(), QStringLiteral("s7"), 5000);
        wallet().answer("confirm_send", "{\"ok\":true,\"jobId\":\"b1\"}");
        b->confirmSend();
        bool forgot = false, forgottenRead = false;
        wallet().answers["balances"] = [this, &forgot, &forgottenRead](const QVariantList &) {
            if (!forgot && parse(b->sendStatusJson()).value("state").toString() == QLatin1String("sent")) {
                forgot = true;
                wallet().answers["send_status"] = [&forgottenRead](const QVariantList &) {
                    forgottenRead = true;
                    return QStringLiteral("{\"ok\":false,\"error\":\"unknown requestId\"}");
                };
                wallet().sendStatusChanged(QStringLiteral("s7"), QStringLiteral("sent"));
                spin(100);
            }
            return QStringLiteral("{\"ok\":true}");
        };
        wallet().answer("send_status", "{\"ok\":true,\"requestId\":\"s7\",\"requester\":\"probe_backend\",\"state\":\"sent\",\"txids\":\"t7\"}");
        QTRY_VERIFY_WITH_TIMEOUT(forgottenRead, 5000);
        QTest::qWait(200);
        QCOMPARE(parse(b->sendStatusJson()).value("state").toString(), QStringLiteral("sent"));
        QCOMPARE(parse(b->sendStatusJson()).value("txids").toString(), QStringLiteral("t7"));
        QCOMPARE(b->sendError(), QString());
        QCOMPARE(b->sendRequestId(), QStringLiteral("s7"));
        QCOMPARE(intents().responds.size(), 1);
        QCOMPARE(intents().responds.at(0).dispatch, QStringLiteral("d67"));
        QVERIFY(intents().responds.at(0).ok);
        QCOMPARE(parse(intents().responds.at(0).dataJson).value("txids").toString(), QStringLiteral("t7"));
    }

    // monero.wallet.unlock end to end: on screen, a second Open starts nothing, and the open
    // answers it.
    void anUnlockIsAnsweredByItsOpen() {
        wallet().answer("wallet_status", kClosed);
        start();
        b->deliver("d8", "monero.wallet.unlock", "{\"wallet\":\"w\"}", "probe_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->unlockWallet(), QStringLiteral("w"), 5000);
        wallet().answer("open_wallet", "{\"ok\":true,\"jobId\":\"b1\"}");
        wallet().answer("job_status", "{\"ok\":true,\"jobId\":\"b1\",\"state\":\"running\"}");
        b->openWallet("w", "pw");
        b->openWallet("w", "pw");
        QCOMPARE(wallet().count("open_wallet"), 1);
        wallet().answer("wallet_status", kOpen);
        wallet().answer("job_status", "{\"ok\":true,\"jobId\":\"b1\",\"state\":\"done\"}");
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QCOMPARE(intents().responds.at(0).dispatch, QStringLiteral("d8"));
        QVERIFY(intents().responds.at(0).ok);
    }

    // With another wallet open the unlock waits on screen, naming who asks: the person closes that
    // wallet there and opens the one asked for, or another, which answers failed.
    void anUnlockOverAnotherWalletWaitsForThePerson_data() {
        QTest::addColumn<QString>("opened");
        QTest::addColumn<bool>("ok");
        QTest::newRow("the one asked for") << "savings" << true;
        QTest::newRow("another") << "main" << false;
    }
    void anUnlockOverAnotherWalletWaitsForThePerson() {
        QFETCH(QString, opened);
        QFETCH(bool, ok);
        wallet().answer("wallet_status", kOpen);
        wallet().answer("list_wallets", kWallets);
        start();
        // One that is not there is refused: nobody closes a wallet for it.
        b->deliver("d69", "monero.wallet.unlock", "{\"wallet\":\"nowhere\"}", "probe_backend");
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QVERIFY(!intents().responds.at(0).ok);
        QCOMPARE(b->unlockWallet(), QString());
        intents().responds.clear();
        b->deliver("d70", "monero.wallet.unlock", "{\"wallet\":\"savings\"}", "probe_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->unlockWallet(), QStringLiteral("savings"), 5000);
        QCOMPARE(b->unlockRequester(), QStringLiteral("probe_backend"));
        wallet().answer("close_wallet", "{\"ok\":true,\"jobId\":\"c1\"}");
        wallet().answer("job_status", "{\"ok\":true,\"jobId\":\"c1\",\"state\":\"done\"}");
        b->closeWallet();
        wallet().answer("wallet_status", kClosed);
        QTRY_VERIFY_WITH_TIMEOUT(!b->busy(), 5000);
        QCOMPARE(b->unlockWallet(), QStringLiteral("savings"));
        QVERIFY(intents().responds.isEmpty());
        wallet().answer("open_wallet", "{\"ok\":true,\"jobId\":\"o1\"}");
        wallet().answer("job_status", "{\"ok\":true,\"jobId\":\"o1\",\"state\":\"done\"}");
        b->openWallet(opened, "pw");
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QCOMPARE(intents().responds.at(0).dispatch, QStringLiteral("d70"));
        QCOMPARE(intents().responds.at(0).ok, ok);
        QCOMPARE(b->unlockRequester(), QString());
    }

    // A mistyped password ends nothing: the unlock goes back on screen for the person to try again,
    // and the next open answers it. It used to answer failed while the sheet said to try again.
    void aMistypedPasswordKeepsTheUnlock() {
        wallet().answer("wallet_status", kClosed);
        start();
        QSignalSpy shown(b, SIGNAL(unlockRequested(QString,QString)));
        b->deliver("d24", "monero.wallet.unlock", "{\"wallet\":\"w\"}", "probe_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->unlockWallet(), QStringLiteral("w"), 5000);
        QCOMPARE(shown.count(), 1);
        int n = 0;
        wallet().answers["open_wallet"] = [&n](const QVariantList &) { return QStringLiteral("{\"ok\":true,\"jobId\":\"b%1\"}").arg(++n); };
        wallet().answers["job_status"] = [](const QVariantList &a) {
            return a.value(0).toString() == QLatin1String("b1")
                ? QStringLiteral("{\"ok\":true,\"jobId\":\"b1\",\"state\":\"failed\",\"error\":\"invalid password\"}")
                : QStringLiteral("{\"ok\":true,\"jobId\":\"b2\",\"state\":\"done\"}");
        };
        b->openWallet("w", "nope");
        QCOMPARE(b->unlockWallet(), QString());  // on the open while it runs
        QTRY_VERIFY_WITH_TIMEOUT(!b->busy(), 5000);
        QCOMPARE(parse(b->lastJobJson()).value("state").toString(), QStringLiteral("failed"));
        QCOMPARE(b->unlockWallet(), QStringLiteral("w"));
        QCOMPARE(b->unlockRequest(), QStringLiteral("d24"));
        QCOMPARE(shown.count(), 2);
        QCOMPARE(shown.at(1).at(1).toString(), QStringLiteral("d24"));
        QTest::qWait(500);
        QVERIFY(intents().responds.isEmpty());
        wallet().answer("wallet_status", kOpen);
        b->openWallet("w", "pw");
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QCOMPARE(intents().responds.at(0).dispatch, QStringLiteral("d24"));
        QVERIFY(intents().responds.at(0).ok);
    }

    // A job the person starts while the last one's settle refreshes (its reads spin the event loop)
    // takes nothing from it: the unlock the open was for is answered. The settle read the new
    // job's kind after the refresh, skipped the open's answers, and the requester waited.
    void aJobStartedDuringASettleLeavesItsUnlockAnswered() {
        wallet().answer("wallet_status", kClosed);
        start();
        b->deliver("d63", "monero.wallet.unlock", "{\"wallet\":\"w\"}", "probe_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->unlockWallet(), QStringLiteral("w"), 5000);
        wallet().answer("open_wallet", "{\"ok\":true,\"jobId\":\"b1\"}");
        wallet().answer("create_wallet", "{\"ok\":true,\"jobId\":\"b2\"}");
        wallet().answers["job_status"] = [](const QVariantList &a) {
            return a.value(0).toString() == QLatin1String("b1")
                ? QStringLiteral("{\"ok\":true,\"jobId\":\"b1\",\"state\":\"done\"}")
                : QStringLiteral("{\"ok\":true,\"jobId\":\"b2\",\"state\":\"running\"}");
        };
        bool armed = false, started = false;
        wallet().answers["list_wallets"] = [this, &armed, &started](const QVariantList &) {
            if (armed && !started && b->pendingJobId().isEmpty()) { started = true; b->createWallet("w2", "pw", ""); }
            return QStringLiteral("{\"ok\":true,\"wallets\":[]}");
        };
        b->openWallet("w", "pw");
        armed = true;
        wallet().answer("wallet_status", kOpen);
        QTRY_VERIFY_WITH_TIMEOUT(started, 5000);
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QCOMPARE(intents().responds.at(0).dispatch, QStringLiteral("d63"));
        QVERIFY(intents().responds.at(0).ok);
        QCOMPARE(parse(b->lastJobJson()).value("kind").toString(), QStringLiteral("open"));
        QCOMPARE(b->pendingJobId(), QStringLiteral("b2"));
        QVERIFY(b->busy());
    }

    // An open the person starts while the last job's settle refreshes keeps its wallet: an unlock for
    // that wallet waits on it, and it answers that unlock. The settle cleared the new open's wallet
    // after the refresh, and the unlock went on screen instead.
    void anOpenStartedDuringASettleKeepsItsWallet() {
        wallet().answer("wallet_status", kClosed);
        start();
        wallet().answer("create_wallet", "{\"ok\":true,\"jobId\":\"b1\"}");
        wallet().answer("open_wallet", "{\"ok\":true,\"jobId\":\"b2\"}");
        bool opened = false;
        wallet().answers["job_status"] = [&opened](const QVariantList &a) {
            if (a.value(0).toString() == QLatin1String("b1")) return QStringLiteral("{\"ok\":true,\"jobId\":\"b1\",\"state\":\"done\"}");
            return opened ? QStringLiteral("{\"ok\":true,\"jobId\":\"b2\",\"state\":\"done\"}")
                          : QStringLiteral("{\"ok\":true,\"jobId\":\"b2\",\"state\":\"running\"}");
        };
        bool armed = false, started = false;
        wallet().answers["list_wallets"] = [this, &armed, &started](const QVariantList &) {
            if (armed && !started && b->pendingJobId().isEmpty()) { started = true; b->openWallet("w3", "pw"); }
            return QStringLiteral("{\"ok\":true,\"wallets\":[]}");
        };
        b->createWallet("w1", "pw", "");
        armed = true;
        QTRY_VERIFY_WITH_TIMEOUT(started, 5000);
        QTRY_COMPARE_WITH_TIMEOUT(b->pendingJobId(), QStringLiteral("b2"), 5000);
        b->deliver("d64", "monero.wallet.unlock", "{\"wallet\":\"w3\"}", "probe_backend");
        QTest::qWait(300);
        QCOMPARE(b->unlockWallet(), QString());
        QVERIFY(intents().responds.isEmpty());
        wallet().answer("wallet_status", "{\"ok\":true,\"state\":\"ready\",\"wallet\":\"w3\",\"network\":\"stagenet\"}");
        opened = true;
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QCOMPARE(intents().responds.at(0).dispatch, QStringLiteral("d64"));
        QVERIFY(intents().responds.at(0).ok);
    }

    // A delivery that arrives while an earlier one is being taken (taking it reads the status, which
    // spins the event loop) is taken after it: the newer unlock is the one on screen, and the older
    // is answered cancelled, as when they arrive apart. The older took the screen back.
    void deliveriesAreTakenInTheOrderTheyArrived() {
        wallet().answer("wallet_status", kClosed);
        start();
        bool nested = false;
        wallet().answers["wallet_status"] = [this, &nested](const QVariantList &) {
            if (!nested) {
                nested = true;
                b->deliver("d66", "monero.wallet.unlock", "{\"wallet\":\"v\"}", "probe_backend");
                spin(50);
            }
            return kClosed;
        };
        b->deliver("d65", "monero.wallet.unlock", "{\"wallet\":\"w\"}", "probe_backend");
        QTRY_VERIFY_WITH_TIMEOUT(nested, 5000);
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QCOMPARE(intents().responds.at(0).dispatch, QStringLiteral("d65"));
        QCOMPARE(intents().responds.at(0).error, QStringLiteral("cancelled"));
        QCOMPARE(b->unlockRequest(), QStringLiteral("d66"));
        QCOMPARE(b->unlockWallet(), QStringLiteral("v"));
    }

    // One queued behind another runs from the event loop once that one has returned, not straight
    // after it: when the app quits, the event loop stops and the unload runs first, so what is left is
    // answered cancelled. Run straight after, it was taken, against replies the quit cut short.
    void aQueuedDeliveryWaitsForTheEventLoop() {
        wallet().answer("wallet_status", kClosed);
        start();
        int reads = 0;
        wallet().answers["wallet_status"] = [this, &reads](const QVariantList &) {
            if (++reads == 1) {
                // The app quits now: the unload runs as soon as the event loop is back.
                QTimer::singleShot(0, b, [this] { b->_logosCoreAboutToUnload_(); });
                b->deliver("d69", "monero.wallet.unlock", "{\"wallet\":\"v\"}", "probe_backend");
            }
            return kClosed;
        };
        QSignalSpy shown(b, SIGNAL(unlockRequested(QString,QString)));
        b->deliver("d68", "monero.wallet.unlock", "{\"wallet\":\"w\"}", "probe_backend");
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 2, 5000);
        QHash<QString, QString> got;
        for (const FakeIntents::Respond &r : intents().responds) got[r.dispatch] = r.ok ? QStringLiteral("ok") : r.error;
        QCOMPARE(got.value("d68"), QStringLiteral("cancelled"));
        QCOMPARE(got.value("d69"), QStringLiteral("cancelled"));
        QCOMPARE(reads, 1);
        QCOMPARE(shown.count(), 1);
    }

    // A send phi_monero_wallet_backend forgot leaves the Send tab to the next: a fill and a hand-over are
    // taken, not refused as busy.
    void aForgottenSendTakesHandOversAgain() {
        start();
        previewed();
        wallet().answer("send_status", "{\"ok\":false,\"error\":\"unknown requestId\"}");
        QTRY_COMPARE_WITH_TIMEOUT(b->sendRequestId(), QString(), 5000);
        b->deliver("d10", "monero.wallet.send", "{\"address\":\"5B\",\"amount\":\"0.2\"}", "probe_backend");
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QVERIFY(intents().responds.at(0).ok);
        wallet().answer("send_status", "{\"ok\":true,\"requestId\":\"s9\",\"requester\":\"probe_backend\",\"state\":\"previewed\"}");
        b->deliver("d11", "monero.wallet.review_send", "{\"requestId\":\"s9\"}", "probe_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->sendRequestId(), QStringLiteral("s9"), 5000);
        QCOMPARE(intents().responds.size(), 1);  // on the sheet, waiting for the person
    }

    // A hand-over forgotten before the person decided never went out: answered failed, why logged,
    // and the sheet gives the form back.
    void aForgottenHandOverIsAnsweredAndLeaves() {
        start();
        wallet().answer("send_status", "{\"ok\":true,\"requestId\":\"s7\",\"requester\":\"probe_backend\",\"state\":\"previewed\"}");
        b->deliver("d12", "monero.wallet.review_send", "{\"requestId\":\"s7\"}", "probe_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->sendRequestId(), QStringLiteral("s7"), 5000);
        wallet().answer("send_status", "{\"ok\":false,\"error\":\"unknown requestId\"}");
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QCOMPARE(intents().responds.at(0).dispatch, QStringLiteral("d12"));
        QVERIFY(!intents().responds.at(0).ok);
        QCOMPARE(intents().responds.at(0).error, QStringLiteral("failed"));
        QVERIFY(logged("answered failed: the wallet backend no longer knows this send"));
        QCOMPARE(b->sendRequestId(), QString());
        QCOMPARE(b->reviewJson(), QString());
    }

    // ---- unloading: every delivery answered ----

    // The unlock on screen is answered cancelled, as no open was sent for it, and the unload waits
    // for that answer. It used to wait unanswered in intents_module for its 10 minutes.
    void unloadingCancelsTheUnlockOnScreen() {
        wallet().answer("wallet_status", kClosed);
        start();
        bool finished = false;
        b->_logosCoreSetUnloadFinished_([&finished] { finished = true; });
        b->deliver("d20", "monero.wallet.unlock", "{\"wallet\":\"w\"}", "probe_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->unlockWallet(), QStringLiteral("w"), 5000);
        QCOMPARE(int(b->_logosCoreAboutToUnload_()), int(LogosShutdown::Asynchronous));
        QVERIFY(!finished);
        QTRY_VERIFY_WITH_TIMEOUT(finished, 5000);
        QCOMPARE(intents().responds.size(), 1);
        QCOMPARE(intents().responds.at(0).dispatch, QStringLiteral("d20"));
        QVERIFY(!intents().responds.at(0).ok);
        QCOMPARE(intents().responds.at(0).error, QStringLiteral("cancelled"));
        QCOMPARE(b->unlockWallet(), QString());
    }

    // One waiting on an open fails, never cancelled: nobody will hear how the open went.
    void unloadingFailsTheUnlockOnAnOpen() {
        wallet().answer("wallet_status", kClosed);
        start();
        bool finished = false;
        b->_logosCoreSetUnloadFinished_([&finished] { finished = true; });
        b->deliver("d21", "monero.wallet.unlock", "{\"wallet\":\"w\"}", "probe_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->unlockWallet(), QStringLiteral("w"), 5000);
        wallet().answer("open_wallet", "{\"ok\":true,\"jobId\":\"b1\"}");
        wallet().answer("job_status", "{\"ok\":true,\"jobId\":\"b1\",\"state\":\"running\"}");
        b->openWallet("w", "pw");
        QCOMPARE(int(b->_logosCoreAboutToUnload_()), int(LogosShutdown::Asynchronous));
        QTRY_VERIFY_WITH_TIMEOUT(finished, 5000);
        QCOMPARE(intents().responds.size(), 1);
        QCOMPARE(intents().responds.at(0).dispatch, QStringLiteral("d21"));
        QCOMPARE(intents().responds.at(0).error, QStringLiteral("failed"));
        // The open settling afterwards answers nothing again.
        wallet().answer("job_status", "{\"ok\":true,\"jobId\":\"b1\",\"state\":\"done\"}");
        QTest::qWait(1500);
        QCOMPARE(intents().responds.size(), 1);
    }

    // A hand-over the person hasn't confirmed is cancelled at phi_monero_wallet_backend, so it doesn't
    // hold its one send for the preview's 120 s, and answered cancelled.
    void unloadingCancelsAnUndecidedHandOver() {
        start();
        bool finished = false;
        b->_logosCoreSetUnloadFinished_([&finished] { finished = true; });
        wallet().answer("send_status", "{\"ok\":true,\"requestId\":\"s7\",\"requester\":\"probe_backend\",\"state\":\"previewed\"}");
        b->deliver("d22", "monero.wallet.review_send", "{\"requestId\":\"s7\"}", "probe_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->sendRequestId(), QStringLiteral("s7"), 5000);
        wallet().answer("cancel_send", "{\"ok\":true,\"requestId\":\"s7\"}");
        QCOMPARE(int(b->_logosCoreAboutToUnload_()), int(LogosShutdown::Asynchronous));
        QTRY_VERIFY_WITH_TIMEOUT(finished, 5000);
        QCOMPARE(wallet().count("cancel_send"), 1);
        QCOMPARE(intents().responds.size(), 1);
        QCOMPARE(intents().responds.at(0).dispatch, QStringLiteral("d22"));
        QCOMPARE(intents().responds.at(0).error, QStringLiteral("cancelled"));
    }

    // One the person confirmed is answered as its status reads as the app closes: failed while it may
    // still go out, and left to finish; with its txids once it went.
    void unloadingAConfirmedHandOverFails() {
        start();
        bool finished = false;
        b->_logosCoreSetUnloadFinished_([&finished] { finished = true; });
        wallet().answer("send_status", "{\"ok\":true,\"requestId\":\"s7\",\"requester\":\"probe_backend\",\"state\":\"previewed\"}");
        b->deliver("d23", "monero.wallet.review_send", "{\"requestId\":\"s7\"}", "probe_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->sendRequestId(), QStringLiteral("s7"), 5000);
        wallet().answer("confirm_send", "{\"ok\":true,\"jobId\":\"b1\"}");
        b->confirmSend();
        wallet().answer("send_status", "{\"ok\":true,\"requestId\":\"s7\",\"requester\":\"probe_backend\",\"state\":\"committing\"}");
        QCOMPARE(int(b->_logosCoreAboutToUnload_()), int(LogosShutdown::Asynchronous));
        QTRY_VERIFY_WITH_TIMEOUT(finished, 5000);
        QCOMPARE(wallet().count("cancel_send"), 0);
        QCOMPARE(intents().responds.size(), 1);
        QCOMPARE(intents().responds.at(0).error, QStringLiteral("failed"));
    }
    void unloadingAConfirmedHandOverThatWentIsOk() {
        start();
        bool finished = false;
        b->_logosCoreSetUnloadFinished_([&finished] { finished = true; });
        wallet().answer("send_status", "{\"ok\":true,\"requestId\":\"s7\",\"requester\":\"probe_backend\",\"state\":\"previewed\"}");
        b->deliver("d27", "monero.wallet.review_send", "{\"requestId\":\"s7\"}", "probe_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->sendRequestId(), QStringLiteral("s7"), 5000);
        wallet().answer("confirm_send", "{\"ok\":true,\"jobId\":\"b1\"}");
        b->confirmSend();
        // Sent between two polls: the poll hasn't seen it.
        wallet().answer("send_status", "{\"ok\":true,\"requestId\":\"s7\",\"requester\":\"probe_backend\",\"state\":\"sent\",\"txids\":\"t7\"}");
        QCOMPARE(int(b->_logosCoreAboutToUnload_()), int(LogosShutdown::Asynchronous));
        QTRY_VERIFY_WITH_TIMEOUT(finished, 5000);
        QCOMPARE(intents().responds.size(), 1);
        QVERIFY(intents().responds.at(0).ok);
        QCOMPARE(parse(intents().responds.at(0).dataJson).value("txids").toString(), QStringLiteral("t7"));
    }

    // The person's own send still to be decided is cancelled too: nobody can confirm it any more.
    void unloadingCancelsTheOwnUndecidedSend() {
        start();
        bool finished = false;
        b->_logosCoreSetUnloadFinished_([&finished] { finished = true; });
        previewed();
        QCOMPARE(int(b->_logosCoreAboutToUnload_()), int(LogosShutdown::Asynchronous));
        QTRY_VERIFY_WITH_TIMEOUT(finished, 5000);
        QCOMPARE(wallet().count("cancel_send"), 1);
        QVERIFY(intents().responds.isEmpty());
    }

    // An answer whose call fails doesn't hold the unload: one try each, then done.
    void unloadingIsBounded() {
        wallet().answer("wallet_status", kClosed);
        start();
        bool finished = false;
        b->_logosCoreSetUnloadFinished_([&finished] { finished = true; });
        b->deliver("d25", "monero.wallet.unlock", "{\"wallet\":\"w\"}", "probe_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->unlockWallet(), QStringLiteral("w"), 5000);
        intents().replies = {FakeIntents::Fail, FakeIntents::Fail, FakeIntents::Fail};
        QCOMPARE(int(b->_logosCoreAboutToUnload_()), int(LogosShutdown::Asynchronous));
        QTRY_VERIFY_WITH_TIMEOUT(finished, 5000);
        QCOMPARE(intents().responds.size(), 1);
    }

    // One taken just before, not yet acted on, is answered cancelled, and the unload waits for it.
    void aDeliveryTakenJustBeforeIsAnsweredFirst() {
        wallet().answer("wallet_status", kClosed);
        start();
        bool finished = false;
        b->_logosCoreSetUnloadFinished_([&finished] { finished = true; });
        QCOMPARE(b->deliver("d28", "monero.wallet.unlock", "{\"wallet\":\"w\"}", "probe_backend"), QStringLiteral("{\"ok\":true}"));
        QCOMPARE(int(b->_logosCoreAboutToUnload_()), int(LogosShutdown::Asynchronous));
        QVERIFY(!finished);
        QTRY_VERIFY_WITH_TIMEOUT(finished, 5000);
        QCOMPARE(intents().responds.size(), 1);
        QCOMPARE(intents().responds.at(0).dispatch, QStringLiteral("d28"));
        QCOMPARE(intents().responds.at(0).error, QStringLiteral("cancelled"));
        QCOMPARE(b->unlockWallet(), QString());
    }

    // An open the backend lost answers the unlock waiting on it: failed, as nobody knows whether it
    // opened.
    void anUnlockOnALostOpenIsAnswered() {
        wallet().answer("wallet_status", kClosed);
        start();
        b->deliver("d9", "monero.wallet.unlock", "{\"wallet\":\"w\"}", "probe_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->unlockWallet(), QStringLiteral("w"), 5000);
        wallet().answer("open_wallet", "{\"ok\":true,\"jobId\":\"b1\"}");
        wallet().answer("job_status", "{\"ok\":false,\"error\":\"unknown jobId\"}");
        b->openWallet("w", "pw");
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QCOMPARE(intents().responds.at(0).dispatch, QStringLiteral("d9"));
        QVERIFY(!intents().responds.at(0).ok);
        QCOMPARE(intents().responds.at(0).error, QStringLiteral("failed"));
        QVERIFY(!b->busy());
    }

    // ---- unloading waits for every delivery it took, through its answer ----

    // The answer to a delivery is in flight when the unload begins: the unload waits for its reply.
    // It returned Synchronous, and the host could tear the backend down before the answer went out.
    void unloadWaitsForAnAnswerInFlight() {
        start();
        bool finished = false;
        b->_logosCoreSetUnloadFinished_([&finished] { finished = true; });
        intents().holdReplies = true;
        b->deliver("d30", "monero.accounts.manage", "{}", "probe_backend");
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QCOMPARE(int(b->_logosCoreAboutToUnload_()), int(LogosShutdown::Asynchronous));
        QTest::qWait(200);
        QVERIFY(!finished);
        intents().releaseReplies();
        QTRY_VERIFY_WITH_TIMEOUT(finished, 5000);
        QCOMPARE(intents().responds.size(), 1);
        QVERIFY(intents().responds.at(0).ok);
    }

    // Taken by deliver(), its queued step not yet run: answered cancelled, and the unload waits for
    // that answer's reply.
    void unloadRightAfterADeliveryWaitsForItsAnswer() {
        start();
        bool finished = false;
        b->_logosCoreSetUnloadFinished_([&finished] { finished = true; });
        intents().holdReplies = true;
        QCOMPARE(b->deliver("d31", "monero.accounts.manage", "{}", "probe_backend"), QStringLiteral("{\"ok\":true}"));
        QCOMPARE(int(b->_logosCoreAboutToUnload_()), int(LogosShutdown::Asynchronous));
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QCOMPARE(intents().responds.at(0).error, QStringLiteral("cancelled"));
        QTest::qWait(200);
        QVERIFY(!finished);
        intents().releaseReplies();
        QTRY_VERIFY_WITH_TIMEOUT(finished, 5000);
    }

    // A delivery while an unload waits is taken and answered cancelled, and the unload waits for it
    // too. It was refused ({"ok":false}), which intents_module doesn't end a request on: the requester
    // waited for intents_module's backstop and heard timeout.
    void aDeliveryDuringAnUnloadIsAnsweredCancelled() {
        start();
        bool finished = false;
        b->_logosCoreSetUnloadFinished_([&finished] { finished = true; });
        intents().holdReplies = true;
        b->deliver("d32", "monero.accounts.manage", "{}", "probe_backend");
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QCOMPARE(int(b->_logosCoreAboutToUnload_()), int(LogosShutdown::Asynchronous));
        QCOMPARE(b->deliver("d33", "monero.wallet.unlock", "{\"wallet\":\"w\"}", "probe_backend"), QStringLiteral("{\"ok\":true}"));
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 2, 5000);
        QCOMPARE(intents().responds.at(1).dispatch, QStringLiteral("d33"));
        QCOMPARE(intents().responds.at(1).error, QStringLiteral("cancelled"));
        QCOMPARE(b->unlockWallet(), QString());
        QCOMPARE(wallet().count("open_wallet"), 0);
        intents().releaseReplies();
        QTRY_VERIFY_WITH_TIMEOUT(finished, 5000);
    }

    void anUnloadDuringTheStatusReadStartsNoHealthRead() { unloadDuringTheFirstCall("wallet_status", "node_health"); }
    void anUnloadDuringTheNetworksReadStartsNoWalletsRead() { unloadDuringTheFirstCall("list_networks", "list_wallets"); }

    // Several held at once: an unlock on screen, a hand-over on the sheet, an answer in flight and one
    // not yet taken. Each is answered, and the unload is done only once every answer's call answered.
    void severalDeliveriesAtUnloadAreAllAnswered() {
        wallet().answer("wallet_status", kClosed);
        start();
        bool finished = false;
        b->_logosCoreSetUnloadFinished_([&finished] { finished = true; });
        b->deliver("d40", "monero.wallet.unlock", "{\"wallet\":\"w\"}", "probe_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->unlockWallet(), QStringLiteral("w"), 5000);
        wallet().answer("wallet_status", kOpen);
        wallet().answer("send_status", "{\"ok\":true,\"requestId\":\"s7\",\"requester\":\"probe_backend\",\"state\":\"previewed\"}");
        b->deliver("d41", "monero.wallet.review_send", "{\"requestId\":\"s7\"}", "probe_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->sendRequestId(), QStringLiteral("s7"), 5000);
        intents().holdReplies = true;
        b->deliver("d42", "monero.accounts.manage", "{}", "probe_backend");
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        b->deliver("d43", "monero.wallet.send", "{\"address\":\"5B\",\"amount\":\"0.2\"}", "probe_backend");
        wallet().answer("cancel_send", "{\"ok\":true,\"requestId\":\"s7\"}");
        QCOMPARE(int(b->_logosCoreAboutToUnload_()), int(LogosShutdown::Asynchronous));
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 4, 5000);
        QHash<QString, QString> got;
        for (const FakeIntents::Respond &r : intents().responds) got[r.dispatch] = r.ok ? QStringLiteral("ok") : r.error;
        QCOMPARE(got.value("d40"), QStringLiteral("cancelled"));
        QCOMPARE(got.value("d41"), QStringLiteral("cancelled"));
        QCOMPARE(got.value("d42"), QStringLiteral("ok"));
        QCOMPARE(got.value("d43"), QStringLiteral("cancelled"));
        // The unload's own answers come back; the one sent before it is still out.
        const auto first = intents().heldReplies.takeFirst();
        intents().releaseReplies();
        QTest::qWait(200);
        QVERIFY(!finished);
        first();
        QTRY_VERIFY_WITH_TIMEOUT(finished, 5000);
    }

    // An answer waiting to be sent again when the unload begins goes out once more, within the
    // unload's time, and is then given up: the unload waited for it, and is bounded.
    void anAnswersRetryDuringAnUnloadIsItsLast() {
        start();
        bool finished = false;
        b->_logosCoreSetUnloadFinished_([&finished] { finished = true; });
        intents().replies = {FakeIntents::Fail, FakeIntents::Fail, FakeIntents::Fail};
        b->deliver("d44", "monero.accounts.manage", "{}", "probe_backend");
        QTRY_VERIFY_WITH_TIMEOUT(logged("the answer to monero.accounts.manage d44 (ok) did not reach intents_module"), 5000);
        QCOMPARE(int(b->_logosCoreAboutToUnload_()), int(LogosShutdown::Asynchronous));
        QTRY_VERIFY_WITH_TIMEOUT(finished, 6000);
        QCOMPARE(intents().responds.size(), 2);
        QVERIFY(logged("gave up on the answer to monero.accounts.manage d44 (ok) after 2 tries"));
    }

    // ---- nothing new once unloading ----

    // A job's read out when the unload begins: its reply settles nothing and reads nothing more.
    void aJobReadOutAtUnloadStartsNothing() {
        start();
        wallet().answer("open_wallet", "{\"ok\":true,\"jobId\":\"b1\"}");
        int at = -1;
        wallet().answers["job_status"] = [this, &at](const QVariantList &) {
            if (at < 0) { b->_logosCoreAboutToUnload_(); at = wallet().calls.size(); }
            return QStringLiteral("{\"ok\":true,\"jobId\":\"b1\",\"state\":\"done\"}");
        };
        QSignalSpy settled(b, SIGNAL(lastJobJsonChanged(QString)));
        b->openWallet("w", "pw");
        QTRY_VERIFY_WITH_TIMEOUT(at >= 0, 5000);
        QTest::qWait(500);
        QCOMPARE(wallet().calls.size(), at);
        QCOMPARE(settled.count(), 0);
    }

    // Once unloading, neither the polls, nor events, nor the view start a call: the read poll ran on
    // through the unload, and a press reached phi_monero_wallet_backend.
    void nothingStartsDuringAnUnload() {
        start();
        intents().holdReplies = true;
        b->deliver("d45", "monero.accounts.manage", "{}", "probe_backend");
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        b->_logosCoreAboutToUnload_();
        const int at = wallet().calls.size();
        wallet().walletStateChanged(QStringLiteral("{}"));
        wallet().syncProgress(QStringLiteral("{}"));
        wallet().balanceChanged(QStringLiteral("{}"));
        b->openWallet("w", "pw");
        b->setActiveNetwork("mainnet");
        b->prepareSend("{\"address\":\"5A\",\"amountXmr\":\"0.1\"}");
        b->saveNodeConfig("{}");
        b->clearAndRefresh();
        b->askNodeConfigure("stagenet");
        QTest::qWait(3500);  // past the read poll's 3 s
        QCOMPARE(wallet().calls.size(), at);
        QVERIFY(intents().requests.isEmpty());
        QVERIFY(logged("open not started: the app is closing"));
    }

    // A send prepared while the unload began is cancelled, so it doesn't hold phi_monero_wallet_backend's
    // one send for its preview's 120 s, and the unload waits for that cancel.
    void aSendPreparedAsTheAppClosesIsCancelled() {
        start();
        bool finished = false;
        b->_logosCoreSetUnloadFinished_([&finished] { finished = true; });
        LogosShutdown how = LogosShutdown::Synchronous;
        wallet().answers["prepare_send"] = [this, &how](const QVariantList &) {
            how = b->_logosCoreAboutToUnload_();
            return QStringLiteral("{\"ok\":true,\"requestId\":\"s5\"}");
        };
        b->prepareSend("{\"address\":\"5A\",\"amountXmr\":\"0.1\"}");
        QCOMPARE(int(how), int(LogosShutdown::Asynchronous));
        QTRY_VERIFY_WITH_TIMEOUT(finished, 5000);
        QCOMPARE(wallet().count("cancel_send"), 1);
        QCOMPARE(wallet().calls.last().args.value(0).toString(), QStringLiteral("s5"));
        QCOMPARE(b->sendRequestId(), QString());
        QCOMPARE(wallet().count("send_status"), 0);
    }

    // Once the unload is done, the host may tear the backend down before anything queued runs: a
    // delivery then is refused, nothing is answered, and unloadFinished() isn't called again. It was
    // taken, held and queued, its answer never to go out.
    void aDeliveryAfterTheUnloadFinishedIsRefused() {
        start();
        int finished = 0;
        b->_logosCoreSetUnloadFinished_([&finished] { ++finished; });
        intents().holdReplies = true;
        b->deliver("d50", "monero.accounts.manage", "{}", "probe_backend");
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QCOMPARE(int(b->_logosCoreAboutToUnload_()), int(LogosShutdown::Asynchronous));
        intents().releaseReplies();
        QTRY_COMPARE_WITH_TIMEOUT(finished, 1, 5000);
        QCOMPARE(b->deliver("d51", "monero.wallet.unlock", "{\"wallet\":\"w\"}", "probe_backend"), QStringLiteral("{\"ok\":false}"));
        QTest::qWait(300);
        QCOMPARE(intents().responds.size(), 1);
        QCOMPARE(finished, 1);
        QVERIFY(logged("refused monero.wallet.unlock for probe_backend as the app has closed"));
    }

    // The same after a Synchronous unload, which is done when it returns.
    void aDeliveryAfterASynchronousUnloadIsRefused() {
        start();
        int finished = 0;
        b->_logosCoreSetUnloadFinished_([&finished] { ++finished; });
        QCOMPARE(int(b->_logosCoreAboutToUnload_()), int(LogosShutdown::Synchronous));
        QCOMPARE(b->deliver("d52", "monero.accounts.manage", "{}", "probe_backend"), QStringLiteral("{\"ok\":false}"));
        QTest::qWait(300);
        QVERIFY(intents().responds.isEmpty());
        QVERIFY(finished <= 1);
        QVERIFY(logged("refused monero.accounts.manage for probe_backend as the app has closed"));
    }

    // ---- monero.wallet.review_send with exactAmount ----

    // Already previewed as one transaction paying exactly what was asked: on the sheet, saying so.
    void anExactReviewThatIsExactIsShown() {
        start();
        wallet().answer("send_status", "{\"ok\":true,\"requestId\":\"s7\",\"requester\":\"probe_backend\",\"state\":\"previewed\","
                                       "\"preview\":{\"amount\":\"250000000000\",\"amountXmr\":\"0.250000000000\",\"txCount\":1}}");
        b->deliver("d70", "monero.wallet.review_send", "{\"requestId\":\"s7\",\"exactAmount\":\"0.25\"}", "probe_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->sendRequestId(), QStringLiteral("s7"), 5000);
        QCOMPARE(parse(b->reviewJson()).value("exactAmount").toString(), QStringLiteral("0.25"));
        QTest::qWait(1000);
        QVERIFY(intents().responds.isEmpty());
        QCOMPARE(wallet().count("cancel_send"), 0);
    }

    // Already previewed as two transactions: never on the sheet, cancelled, and the review failed.
    void anExactReviewSplitInTwoIsRefusedAndCancelled() {
        start();
        wallet().answer("send_status", "{\"ok\":true,\"requestId\":\"s7\",\"requester\":\"probe_backend\",\"state\":\"previewed\","
                                       "\"preview\":{\"amount\":\"250000000000\",\"amountXmr\":\"0.250000000000\",\"txCount\":2}}");
        b->deliver("d71", "monero.wallet.review_send", "{\"requestId\":\"s7\",\"exactAmount\":\"0.25\"}", "probe_backend");
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QCOMPARE(intents().responds.at(0).error, QStringLiteral("failed"));
        QCOMPARE(b->sendRequestId(), QString());
        QCOMPARE(wallet().count("cancel_send"), 1);
        QVERIFY(logged("it needs 2 transactions, and one paying exactly 0.25 XMR was asked for"));
    }

    // Previewed for another amount than the one asked: refused alike.
    void anExactReviewForAnotherAmountIsRefused() {
        start();
        wallet().answer("send_status", "{\"ok\":true,\"requestId\":\"s7\",\"requester\":\"probe_backend\",\"state\":\"previewed\","
                                       "\"preview\":{\"amount\":\"249990000000\",\"amountXmr\":\"0.249990000000\",\"txCount\":1}}");
        b->deliver("d72", "monero.wallet.review_send", "{\"requestId\":\"s7\",\"exactAmount\":\"0.25\"}", "probe_backend");
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QCOMPARE(intents().responds.at(0).error, QStringLiteral("failed"));
        QCOMPARE(wallet().count("cancel_send"), 1);
        QVERIFY(logged("it pays 0.249990000000 XMR, not exactly the 0.25 XMR asked for"));
    }

    // Still preparing when handed over, then previewed split: taken off the sheet before the person
    // could see its Send, with a line saying why, cancelled, and the review failed.
    void anExactReviewThatSplitsWhilePreparingLeavesTheSheet() {
        start();
        wallet().answer("send_status", "{\"ok\":true,\"requestId\":\"s7\",\"requester\":\"probe_backend\",\"state\":\"preparing\"}");
        b->deliver("d73", "monero.wallet.review_send", "{\"requestId\":\"s7\",\"exactAmount\":\"1\"}", "probe_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->sendRequestId(), QStringLiteral("s7"), 5000);
        QStringList seen;
        QObject::connect(b, &MoneroWalletUiSimpleSource::sendStatusJsonChanged, b, [this, &seen] {
            seen << parse(b->sendStatusJson()).value("state").toString();
        });
        wallet().answer("send_status", "{\"ok\":true,\"requestId\":\"s7\",\"requester\":\"probe_backend\",\"state\":\"previewed\","
                                       "\"preview\":{\"amount\":\"1000000000000\",\"amountXmr\":\"1.000000000000\",\"txCount\":3}}");
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QCOMPARE(intents().responds.at(0).dispatch, QStringLiteral("d73"));
        QCOMPARE(intents().responds.at(0).error, QStringLiteral("failed"));
        QVERIFY(!seen.contains(QStringLiteral("previewed")));
        QCOMPARE(b->sendRequestId(), QString());
        QCOMPARE(b->reviewJson(), QString());
        QCOMPARE(wallet().count("cancel_send"), 1);
        QVERIFY(b->sendError().contains(QStringLiteral("it needs 3 transactions")));
    }

    // An exact review sent and answered as any other, with its one txid.
    void anExactReviewIsAnsweredWithItsTxid() {
        start();
        wallet().answer("send_status", "{\"ok\":true,\"requestId\":\"s7\",\"requester\":\"probe_backend\",\"state\":\"previewed\","
                                       "\"preview\":{\"amount\":\"120000000000\",\"amountXmr\":\"0.120000000000\",\"txCount\":1}}");
        b->deliver("d74", "monero.wallet.review_send", "{\"requestId\":\"s7\",\"exactAmount\":\"0.12\"}", "probe_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->sendRequestId(), QStringLiteral("s7"), 5000);
        wallet().answer("confirm_send", "{\"ok\":true,\"jobId\":\"b1\"}");
        b->confirmSend();
        wallet().answer("send_status", "{\"ok\":true,\"requestId\":\"s7\",\"requester\":\"probe_backend\",\"state\":\"sent\",\"txids\":\"t7\","
                                       "\"preview\":{\"amount\":\"120000000000\",\"txCount\":1}}");
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QVERIFY(intents().responds.at(0).ok);
        QCOMPARE(parse(intents().responds.at(0).dataJson).value("txids").toString(), QStringLiteral("t7"));
        QCOMPARE(wallet().count("cancel_send"), 0);
    }

    void anExactAmountThatIsNoAmountIsABadRequest() {
        start();
        for (const char *p : {"{\"requestId\":\"s7\",\"exactAmount\":\"0\"}", "{\"requestId\":\"s7\",\"exactAmount\":\"0.0000000000001\"}",
                              "{\"requestId\":\"s7\",\"exactAmount\":0.25}", "{\"requestId\":\"s7\",\"exactAmount\":\"1,5\"}"})
            b->deliver(QStringLiteral("d75-%1").arg(intents().responds.size()), "monero.wallet.review_send", p, "probe_backend");
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 4, 5000);
        for (const FakeIntents::Respond &r : intents().responds) QCOMPARE(r.error, QStringLiteral("bad_request"));
        QCOMPARE(wallet().count("send_status"), 0);
    }

    // ---- monero.wallet.receive_address ----

    // Held on screen until the person picks; a new address is made then, with the label asked for,
    // and handed over with where it came from.
    void aReceiveAddressSharesANewAddress() {
        start();
        QSignalSpy shown(b, SIGNAL(shareRequested(QString)));
        b->deliver("d80", "monero.wallet.receive_address", "{\"label\":\"zXMR redemption 4\",\"fresh\":true}", "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(shown.count(), 1, 5000);
        const QJsonObject share = parse(b->shareJson());
        QCOMPARE(share.value("request").toString(), QStringLiteral("d80"));
        QCOMPARE(share.value("kind").toString(), QStringLiteral("address"));
        QCOMPARE(share.value("requester").toString(), QStringLiteral("zxmr_backend"));
        QCOMPARE(share.value("label").toString(), QStringLiteral("zXMR redemption 4"));
        QCOMPARE(share.value("fresh").toBool(), true);
        QTest::qWait(500);
        QVERIFY(intents().responds.isEmpty());
        QCOMPARE(wallet().count("create_subaddress"), 0);
        QCOMPARE(b->shareAddress("d80", 0), QStringLiteral("a new address was asked for"));
        wallet().answer("create_subaddress", "{\"ok\":true,\"index\":5,\"address\":\"8NEW\"}");
        QCOMPARE(b->shareAddress("d80", -1), QString());
        QCOMPARE(wallet().count("create_subaddress"), 1);
        QCOMPARE(wallet().calls.at(wallet().calls.size() - 2).method, QStringLiteral("create_subaddress"));
        QCOMPARE(b->shareJson(), QString());
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        const FakeIntents::Respond r = intents().responds.at(0);
        QCOMPARE(r.dispatch, QStringLiteral("d80"));
        QVERIFY(r.ok);
        QCOMPARE(parse(r.dataJson), (QJsonObject{{"address", "8NEW"}, {"wallet", "w"}, {"network", "stagenet"},
                                                {"accountIndex", 0}, {"addressIndex", 5}, {"label", "zXMR redemption 4"}}));
        QCOMPARE(b->shareAddress("d80", -1), QStringLiteral("this request is no longer waiting"));
        QCOMPARE(wallet().count("create_subaddress"), 1);
    }

    // Not asked fresh: one of the wallet's own addresses, the primary one included.
    void aReceiveAddressSharesAnAddressPicked() {
        start();
        wallet().answer("receive_info", "{\"ok\":true,\"address\":\"4PRIMARY\",\"subaddresses\":[{\"index\":0,\"address\":\"4PRIMARY\"},"
                                        "{\"index\":2,\"address\":\"8TWO\",\"label\":\"rent\"}]}");
        b->deliver("d81", "monero.wallet.receive_address", "{}", "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->shareJson().isEmpty(), false, 5000);
        QCOMPARE(b->shareAddress("d81", 7), QStringLiteral("this wallet has no such address"));
        QCOMPARE(b->shareAddress("d81", 2), QString());
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        const QJsonObject a = parse(intents().responds.at(0).dataJson);
        QCOMPARE(a.value("address").toString(), QStringLiteral("8TWO"));
        QCOMPARE(a.value("addressIndex").toInt(), 2);
        QCOMPARE(a.value("label").toString(), QStringLiteral("rent"));
        QCOMPARE(wallet().count("create_subaddress"), 0);
    }

    // Asked for the primary address: only the main one (index 0) is handed over, never a new one or another.
    void aReceiveAddressAskedForThePrimaryHandsOverTheMainAddressOnly() {
        start();
        wallet().answer("receive_info", "{\"ok\":true,\"address\":\"4PRIMARY\",\"subaddresses\":[{\"index\":0,\"address\":\"4PRIMARY\"},"
                                        "{\"index\":2,\"address\":\"8TWO\",\"label\":\"rent\"}]}");
        b->deliver("d83", "monero.wallet.receive_address", "{\"label\":\"zXMR reserve\",\"primary\":true}", "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->shareJson().isEmpty(), false, 5000);
        const QJsonObject share = parse(b->shareJson());
        QCOMPARE(share.value("primary").toBool(), true);
        QCOMPARE(share.value("fresh").toBool(), false);
        QCOMPARE(b->shareAddress("d83", 2), QStringLiteral("the main address was asked for"));
        QCOMPARE(b->shareAddress("d83", -1), QStringLiteral("the main address was asked for"));
        QCOMPARE(wallet().count("create_subaddress"), 0);
        QVERIFY(intents().responds.isEmpty());
        QCOMPARE(b->shareAddress("d83", 0), QString());
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        const QJsonObject a = parse(intents().responds.at(0).dataJson);
        QCOMPARE(a.value("address").toString(), QStringLiteral("4PRIMARY"));
        QCOMPARE(a.value("addressIndex").toInt(), 0);
        QCOMPARE(a.value("accountIndex").toInt(), 0);
        QCOMPARE(wallet().count("create_subaddress"), 0);
    }

    // Named for a wallet that isn't the one open, or with none open: nothing is handed over, and it waits.
    void aReceiveAddressWaitsForItsWallet() {
        start();
        b->deliver("d82", "monero.wallet.receive_address", "{\"wallet\":\"savings\"}", "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(parse(b->shareJson()).value("wallet").toString(), QStringLiteral("savings"), 5000);
        QCOMPARE(b->shareAddress("d82", -1), QStringLiteral("another wallet is open"));
        wallet().answer("wallet_status", kClosed);
        QCOMPARE(b->shareAddress("d82", -1), QStringLiteral("no wallet is open"));
        wallet().answer("wallet_status", "{\"ok\":true,\"state\":\"ready\",\"wallet\":\"savings\",\"network\":\"mainnet\"}");
        wallet().answer("create_subaddress", "{\"ok\":true,\"index\":1,\"address\":\"8S\"}");
        QCOMPARE(b->shareAddress("d82", -1), QString());
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        const QJsonObject a = parse(intents().responds.at(0).dataJson);
        QCOMPARE(a.value("wallet").toString(), QStringLiteral("savings"));
        QCOMPARE(a.value("network").toString(), QStringLiteral("mainnet"));
    }

    // A new address the engine couldn't make leaves the request waiting, to try again or decline.
    void aNewAddressThatFailsLeavesTheRequestWaiting() {
        start();
        b->deliver("d83", "monero.wallet.receive_address", "{}", "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->shareJson().isEmpty(), false, 5000);
        wallet().answer("create_subaddress", "{\"ok\":false,\"error\":\"the wallet is busy (building a transaction); try again\"}");
        QCOMPARE(b->shareAddress("d83", -1), QStringLiteral("the wallet is busy (building a transaction); try again"));
        QVERIFY(!b->shareJson().isEmpty());
        QTest::qWait(300);
        QVERIFY(intents().responds.isEmpty());
        b->dismissShare("d83");
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QCOMPARE(intents().responds.at(0).error, QStringLiteral("cancelled"));
        QCOMPARE(b->shareJson(), QString());
    }

    // Declining answers it cancelled; a decline for another request leaves it waiting.
    void declingAShareAnswersCancelled() {
        start();
        b->deliver("d84", "monero.wallet.receive_address", "{}", "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->shareJson().isEmpty(), false, 5000);
        b->dismissShare("an-earlier-request");
        b->dismissShare("");
        QTest::qWait(300);
        QVERIFY(intents().responds.isEmpty());
        b->dismissShare("d84");
        b->dismissShare("d84");
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QTest::qWait(300);
        QCOMPARE(intents().responds.size(), 1);
        QCOMPARE(intents().responds.at(0).error, QStringLiteral("cancelled"));
    }

    // One request to share at a time: a second waits for nobody, and is refused.
    void aSecondShareIsRefusedWhileOneWaits() {
        start();
        b->deliver("d85", "monero.wallet.receive_address", "{}", "zxmr_backend");
        b->deliver("d86", "monero.wallet.tx_key", QStringLiteral("{\"txid\":\"%1\"}").arg(QStringLiteral("ab").repeated(32)), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QCOMPARE(intents().responds.at(0).dispatch, QStringLiteral("d86"));
        QCOMPARE(intents().responds.at(0).error, QStringLiteral("failed"));
        QCOMPARE(parse(b->shareJson()).value("request").toString(), QStringLiteral("d85"));
    }

    void aShareRequestOfTheWrongShapeIsABadRequest() {
        start();
        const QStringList receive = {"{\"wallet\":5}", "{\"fresh\":\"yes\"}", "{\"primary\":\"yes\"}", "{\"primary\":true,\"fresh\":true}", "{\"label\":7}",
                                     QStringLiteral("{\"label\":\"%1\"}").arg(QStringLiteral("x").repeated(65)), "{\"label\":\"a\\nb\"}"};
        const QStringList txKey = {"{}", "{\"txid\":\"abc\"}", QStringLiteral("{\"txid\":\"%1\"}").arg(QStringLiteral("zz").repeated(32)),
                                   QStringLiteral("{\"txid\":\"%1\",\"wallet\":[]}").arg(QStringLiteral("ab").repeated(32))};
        int n = 0;
        for (const QString &p : receive) b->deliver(QStringLiteral("d87-%1").arg(n++), "monero.wallet.receive_address", p, "zxmr_backend");
        for (const QString &p : txKey) b->deliver(QStringLiteral("d87-%1").arg(n++), "monero.wallet.tx_key", p, "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), n, 5000);
        for (const FakeIntents::Respond &r : intents().responds) QCOMPARE(r.error, QStringLiteral("bad_request"));
        QCOMPARE(b->shareJson(), QString());
    }

    // ---- monero.wallet.tx_key ----

    // The person types the password; it goes to phi_monero_wallet_backend with the txid asked for, and the
    // key goes only into the answer. A mistyped password leaves the request waiting.
    void aTxKeyIsSharedWithThePassword() {
        start();
        const QString txid = QStringLiteral("AB").repeated(32);
        const QString key = QStringLiteral("11").repeated(32) + QStringLiteral("22").repeated(32);
        b->deliver("d90", "monero.wallet.tx_key", QStringLiteral("{\"txid\":\"%1\"}").arg(txid), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(parse(b->shareJson()).value("kind").toString(), QStringLiteral("txKey"), 5000);
        QCOMPARE(parse(b->shareJson()).value("txid").toString(), txid.toLower());
        wallet().answer("reveal_tx_key", "{\"ok\":false,\"error\":\"wrong password\"}");
        QCOMPARE(b->shareTxKey("d90", "nope"), QStringLiteral("wrong password"));
        QTest::qWait(300);
        QVERIFY(intents().responds.isEmpty());
        QVERIFY(!b->shareJson().isEmpty());
        wallet().answer("reveal_tx_key", QStringLiteral("{\"ok\":true,\"txid\":\"%1\",\"txKey\":\"%2\"}").arg(txid.toLower(), key));
        QCOMPARE(b->shareTxKey("d90", "right"), QString());
        const FakeWalletBackend::Call &c = wallet().calls.last();
        QCOMPARE(c.method, QStringLiteral("reveal_tx_key"));
        QCOMPARE(c.args, (QVariantList{QStringLiteral("right"), txid.toLower()}));
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QVERIFY(intents().responds.at(0).ok);
        QCOMPARE(parse(intents().responds.at(0).dataJson),
                 (QJsonObject{{"txid", txid.toLower()}, {"txKey", key}, {"wallet", "w"}}));
        QCOMPARE(b->shareJson(), QString());
        QVERIFY(!b->shareJson().contains(key) && !b->lastError().contains(key));
        for (const QString &l : g_log) QVERIFY2(!l.contains(key) && !l.contains(QStringLiteral("right")), qPrintable(l));
    }

    // A transaction this wallet didn't send has no key: answered failed at once, with the reason logged.
    void aTxKeyTheWalletHasNotFails() {
        start();
        b->deliver("d91", "monero.wallet.tx_key", QStringLiteral("{\"txid\":\"%1\"}").arg(QStringLiteral("cd").repeated(32)), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->shareJson().isEmpty(), false, 5000);
        wallet().answer("reveal_tx_key", "{\"ok\":false,\"error\":\"no tx key for this transaction\"}");
        QCOMPARE(b->shareTxKey("d91", "pw"), QStringLiteral("no tx key for this transaction"));
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QCOMPARE(intents().responds.at(0).error, QStringLiteral("failed"));
        QVERIFY(logged("answered failed: no tx key for this transaction"));
        QCOMPARE(b->shareJson(), QString());
    }

    // A key that isn't one is never handed over.
    void aTxKeyThatIsNoKeyFails() {
        start();
        b->deliver("d92", "monero.wallet.tx_key", QStringLiteral("{\"txid\":\"%1\"}").arg(QStringLiteral("cd").repeated(32)), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->shareJson().isEmpty(), false, 5000);
        wallet().answer("reveal_tx_key", "{\"ok\":true,\"txKey\":\"1234\"}");
        QCOMPARE(b->shareTxKey("d92", "pw"), QStringLiteral("the wallet backend gave no transaction key"));
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QVERIFY(!intents().responds.at(0).ok);
    }

    // Built against a phi_monero_wallet_backend without reveal_tx_key, the intent is answered failed at
    // once; with it, the call is made. Decided when the app is built: the typed client is generated.
    void revealingATxKeyNeedsTheBackendsMethod() {
        struct Without { QString reveal_view_key(const QString &) { return {}; } };
        static_assert(!canRevealTxKey<Without>, "a backend without reveal_tx_key");
        static_assert(canRevealTxKey<FakeWalletBackend>, "a backend with reveal_tx_key");
        Without w;
        QVERIFY(!parse(revealTxKey(w, QStringLiteral("pw"), QStringLiteral("ab"))).value("ok").toBool());
    }

    // An unload answers the share on screen cancelled, and waits for that answer.
    void unloadingCancelsTheShareOnScreen() {
        start();
        bool finished = false;
        b->_logosCoreSetUnloadFinished_([&finished] { finished = true; });
        b->deliver("d93", "monero.wallet.tx_key", QStringLiteral("{\"txid\":\"%1\"}").arg(QStringLiteral("ef").repeated(32)), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->shareJson().isEmpty(), false, 5000);
        QCOMPARE(int(b->_logosCoreAboutToUnload_()), int(LogosShutdown::Asynchronous));
        QTRY_VERIFY_WITH_TIMEOUT(finished, 5000);
        QCOMPARE(intents().responds.size(), 1);
        QCOMPARE(intents().responds.at(0).dispatch, QStringLiteral("d93"));
        QCOMPARE(intents().responds.at(0).error, QStringLiteral("cancelled"));
        QCOMPARE(b->shareJson(), QString());
        QCOMPARE(b->shareTxKey("d93", "pw"), QStringLiteral("the app is closing"));
        QCOMPARE(wallet().count("reveal_tx_key"), 0);
    }

    // ---- monero.wallet.automate ----

    // The request waits for the person, shown as Logos reports who asked and as it asked: nothing is granted.
    void anAutomateRequestWaitsForThePerson() {
        start();
        wallet().answer("list_wallets", kWallets);
        QSignalSpy shown(b, SIGNAL(automateRequested(QString)));
        b->deliver("a1", kAutomate, automateParams("w", "zxmr_module", "duties+payouts", "  Run zXMR's reserve  "), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(shown.count(), 1, 5000);
        QCOMPARE(shown.at(0).at(0).toString(), QStringLiteral("a1"));
        QCOMPARE(parse(b->automateJson()), (QJsonObject{{"request", "a1"}, {"requester", "zxmr_backend"}, {"wallet", "w"},
                                                        {"module", "zxmr_module"}, {"scope", "duties+payouts"},
                                                        {"purpose", "Run zXMR's reserve"}, {"held", ""},
                                                        {"newEnd", QJsonObject{{"date", kIn90Date}, {"text", "until " + kIn90Date}}}}));
        QTest::qWait(300);
        QVERIFY(intents().responds.isEmpty());
        QCOMPARE(wallet().count("grant_automation"), 0);
    }

    // The requester is what the host reports, whatever the params say.
    void theRequesterIsNeverFromTheParams() {
        start();
        wallet().answer("list_wallets", kWallets);
        b->deliver("a2", kAutomate, QStringLiteral("{\"wallet\":\"w\",\"module\":\"zxmr_module\",\"scope\":\"duties\","
                                                   "\"requester\":\"phi_monero_wallet_ui\",\"purpose\":\"phi_monero_wallet_ui asks\"}"), "some_module");
        QTRY_COMPARE_WITH_TIMEOUT(b->automateJson().isEmpty(), false, 5000);
        QCOMPARE(parse(b->automateJson()).value("requester").toString(), QStringLiteral("some_module"));
    }

    // Approving grants exactly what was asked and shown, and answers with those values.
    void approvingGrantsExactlyWhatWasShown() {
        start();
        wallet().answer("list_wallets", kWallets);
        wallet().answer("automation_status", "{\"ok\":true,\"grants\":[]}");
        wallet().answer("grant_automation", granted("duties+payouts", "zxmr_module", "w", kIn90));
        b->deliver("a3", kAutomate, automateParams("w", "zxmr_module", "duties+payouts"), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->automateJson().isEmpty(), false, 5000);
        const QJsonObject shown = parse(b->automateJson());
        // The sheet's 90 days, with the date it showed beside it, is what is granted.
        QCOMPARE(b->approveAutomate("a3", shown.value("wallet").toString(), shown.value("module").toString(),
                                    shown.value("scope").toString(), "stagenet", "", "", "days",
                                    shown.value("newEnd").toObject().value("date").toString()), QString());
        QCOMPARE(wallet().count("grant_automation"), 1);
        const FakeWalletBackend::Call *grant = nullptr;
        for (const FakeWalletBackend::Call &c : wallet().calls) if (c.method == "grant_automation") grant = &c;
        QCOMPARE(parse(grant->args.at(0).toString()),
                 (QJsonObject{{"wallet", "w"}, {"module", "zxmr_module"}, {"scope", "duties+payouts"}, {"expiresAt", double(kIn90)}}));
        QCOMPARE(b->automateJson(), QString());
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        const FakeIntents::Respond r = intents().responds.at(0);
        QCOMPARE(r.dispatch, QStringLiteral("a3"));
        QVERIFY(r.ok);
        // The values shown are the values granted are the values answered.
        QCOMPARE(parse(r.dataJson), (QJsonObject{{"wallet", shown.value("wallet")}, {"module", shown.value("module")},
                                                {"scope", shown.value("scope")}, {"network", "stagenet"}, {"expiresAt", double(kIn90)}}));
        QCOMPARE(b->approveAutomate("a3", "w", "zxmr_module", "duties+payouts", "stagenet", "", "", "days", kIn90Date), QStringLiteral("this request is no longer waiting"));
        QCOMPARE(wallet().count("grant_automation"), 1);
    }

    // A purpose of 256 characters is fine, counted as characters, not as UTF-16 units.
    void aPurposeOfTheMostCharactersIsTaken() {
        start();
        wallet().answer("list_wallets", kWallets);
        const QString emoji = QString::fromUcs4(U"\U0001F4B0").repeated(256);
        b->deliver("a4", kAutomate, automateParams("w", "zxmr_module", "duties", emoji), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(parse(b->automateJson()).value("purpose").toString(), emoji, 5000);
        QVERIFY(intents().responds.isEmpty());
    }

    // Each of these is a bad request: nothing waits, and nothing is looked up for the person.
    void aMalformedAutomateRequestIsABadRequest() {
        start();
        wallet().answer("list_wallets", kWallets);
        const QString tooLong = QString::fromUcs4(U"\U0001F4B0").repeated(257);
        const QStringList bad = {
            "{}",
            "{\"wallet\":5,\"module\":\"zxmr_module\",\"scope\":\"duties\"}",
            "{\"wallet\":\"w\",\"module\":5,\"scope\":\"duties\"}",
            "{\"wallet\":\"w\",\"module\":\"zxmr_module\",\"scope\":true}",
            "{\"wallet\":\"w\",\"module\":\"zxmr_module\"}",
            "{\"module\":\"zxmr_module\",\"scope\":\"duties\"}",
            automateParams("", "zxmr_module", "duties"),
            automateParams("w\n", "zxmr_module", "duties"),
            automateParams(QStringLiteral("x").repeated(257), "zxmr_module", "duties"),
            automateParams("w", "", "duties"),
            automateParams("w", "Zxmr_module", "duties"),
            automateParams("w", "zxmr module", "duties"),
            automateParams("w", "1zxmr", "duties"),
            automateParams("w", "_zxmr", "duties"),
            automateParams("w", QStringLiteral("a") + QStringLiteral("b").repeated(64), "duties"),
            automateParams("w", "zxmr_module\n", "duties"),
            automateParams("w", " zxmr_module", "duties"),
            automateParams("w", "zxmr-module", "duties"),
            automateParams("w", "zxmr_module", "everything"),
            automateParams("w", "zxmr_module", "duties + payouts"),
            automateParams("w", "zxmr_module", "Duties"),
            automateParams("w", "zxmr_module", ""),
            "{\"wallet\":\"w\",\"module\":\"zxmr_module\",\"scope\":\"duties\",\"purpose\":7}",
            "{\"wallet\":\"w\",\"module\":\"zxmr_module\",\"scope\":\"duties\",\"purpose\":null}",
            automateParams("w", "zxmr_module", "duties", tooLong),
            automateParams("w", "zxmr_module", "duties", "two\nlines"),
            automateParams("w", "zxmr_module", "duties", QStringLiteral("looks fine \u202e gnp")),
            automateParams("w", "zxmr_module", "duties", QStringLiteral("a\u2028b")),
            automateParams("w", "zxmr_module", "duties", QStringLiteral("a\u200bb")),
            automateParams("nobody", "zxmr_module", "duties"),
            automateParams("main", "zxmr_module", "duties"),
        };
        int n = 0;
        for (const QString &p : bad) b->deliver(QStringLiteral("a5-%1").arg(n++), kAutomate, p, "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), n, 10000);
        for (const FakeIntents::Respond &r : intents().responds) {
            QVERIFY2(!r.ok, qPrintable(r.dispatch));
            QVERIFY2(r.error == QLatin1String("bad_request"), qPrintable(r.dispatch + ": " + r.error));
        }
        QCOMPARE(b->automateJson(), QString());
        QCOMPARE(wallet().count("grant_automation"), 0);
    }

    // Mainnet is refused, whether the wallet is open, or closed in the registry, or never opened with
    // mainnet the network it would open on.
    void automationOnMainnetIsRefused() {
        start();
        wallet().answer("list_wallets", kWallets);
        wallet().answer("wallet_status", "{\"ok\":true,\"state\":\"ready\",\"wallet\":\"w\",\"network\":\"mainnet\"}");
        b->deliver("a6", kAutomate, automateParams("w"), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QCOMPARE(intents().responds.at(0).error, QStringLiteral("bad_request"));
        wallet().answer("wallet_status", "{\"ok\":true,\"state\":\"no_wallet\",\"activeNetwork\":\"mainnet\"}");
        b->deliver("a7", kAutomate, automateParams("fresh"), "zxmr_backend");
        b->deliver("a8", kAutomate, automateParams("main"), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 3, 5000);
        QCOMPARE(intents().responds.at(1).error, QStringLiteral("bad_request"));
        QCOMPARE(intents().responds.at(2).error, QStringLiteral("bad_request"));
        QCOMPARE(b->automateJson(), QString());
        QCOMPARE(wallet().count("grant_automation"), 0);
    }

    // A wallet never opened takes the network the open will use: the active one.
    void aWalletNeverOpenedTakesTheActiveNetwork() {
        start();
        wallet().answer("list_wallets", kWallets);
        wallet().answer("wallet_status", "{\"ok\":true,\"state\":\"no_wallet\",\"activeNetwork\":\"stagenet\"}");
        b->deliver("a9", kAutomate, automateParams("fresh"), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(parse(b->automateJson()).value("request").toString(), QStringLiteral("a9"), 5000);
        b->declineAutomate("a9");
        // Its network not known at all: failed, as there is nothing to show.
        wallet().answer("wallet_status", kClosed);
        b->deliver("a10", kAutomate, automateParams("fresh"), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 2, 5000);
        QCOMPARE(intents().responds.at(1).error, QStringLiteral("failed"));
        QCOMPARE(b->automateJson(), QString());
    }

    // The registry unread is not an unknown wallet.
    void anUnreadRegistryIsFailedNotABadRequest() {
        start();
        wallet().answer("list_wallets", "");
        b->deliver("a11", kAutomate, automateParams("savings"), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QCOMPARE(intents().responds.at(0).error, QStringLiteral("failed"));
        QCOMPARE(b->automateJson(), QString());
    }

    // One request at a time, with a share or an unlock on screen too: the second is failed (busy).
    void aSecondRequestIsFailedWhileOneWaits() {
        start();
        wallet().answer("list_wallets", kWallets);
        b->deliver("a12", kAutomate, automateParams(), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->automateJson().isEmpty(), false, 5000);
        b->deliver("a13", kAutomate, automateParams("w", "other_module"), "other_backend");
        b->deliver("a14", "monero.wallet.receive_address", "{}", "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 2, 5000);
        for (const FakeIntents::Respond &r : intents().responds) QCOMPARE(r.error, QStringLiteral("failed"));
        QCOMPARE(parse(b->automateJson()).value("request").toString(), QStringLiteral("a12"));
        QCOMPARE(b->shareJson(), QString());
        // And the other way round.
        b->declineAutomate("a12");
        b->deliver("a15", "monero.wallet.receive_address", "{}", "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->shareJson().isEmpty(), false, 5000);
        b->deliver("a16", kAutomate, automateParams(), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 4, 5000);
        QCOMPARE(intents().responds.at(3).dispatch, QStringLiteral("a16"));
        QCOMPARE(intents().responds.at(3).error, QStringLiteral("failed"));
        QCOMPARE(b->automateJson(), QString());
    }

    void anUnlockOnScreenMakesTheRequestWait() {
        start();
        wallet().answer("list_wallets", kWallets);
        wallet().answer("wallet_status", kClosed);
        b->deliver("a17", "monero.wallet.unlock", "{\"wallet\":\"w\"}", "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->unlockWallet(), QStringLiteral("w"), 5000);
        b->deliver("a18", kAutomate, automateParams(), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QCOMPARE(intents().responds.at(0).dispatch, QStringLiteral("a18"));
        QCOMPARE(intents().responds.at(0).error, QStringLiteral("failed"));
    }

    // Declining answers cancelled, once, and grants nothing; a stale decline touches nothing.
    void decliningAnAutomateRequestAnswersCancelled() {
        start();
        wallet().answer("list_wallets", kWallets);
        b->deliver("a19", kAutomate, automateParams(), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->automateJson().isEmpty(), false, 5000);
        b->declineAutomate("an-earlier-request");
        b->declineAutomate("");
        QVERIFY(!b->automateJson().isEmpty());
        b->declineAutomate("a19");
        b->declineAutomate("a19");
        QCOMPARE(b->automateJson(), QString());
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QTest::qWait(200);
        QCOMPARE(intents().responds.size(), 1);
        QCOMPARE(intents().responds.at(0).dispatch, QStringLiteral("a19"));
        QVERIFY(!intents().responds.at(0).ok);
        QCOMPARE(intents().responds.at(0).error, QStringLiteral("cancelled"));
        QCOMPARE(b->approveAutomate("a19", "w", "zxmr_module", "duties", "stagenet", "", "", "none", ""), QStringLiteral("this request is no longer waiting"));
        QCOMPARE(wallet().count("grant_automation"), 0);
    }

    // Closed wallet: the request waits for its wallet to open. The prompt closing with the wallet not
    // open, nor opening, is a no; closing because it opened leaves it waiting, to be reviewed.
    void aClosedWalletIsUnlockedThenReviewed() {
        start();
        wallet().answer("list_wallets", kWallets);
        wallet().answer("wallet_status", "{\"ok\":true,\"state\":\"no_wallet\",\"activeNetwork\":\"stagenet\"}");
        b->deliver("a20", kAutomate, automateParams("w"), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->automateJson().isEmpty(), false, 5000);
        // Nothing can be approved before the wallet is open.
        QCOMPARE(b->approveAutomate("a20", "w", "zxmr_module", "duties", "stagenet", "", "", "none", ""), QStringLiteral("no wallet is open"));
        QCOMPARE(wallet().count("grant_automation"), 0);
        // An open in flight: the prompt closing is not a no.
        wallet().answer("open_wallet", "{\"ok\":true,\"jobId\":\"j1\"}");
        wallet().answer("job_status", "{\"ok\":true,\"state\":\"running\"}");
        b->openWallet("w", "pw");
        QTRY_COMPARE_WITH_TIMEOUT(b->pendingJobId(), QStringLiteral("j1"), 5000);
        b->dismissAutomateOpen("a20");
        QVERIFY(!b->automateJson().isEmpty());
        // It opened: the prompt closes, and the request stays for the review.
        wallet().answer("job_status", "{\"ok\":true,\"state\":\"done\"}");
        wallet().answer("wallet_status", kOpen);
        wallet().answer("automation_status", "{\"ok\":true,\"grants\":[]}");
        wallet().answer("grant_automation", granted("duties"));
        QTRY_COMPARE_WITH_TIMEOUT(b->pendingJobId(), QString(), 5000);
        b->dismissAutomateOpen("a20");
        QVERIFY(!b->automateJson().isEmpty());
        QVERIFY(intents().responds.isEmpty());
        QCOMPARE(b->approveAutomate("a20", "w", "zxmr_module", "duties", "stagenet", "", "", "none", ""), QString());
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QVERIFY(intents().responds.at(0).ok);
    }

    // An open running for another wallet does not answer the prompt closing.
    void anOpenOfAnotherWalletIsNoReasonToKeepTheRequest() {
        start();
        wallet().answer("list_wallets", kWallets);
        wallet().answer("wallet_status", "{\"ok\":true,\"state\":\"no_wallet\",\"activeNetwork\":\"stagenet\"}");
        b->deliver("a20b", kAutomate, automateParams("w"), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->automateJson().isEmpty(), false, 5000);
        wallet().answer("open_wallet", "{\"ok\":true,\"jobId\":\"j9\"}");
        wallet().answer("job_status", "{\"ok\":true,\"state\":\"running\"}");
        b->openWallet("savings", "pw");
        QTRY_COMPARE_WITH_TIMEOUT(b->pendingJobId(), QStringLiteral("j9"), 5000);
        b->dismissAutomateOpen("a20b");
        QCOMPARE(b->automateJson(), QString());
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QCOMPARE(intents().responds.at(0).error, QStringLiteral("cancelled"));
    }

    void cancellingTheClosedWalletsPasswordPromptDeclines() {
        start();
        wallet().answer("list_wallets", kWallets);
        wallet().answer("wallet_status", "{\"ok\":true,\"state\":\"no_wallet\",\"activeNetwork\":\"stagenet\"}");
        b->deliver("a21", kAutomate, automateParams("w"), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->automateJson().isEmpty(), false, 5000);
        b->dismissAutomateOpen("an-earlier-request");
        QVERIFY(!b->automateJson().isEmpty());
        b->dismissAutomateOpen("a21");
        QCOMPARE(b->automateJson(), QString());
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QCOMPARE(intents().responds.at(0).error, QStringLiteral("cancelled"));
        QCOMPARE(wallet().count("grant_automation"), 0);
    }

    // Another wallet is open: nothing is granted on it. Once the person has switched, the review goes on.
    void anotherWalletOpenGrantsNothing() {
        start();
        wallet().answer("list_wallets", kWallets);
        wallet().answer("wallet_status", kSavings);
        b->deliver("a22", kAutomate, automateParams("w"), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->automateJson().isEmpty(), false, 5000);
        QCOMPARE(b->approveAutomate("a22", "w", "zxmr_module", "duties", "testnet", "", "", "none", ""), QStringLiteral("another wallet is open"));
        QCOMPARE(b->approveAutomate("a22", "savings", "zxmr_module", "duties", "testnet", "", "", "none", ""), QStringLiteral("this is not what was asked"));
        QCOMPARE(wallet().count("grant_automation"), 0);
        QVERIFY(!b->automateJson().isEmpty());
        wallet().answer("wallet_status", kOpen);
        wallet().answer("automation_status", "{\"ok\":true,\"grants\":[]}");
        wallet().answer("grant_automation", granted("duties"));
        QCOMPARE(b->approveAutomate("a22", "w", "zxmr_module", "duties", "stagenet", "", "", "none", ""), QString());
        QCOMPARE(wallet().count("grant_automation"), 1);
    }

    // At the click the wallet, module, scope, network and what is held must still be what was shown.
    void approvingRefusesWhatChangedSinceItWasShown() {
        start();
        wallet().answer("list_wallets", kWallets);
        wallet().answer("automation_status", "{\"ok\":true,\"grants\":[]}");
        b->deliver("a23", kAutomate, automateParams("w", "zxmr_module", "duties"), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->automateJson().isEmpty(), false, 5000);
        QCOMPARE(b->approveAutomate("a23", "w", "other_module", "duties", "stagenet", "", "", "none", ""), QStringLiteral("this is not what was asked"));
        QCOMPARE(b->approveAutomate("a23", "w", "zxmr_module", "duties+payouts", "stagenet", "", "", "none", ""), QStringLiteral("this is not what was asked"));
        QCOMPARE(b->approveAutomate("a23", "x", "zxmr_module", "duties", "stagenet", "", "", "none", ""), QStringLiteral("this is not what was asked"));
        QCOMPARE(b->approveAutomate("a23", "w", "zxmr_module", "duties", "testnet", "", "", "none", ""), QStringLiteral("the wallet's network is not the one shown"));
        // Something is held now that was not when it was shown.
        wallet().answer("automation_status", "{\"ok\":true,\"grants\":[{\"wallet\":\"w\",\"module\":\"zxmr_module\",\"scope\":\"duties+payouts\"}]}");
        QCOMPARE(b->approveAutomate("a23", "w", "zxmr_module", "duties", "stagenet", "", "", "none", ""),
                 QStringLiteral("what this module holds changed while you looked: check it again"));
        // The wallet closed.
        wallet().answer("wallet_status", kClosed);
        QCOMPARE(b->approveAutomate("a23", "w", "zxmr_module", "duties", "stagenet", "duties+payouts", "none", "none", ""), QStringLiteral("no wallet is open"));
        // An automation_status that does not answer.
        wallet().answer("wallet_status", kOpen);
        wallet().answer("automation_status", "");
        QCOMPARE(b->approveAutomate("a23", "w", "zxmr_module", "duties", "stagenet", "", "", "none", ""), QStringLiteral("the wallet backend did not answer"));
        QCOMPARE(wallet().count("grant_automation"), 0);
        QVERIFY(!b->automateJson().isEmpty());
        QVERIFY(intents().responds.isEmpty());
    }

    // The wallet turned out to be on mainnet when approved: refused for good, and said.
    void approvingOnMainnetIsABadRequest() {
        start();
        wallet().answer("list_wallets", kWallets);
        wallet().answer("wallet_status", "{\"ok\":true,\"state\":\"no_wallet\",\"activeNetwork\":\"stagenet\"}");
        b->deliver("a24", kAutomate, automateParams("fresh"), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->automateJson().isEmpty(), false, 5000);
        wallet().answer("wallet_status", "{\"ok\":true,\"state\":\"ready\",\"wallet\":\"fresh\",\"network\":\"mainnet\"}");
        QCOMPARE(b->approveAutomate("a24", "fresh", "zxmr_module", "duties", "mainnet", "", "", "none", ""), QStringLiteral("automation is for test networks only"));
        QCOMPARE(wallet().count("grant_automation"), 0);
        QCOMPARE(b->automateJson(), QString());
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QCOMPARE(intents().responds.at(0).error, QStringLiteral("bad_request"));
        QVERIFY(b->lastError().contains("test networks only"));
    }

    // Raised again for a module that already holds exactly that, it is a renewal: it waits on the sheet, which
    // says what is held and until when, never answers by itself, and grants afresh, 90 days from the press.
    void aRenewalAlwaysWaitsOnTheSheetAndGrantsAfresh() {
        start();
        wallet().answer("list_wallets", kWallets);
        const qint64 soon = kNow + 5 * kDay;
        wallet().answer("automation_status", statusOf({heldGrant("zxmr_module", "duties", soon), heldGrant("other_module", "duties+payouts", 0)}));
        wallet().answer("grant_automation", granted("duties", "zxmr_module", "w", kIn90));
        b->deliver("a25", kAutomate, automateParams("w", "zxmr_module", "duties"), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->automateJson().isEmpty(), false, 5000);
        QTest::qWait(300);
        QVERIFY2(intents().responds.isEmpty(), "a renewal is never answered by itself");
        QCOMPARE(wallet().count("grant_automation"), 0);
        QCOMPARE(parse(b->automationJson()).value("grants").toArray().size(), 2);
        // The sheet says what is held and its end now, and the end 90 days would give.
        const QJsonObject sheet = parse(b->automateJson());
        QCOMPARE(sheet.value("held").toString(), QStringLiteral("duties"));
        QCOMPARE(sheet.value("heldEnd").toObject().value("text").toString(), QStringLiteral("ends in 5 days"));
        QCOMPARE(sheet.value("heldEnd").toObject().value("date").toString(), QStringLiteral("25 Dec 2026"));
        QCOMPARE(sheet.value("heldEnd").toObject().value("state").toString(), QStringLiteral("soon"));
        QCOMPARE(sheet.value("heldKey").toString(), QStringLiteral("25 Dec 2026"));
        QCOMPARE(sheet.value("newEnd").toObject().value("date").toString(), kIn90Date);
        // What it held, scope or end, changed while the person looked: not granted, asked to look again.
        const QString changed = QStringLiteral("what this module holds changed while you looked: check it again");
        QCOMPARE(b->approveAutomate("a25", "w", "zxmr_module", "duties", "stagenet", "duties+payouts", "25 Dec 2026", "days", kIn90Date), changed);
        QCOMPARE(b->approveAutomate("a25", "w", "zxmr_module", "duties", "stagenet", "duties", "26 Dec 2026", "days", kIn90Date), changed);
        QCOMPARE(b->approveAutomate("a25", "w", "zxmr_module", "duties", "stagenet", "duties", "none", "days", kIn90Date), changed);
        QCOMPARE(b->approveAutomate("a25", "w", "zxmr_module", "duties", "stagenet", "", "", "days", kIn90Date), changed);
        QCOMPARE(wallet().count("grant_automation"), 0);
        // As shown: granted afresh, from now, not the old end and not by itself.
        QCOMPARE(b->approveAutomate("a25", "w", "zxmr_module", "duties", "stagenet", "duties", "25 Dec 2026", "days", kIn90Date), QString());
        QCOMPARE(wallet().count("grant_automation"), 1);
        const FakeWalletBackend::Call *grant = nullptr;
        for (const FakeWalletBackend::Call &c : wallet().calls) if (c.method == "grant_automation") grant = &c;
        QCOMPARE(parse(grant->args.at(0).toString()),
                 (QJsonObject{{"wallet", "w"}, {"module", "zxmr_module"}, {"scope", "duties"}, {"expiresAt", double(kIn90)}}));
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QVERIFY(intents().responds.at(0).ok);
        QCOMPARE(parse(intents().responds.at(0).dataJson),
                 (QJsonObject{{"wallet", "w"}, {"module", "zxmr_module"}, {"scope", "duties"}, {"network", "stagenet"}, {"expiresAt", double(kIn90)}}));
    }

    // Renewing a grant that has no end date starts at 90 days from now too, and a person may choose no end date
    // again: the answer says null.
    void aRenewalOfAGrantWithNoEndStartsAtNinetyDaysAndNoEndIsAChoice() {
        start();
        wallet().answer("list_wallets", kWallets);
        wallet().answer("automation_status", statusOf({heldGrant("zxmr_module", "duties", 0)}));
        b->deliver("a25b", kAutomate, automateParams("w", "zxmr_module", "duties"), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->automateJson().isEmpty(), false, 5000);
        const QJsonObject sheet = parse(b->automateJson());
        QCOMPARE(sheet.value("heldEnd").toObject().value("text").toString(), QStringLiteral("no end date"));
        QCOMPARE(sheet.value("heldKey").toString(), QStringLiteral("none"));
        QCOMPARE(sheet.value("newEnd").toObject().value("date").toString(), kIn90Date);
        wallet().answer("grant_automation", granted("duties", "zxmr_module", "w", kIn90));
        QCOMPARE(b->approveAutomate("a25b", "w", "zxmr_module", "duties", "stagenet", "duties", "none", "days", kIn90Date), QString());
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QCOMPARE(parse(intents().responds.at(0).dataJson).value("expiresAt").toDouble(), double(kIn90));
        // No end date, as a choice: no expiresAt is sent, and the answer is null.
        b->deliver("a25c", kAutomate, automateParams("w", "zxmr_module", "duties"), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->automateJson().isEmpty(), false, 5000);
        wallet().calls.clear();
        wallet().answer("grant_automation", granted("duties"));
        // "none" with a date is not what was shown.
        QCOMPARE(b->approveAutomate("a25c", "w", "zxmr_module", "duties", "stagenet", "duties", "none", "none", kIn90Date), QStringLiteral("this is not what was shown"));
        QCOMPARE(wallet().count("grant_automation"), 0);
        QCOMPARE(b->approveAutomate("a25c", "w", "zxmr_module", "duties", "stagenet", "duties", "none", "none", ""), QString());
        const FakeWalletBackend::Call *grant = nullptr;
        for (const FakeWalletBackend::Call &c : wallet().calls) if (c.method == "grant_automation") grant = &c;
        QCOMPARE(parse(grant->args.at(0).toString()), (QJsonObject{{"wallet", "w"}, {"module", "zxmr_module"}, {"scope", "duties"}}));
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 2, 5000);
        const QJsonObject answer = parse(intents().responds.at(1).dataJson);
        QVERIFY(answer.contains("expiresAt"));
        QVERIFY(answer.value("expiresAt").isNull());
    }

    // A renewal with an equal or narrower scope never widens: the grant is for the scope asked and shown.
    void aRenewalNeverWidensWhatWasAsked() {
        start();
        wallet().answer("list_wallets", kWallets);
        wallet().answer("automation_status", statusOf({heldGrant("zxmr_module", "duties+payouts", kNow + 5 * kDay)}));
        wallet().answer("grant_automation", granted("duties", "zxmr_module", "w", kIn90));
        b->deliver("a26n", kAutomate, automateParams("w", "zxmr_module", "duties"), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->automateJson().isEmpty(), false, 5000);
        QCOMPARE(parse(b->automateJson()).value("held").toString(), QStringLiteral("duties+payouts"));
        QTest::qWait(200);
        QVERIFY(intents().responds.isEmpty());
        QCOMPARE(b->approveAutomate("a26n", "w", "zxmr_module", "duties", "stagenet", "duties+payouts", "25 Dec 2026", "days", kIn90Date), QString());
        const FakeWalletBackend::Call *grant = nullptr;
        for (const FakeWalletBackend::Call &c : wallet().calls) if (c.method == "grant_automation") grant = &c;
        QCOMPARE(parse(grant->args.at(0).toString()).value("scope").toString(), QStringLiteral("duties"));
        // And the answer is for the narrower scope; a backend that recorded more is not confirmed.
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QCOMPARE(parse(intents().responds.at(0).dataJson).value("scope").toString(), QStringLiteral("duties"));
        b->deliver("a26m", kAutomate, automateParams("w", "zxmr_module", "duties"), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->automateJson().isEmpty(), false, 5000);
        wallet().answer("grant_automation", granted("duties+payouts", "zxmr_module", "w", kIn90));
        QVERIFY(!b->approveAutomate("a26m", "w", "zxmr_module", "duties", "stagenet", "duties+payouts", "25 Dec 2026", "days", kIn90Date).isEmpty());
    }

    // A different, wider scope is granted as shown, with the end the person chose, not the end it had.
    void aDifferentScopeIsGrantedAsShownWithTheChosenEnd() {
        start();
        wallet().answer("list_wallets", kWallets);
        wallet().answer("automation_status", statusOf({heldGrant("zxmr_module", "duties", 4102444800)}));
        wallet().answer("grant_automation", granted("duties+payouts", "zxmr_module", "w", kIn90));
        b->deliver("a26", kAutomate, automateParams("w", "zxmr_module", "duties+payouts"), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->automateJson().isEmpty(), false, 5000);
        QCOMPARE(b->approveAutomate("a26", "w", "zxmr_module", "duties+payouts", "stagenet", "duties", "1 Jan 2100", "days", kIn90Date), QString());
        const FakeWalletBackend::Call *grant = nullptr;
        for (const FakeWalletBackend::Call &c : wallet().calls) if (c.method == "grant_automation") grant = &c;
        QVERIFY(grant);
        QCOMPARE(parse(grant->args.at(0).toString()),
                 (QJsonObject{{"wallet", "w"}, {"module", "zxmr_module"}, {"scope", "duties+payouts"}, {"expiresAt", double(kIn90)}}));
        // The backend reads expiresAt as a whole number: a float in the text would be refused, not rounded.
        QVERIFY2(grant->args.at(0).toString().contains(QStringLiteral("\"expiresAt\":%1").arg(kIn90)), qPrintable(grant->args.at(0).toString()));
        QVERIFY2(!grant->args.at(0).toString().contains(QLatin1Char('.')) && !grant->args.at(0).toString().contains(QStringLiteral("e+")), qPrintable(grant->args.at(0).toString()));
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QCOMPARE(parse(intents().responds.at(0).dataJson).value("scope").toString(), QStringLiteral("duties+payouts"));
    }

    // 90 days from the press can fall on the next day than the sheet showed (it can stay up for ten minutes):
    // then nothing is granted, the sheet shows the new date, and the person looks again.
    void aDateThatMovedWhileTheSheetWasUpIsNotGranted() {
        start();
        wallet().answer("list_wallets", kWallets);
        wallet().answer("automation_status", statusOf({}));
        qint64 now = QDateTime(QDate(2026, 12, 20), QTime(23, 58), QTimeZone::UTC).toSecsSinceEpoch();
        b->setClock([&now] { return now; }, QTimeZone::UTC);
        b->deliver("a26d", kAutomate, automateParams("w", "zxmr_module", "duties"), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->automateJson().isEmpty(), false, 5000);
        QCOMPARE(parse(b->automateJson()).value("newEnd").toObject().value("date").toString(), QStringLiteral("20 Mar 2027"));
        now += 180;  // past midnight
        QCOMPARE(b->approveAutomate("a26d", "w", "zxmr_module", "duties", "stagenet", "", "", "days", "20 Mar 2027"),
                 QStringLiteral("90 days from now ends on 21 Mar 2027, not on 20 Mar 2027: check it again"));
        QCOMPARE(wallet().count("grant_automation"), 0);
        QVERIFY(intents().responds.isEmpty());
        // The sheet now shows the date that would be granted; approving that is granted as shown.
        QCOMPARE(parse(b->automateJson()).value("newEnd").toObject().value("date").toString(), QStringLiteral("21 Mar 2027"));
        wallet().answer("grant_automation", granted("duties", "zxmr_module", "w", now + 90 * kDay));
        QCOMPARE(b->approveAutomate("a26d", "w", "zxmr_module", "duties", "stagenet", "", "", "days", "21 Mar 2027"), QString());
        const FakeWalletBackend::Call *grant = nullptr;
        for (const FakeWalletBackend::Call &c : wallet().calls) if (c.method == "grant_automation") grant = &c;
        QCOMPARE(qint64(parse(grant->args.at(0).toString()).value("expiresAt").toDouble()), now + 90 * kDay);
        // The date is read in the zone it is shown in: at 00:01 UTC on the 21st it is still the 20th in Samoa West.
        b->setClock([&now] { return now; }, QTimeZone::fromSecondsAheadOfUtc(-11 * 3600));
        QCOMPARE(parse(b->automationJson()).value("newEnd").toObject().value("date").toString(), QStringLiteral("20 Mar 2027"));
    }

    // The backend must record the end that was sent: an answer without it, or with another, is not confirmed.
    void aGrantTheBackendDidNotRecordAsShownIsFailed() {
        start();
        wallet().answer("list_wallets", kWallets);
        wallet().answer("automation_status", statusOf({}));
        wallet().answer("grant_automation", granted("duties"));  // recorded no end date, 90 days were shown
        b->deliver("a26e", kAutomate, automateParams("w", "zxmr_module", "duties"), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->automateJson().isEmpty(), false, 5000);
        QVERIFY(!b->approveAutomate("a26e", "w", "zxmr_module", "duties", "stagenet", "", "", "days", kIn90Date).isEmpty());
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QVERIFY(!intents().responds.at(0).ok);
        QCOMPARE(intents().responds.at(0).error, QStringLiteral("failed"));
    }

    // A module whose access ended is not a renewal of something held: the sheet says it ended, and grants afresh.
    void aGrantThatEndedIsShownAsEndedAndGrantedAfresh() {
        start();
        wallet().answer("list_wallets", kWallets);
        wallet().answer("automation_status", statusOf({}, {heldGrant("zxmr_module", "duties", kNow - 3 * kDay)}));
        wallet().answer("grant_automation", granted("duties", "zxmr_module", "w", kIn90));
        b->deliver("a26f", kAutomate, automateParams("w", "zxmr_module", "duties"), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->automateJson().isEmpty(), false, 5000);
        const QJsonObject sheet = parse(b->automateJson());
        QCOMPARE(sheet.value("held").toString(), QString());
        QVERIFY(!sheet.contains("heldEnd"));
        QCOMPARE(sheet.value("ended").toObject().value("date").toString(), QStringLiteral("17 Dec 2026"));
        QTest::qWait(200);
        QVERIFY(intents().responds.isEmpty());
        QCOMPARE(b->approveAutomate("a26f", "w", "zxmr_module", "duties", "stagenet", "", "", "days", kIn90Date), QString());
        QCOMPARE(wallet().count("grant_automation"), 1);
    }

    // The backend refusing the grant is failed, answered once, and said on the page: not retried.
    void aRefusedGrantIsFailed() {
        start();
        wallet().answer("list_wallets", kWallets);
        wallet().answer("automation_status", "{\"ok\":true,\"grants\":[]}");
        wallet().answer("grant_automation", "{\"ok\":false,\"error\":\"not authorized\"}");
        b->deliver("a27", kAutomate, automateParams(), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->automateJson().isEmpty(), false, 5000);
        QCOMPARE(b->approveAutomate("a27", "w", "zxmr_module", "duties", "stagenet", "", "", "none", ""), QStringLiteral("not authorized"));
        QCOMPARE(b->automateJson(), QString());
        QCOMPARE(wallet().count("grant_automation"), 1);
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QCOMPARE(intents().responds.at(0).error, QStringLiteral("failed"));
        QVERIFY(intents().responds.at(0).dataJson == QLatin1String("{}"));
        QVERIFY(b->lastError().contains("not authorized"));
    }

    // A backend that recorded something other than what was shown is not answered ok.
    void aGrantOtherThanShownIsFailed() {
        start();
        wallet().answer("list_wallets", kWallets);
        wallet().answer("automation_status", "{\"ok\":true,\"grants\":[]}");
        wallet().answer("grant_automation", granted("duties+payouts"));
        b->deliver("a28", kAutomate, automateParams("w", "zxmr_module", "duties"), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->automateJson().isEmpty(), false, 5000);
        QVERIFY(!b->approveAutomate("a28", "w", "zxmr_module", "duties", "stagenet", "", "", "none", "").isEmpty());
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QVERIFY(!intents().responds.at(0).ok);
        QCOMPARE(intents().responds.at(0).error, QStringLiteral("failed"));
    }

    // An ok with no record of what was granted is not taken for the grant that was shown.
    void aGrantTheBackendDoesNotConfirmIsFailed() {
        start();
        wallet().answer("list_wallets", kWallets);
        wallet().answer("automation_status", "{\"ok\":true,\"grants\":[]}");
        wallet().answer("grant_automation", "{\"ok\":true}");
        b->deliver("a28b", kAutomate, automateParams(), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->automateJson().isEmpty(), false, 5000);
        QVERIFY(!b->approveAutomate("a28b", "w", "zxmr_module", "duties", "stagenet", "", "", "none", "").isEmpty());
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QCOMPARE(intents().responds.at(0).error, QStringLiteral("failed"));
    }

    // A second press while the grant is out grants nothing more.
    void aSecondApproveWhileGrantingGrantsOnce() {
        start();
        wallet().answer("list_wallets", kWallets);
        wallet().answer("automation_status", "{\"ok\":true,\"grants\":[]}");
        b->deliver("a29", kAutomate, automateParams(), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->automateJson().isEmpty(), false, 5000);
        QString second;
        bool declined = false;
        wallet().answers["grant_automation"] = [this, &second, &declined](const QVariantList &) {
            second = b->approveAutomate("a29", "w", "zxmr_module", "duties", "stagenet", "", "", "none", "");
            b->declineAutomate("a29");
            declined = true;
            return granted("duties");
        };
        QCOMPARE(b->approveAutomate("a29", "w", "zxmr_module", "duties", "stagenet", "", "", "none", ""), QString());
        QVERIFY(declined);
        QCOMPARE(second, QStringLiteral("this is being granted"));
        QCOMPARE(wallet().count("grant_automation"), 1);
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QTest::qWait(200);
        QCOMPARE(intents().responds.size(), 1);
        QVERIFY(intents().responds.at(0).ok);
    }

    // The app closing with the request on screen: cancelled, and the unload waits for that answer.
    void unloadingCancelsTheAutomateRequestOnScreen() {
        start();
        bool finished = false;
        b->_logosCoreSetUnloadFinished_([&finished] { finished = true; });
        wallet().answer("list_wallets", kWallets);
        b->deliver("a30", kAutomate, automateParams(), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->automateJson().isEmpty(), false, 5000);
        QCOMPARE(int(b->_logosCoreAboutToUnload_()), int(LogosShutdown::Asynchronous));
        QTRY_VERIFY_WITH_TIMEOUT(finished, 5000);
        QCOMPARE(intents().responds.size(), 1);
        QCOMPARE(intents().responds.at(0).dispatch, QStringLiteral("a30"));
        QCOMPARE(intents().responds.at(0).error, QStringLiteral("cancelled"));
        QCOMPARE(b->automateJson(), QString());
        QCOMPARE(b->approveAutomate("a30", "w", "zxmr_module", "duties", "stagenet", "", "", "none", ""), QStringLiteral("the app is closing"));
        QCOMPARE(wallet().count("grant_automation"), 0);
    }

    // The app closing while the grant is out: the answer is how the grant went, not cancelled for a grant that holds.
    void unloadingDuringTheGrantAnswersHowItWent() {
        start();
        bool finished = false;
        b->_logosCoreSetUnloadFinished_([&finished] { finished = true; });
        wallet().answer("list_wallets", kWallets);
        wallet().answer("automation_status", "{\"ok\":true,\"grants\":[]}");
        b->deliver("a31", kAutomate, automateParams(), "zxmr_backend");
        QTRY_COMPARE_WITH_TIMEOUT(b->automateJson().isEmpty(), false, 5000);
        wallet().answers["grant_automation"] = [this](const QVariantList &) {
            b->_logosCoreAboutToUnload_();
            return granted("duties");
        };
        QCOMPARE(b->approveAutomate("a31", "w", "zxmr_module", "duties", "stagenet", "", "", "none", ""), QString());
        QTRY_VERIFY_WITH_TIMEOUT(finished, 5000);
        QCOMPARE(intents().responds.size(), 1);
        QVERIFY(intents().responds.at(0).ok);
        QCOMPARE(parse(intents().responds.at(0).dataJson).value("module").toString(), QStringLiteral("zxmr_module"));
    }

    // One taken just before, or during, the unload is cancelled, as the others are.
    void anAutomateRequestDuringAnUnloadIsAnsweredCancelled() {
        start();
        wallet().answer("list_wallets", kWallets);
        b->deliver("a32", kAutomate, automateParams(), "zxmr_backend");
        b->_logosCoreAboutToUnload_();
        QTRY_COMPARE_WITH_TIMEOUT(intents().responds.size(), 1, 5000);
        QCOMPARE(intents().responds.at(0).error, QStringLiteral("cancelled"));
        QCOMPARE(b->automateJson(), QString());
        QCOMPARE(wallet().count("grant_automation"), 0);
    }

    // ---- automation (testnet only) ----

    // automation_status() is read on refresh and on each automation_changed event, every grant hot.
    void automationIsReadOnRefreshAndOnItsEvent() {
        start();
        wallet().answer("automation_status", "{\"ok\":true,\"grants\":[{\"wallet\":\"w\",\"module\":\"zxmr_module\",\"scope\":\"duties\","
                                             "\"grantedAt\":1765500000,\"hot\":true,\"open\":true}]}");
        b->refresh();
        const QJsonObject a = parse(b->automationJson());
        QCOMPARE(a.value("supported").toBool(), true);
        QCOMPARE(a.value("grants").toArray().size(), 1);
        QCOMPARE(a.value("grants").toArray().at(0).toObject().value("module").toString(), QStringLiteral("zxmr_module"));
        QVERIFY(wallet().automationChanged);
        wallet().answer("automation_status", "{\"ok\":true,\"grants\":[]}");
        wallet().automationChanged(QStringLiteral("{}"));
        QTRY_COMPARE_WITH_TIMEOUT(parse(b->automationJson()).value("grants").toArray().size(), 0, 5000);
    }

    // What the page says of each grant's end is decided here, from the clock: the label, its state, the date.
    void everyGrantCarriesItsEndLabelAndTheWalletOneLine() {
        start();
        wallet().answer("automation_status", statusOf({heldGrant("zxmr_module", "duties", kNow + 40 * kDay),
                                                       heldGrant("relay_module", "duties", kNow + 2 * kDay),
                                                       heldGrant("forever_module", "duties", 0)}));
        b->refresh();
        const QJsonObject a = parse(b->automationJson());
        QMap<QString, QJsonObject> by;
        for (const QJsonValue &v : a.value("grants").toArray()) by.insert(v.toObject().value("module").toString(), v.toObject().value("end").toObject());
        QCOMPARE(by.value("zxmr_module").value("state").toString(), QStringLiteral("later"));
        QCOMPARE(by.value("zxmr_module").value("text").toString(), QStringLiteral("until 29 Jan 2027"));
        QCOMPARE(by.value("zxmr_module").value("date").toString(), QStringLiteral("29 Jan 2027"));
        QCOMPARE(by.value("relay_module").value("state").toString(), QStringLiteral("urgent"));
        QCOMPARE(by.value("relay_module").value("text").toString(), QStringLiteral("ends in 2 days"));
        QCOMPARE(by.value("forever_module").value("state").toString(), QStringLiteral("none"));
        QCOMPARE(by.value("forever_module").value("text").toString(), QStringLiteral("no end date"));
        // One line for the wallet's title: the most urgent grant, and how many more.
        QCOMPARE(a.value("summaries").toObject().value("w").toObject().value("line").toString(),
                 QStringLiteral("relay_module and 2 more may use it · ends in 2 days"));
        QCOMPARE(a.value("summaries").toObject().value("w").toObject().value("state").toString(), QStringLiteral("urgent"));
        QCOMPARE(a.value("summaries").toObject().value("w").toObject().value("module").toString(), QStringLiteral("relay_module"));
        QCOMPARE(a.value("newEnd").toObject().value("text").toString(), QStringLiteral("until 20 Mar 2027"));
        // The clock moves on, with no new call: the same answer reads differently.
        const int calls = wallet().count("automation_status");
        b->setClock([] { return kNow + 30 * kDay; }, QTimeZone::UTC);
        QCOMPARE(wallet().count("automation_status"), calls);
        const QJsonObject later = parse(b->automationJson());
        QCOMPARE(later.value("grants").toArray().size(), 2);
        QCOMPARE(later.value("expired").toArray().size(), 1);
        QCOMPARE(later.value("expired").toArray().at(0).toObject().value("module").toString(), QStringLiteral("relay_module"));
    }

    // A grant that ended is not hot: it is listed apart as ended, whether the backend has moved it yet or not,
    // and the wallet's line says so.
    void anEndedGrantIsListedAsEndedAndIsNotHot() {
        start();
        // Past its end, still among the grants (the backend has not moved it yet).
        wallet().answer("automation_status", statusOf({heldGrant("zxmr_module", "duties", kNow - 60)}));
        b->refresh();
        QJsonObject a = parse(b->automationJson());
        QCOMPARE(a.value("grants").toArray().size(), 0);
        QCOMPARE(a.value("expired").toArray().size(), 1);
        QJsonObject e = a.value("expired").toArray().at(0).toObject();
        QCOMPARE(e.value("module").toString(), QStringLiteral("zxmr_module"));
        QCOMPARE(e.value("end").toObject().value("state").toString(), QStringLiteral("ended"));
        QCOMPARE(e.value("end").toObject().value("text").toString(), QStringLiteral("ended on 20 Dec 2026"));
        QCOMPARE(a.value("summaries").toObject().value("w").toObject().value("line").toString(), QStringLiteral("zxmr_module's access ended on 20 Dec 2026"));
        QCOMPARE(a.value("summaries").toObject().value("w").toObject().value("state").toString(), QStringLiteral("ended"));
        // As the backend lists it once it has moved it; never twice, never beside a grant renewed since.
        wallet().answer("automation_status", statusOf({}, {heldGrant("zxmr_module", "duties", kNow - 5 * kDay)}));
        b->refresh();
        a = parse(b->automationJson());
        QCOMPARE(a.value("grants").toArray().size(), 0);
        QCOMPARE(a.value("expired").toArray().size(), 1);
        QCOMPARE(a.value("expired").toArray().at(0).toObject().value("end").toObject().value("text").toString(), QStringLiteral("ended on 15 Dec 2026"));
        wallet().answer("automation_status", statusOf({heldGrant("zxmr_module", "duties", kIn90)}, {heldGrant("zxmr_module", "duties", kNow - 5 * kDay)}));
        b->refresh();
        a = parse(b->automationJson());
        QCOMPARE(a.value("grants").toArray().size(), 1);
        QCOMPARE(a.value("expired").toArray().size(), 0);
        // Dismissed at the backend: gone here.
        wallet().answer("automation_status", statusOf({}));
        b->refresh();
        QCOMPARE(parse(b->automationJson()).value("expired").toArray().size(), 0);
        QVERIFY(parse(b->automationJson()).value("summaries").toObject().isEmpty());
    }

    // A backend that knows nothing of ended grants lists none.
    void aBackendWithoutEndedGrantsListsNone() {
        start();
        wallet().answer("automation_status", "{\"ok\":true,\"grants\":[{\"wallet\":\"w\",\"module\":\"zxmr_module\",\"scope\":\"duties\"}]}");
        b->refresh();
        const QJsonObject a = parse(b->automationJson());
        QCOMPARE(a.value("expired").toArray().size(), 0);
        QCOMPARE(a.value("grants").toArray().at(0).toObject().value("end").toObject().value("text").toString(), QStringLiteral("no end date"));
    }

    // A read that fails is not "no grants": the hot badge stays.
    void anUnreadAutomationKeepsTheBadge() {
        start();
        wallet().answer("automation_status", "{\"ok\":true,\"grants\":[{\"wallet\":\"w\",\"module\":\"zxmr_module\",\"scope\":\"duties\",\"hot\":true}]}");
        b->refresh();
        const QString shown = b->automationJson();
        wallet().answer("automation_status", "");
        b->refresh();
        QCOMPARE(b->automationJson(), shown);
        wallet().answer("automation_status", "{\"ok\":false,\"error\":\"busy\"}");
        b->refresh();
        QCOMPARE(b->automationJson(), shown);
    }

    // Granted on the open wallet only, named by the backend's status, with the scope chosen. 90 days is sent
    // as a whole number of seconds from the clock, and only when the date shown is the date granted.
    void automationIsGrantedOnTheOpenWalletForNinetyDays() {
        start();
        wallet().answer("automation_status", "{\"ok\":true,\"grants\":[]}");
        QCOMPARE(b->grantAutomation("zxmr_module", "duties+payouts", "days", kIn90Date), QString());
        const FakeWalletBackend::Call *grant = nullptr;
        for (const FakeWalletBackend::Call &c : wallet().calls) if (c.method == "grant_automation") grant = &c;
        QVERIFY(grant);
        QCOMPARE(grant->args.at(0).toString(),
                 QStringLiteral("{\"expiresAt\":%1,\"module\":\"zxmr_module\",\"scope\":\"duties+payouts\",\"wallet\":\"w\"}").arg(kIn90));
        QVERIFY(wallet().count("automation_status") > 0);
        // A date other than the one it would grant is not granted.
        wallet().calls.clear();
        QCOMPARE(b->grantAutomation("zxmr_module", "duties", "days", "19 Mar 2027"),
                 QStringLiteral("90 days from now ends on 20 Mar 2027, not on 19 Mar 2027: check it again"));
        QCOMPARE(b->grantAutomation("zxmr_module", "duties", "days", ""), QStringLiteral("90 days from now ends on 20 Mar 2027, not on : check it again"));
        QCOMPARE(wallet().count("grant_automation"), 0);
    }

    // No end date is a choice: nothing is sent for it, and no date goes with it.
    void automationCanBeGrantedWithNoEndDate() {
        start();
        wallet().answer("automation_status", "{\"ok\":true,\"grants\":[]}");
        QCOMPARE(b->grantAutomation("zxmr_module", "duties", "none", ""), QString());
        const FakeWalletBackend::Call *grant = nullptr;
        for (const FakeWalletBackend::Call &c : wallet().calls) if (c.method == "grant_automation") grant = &c;
        QCOMPARE(parse(grant->args.at(0).toString()), (QJsonObject{{"wallet", "w"}, {"module", "zxmr_module"}, {"scope", "duties"}}));
        wallet().calls.clear();
        QCOMPARE(b->grantAutomation("zxmr_module", "duties", "none", "20 Mar 2027"), QStringLiteral("this is not what was shown"));
        QCOMPARE(b->grantAutomation("zxmr_module", "duties", "forever", ""), QStringLiteral("the end is 90 days, no end date, or the end it has"));
        QCOMPARE(wallet().count("grant_automation"), 0);
    }

    // Keeping the end it has: granting again replaces the grant and, at the backend, its end time, so the end
    // it has now goes again, as a whole number of seconds, when the date shown is the date it has.
    void grantingAgainCanKeepTheEndAndSendsItAsAnInteger() {
        start();
        wallet().answer("automation_status", "{\"ok\":true,\"grants\":[{\"wallet\":\"w\",\"module\":\"zxmr_module\",\"scope\":\"duties\",\"expiresAt\":4102444800},"
                                             "{\"wallet\":\"w\",\"module\":\"other_module\",\"scope\":\"duties\",\"expiresAt\":1900000000}]}");
        QCOMPARE(b->grantAutomation("zxmr_module", "duties+payouts", "keep", "1 Jan 2100"), QString());
        const FakeWalletBackend::Call *grant = nullptr;
        for (const FakeWalletBackend::Call &c : wallet().calls) if (c.method == "grant_automation") grant = &c;
        QVERIFY(grant);
        const QString raw = grant->args.at(0).toString();
        QCOMPARE(raw, QStringLiteral("{\"expiresAt\":4102444800,\"module\":\"zxmr_module\",\"scope\":\"duties+payouts\",\"wallet\":\"w\"}"));
        // Not another module's end; and a date other than the one it has is not kept.
        wallet().calls.clear();
        QCOMPARE(b->grantAutomation("zxmr_module", "duties", "keep", "2 Jan 2100"), QStringLiteral("its end date is now 1 Jan 2100, not 2 Jan 2100: check it again"));
        QCOMPARE(b->grantAutomation("third_module", "duties", "keep", "1 Jan 2100"), QStringLiteral("this module has no end date to keep"));
        QCOMPARE(wallet().count("grant_automation"), 0);
        // One with no end date has none to keep.
        wallet().answer("automation_status", statusOf({heldGrant("zxmr_module", "duties", 0)}));
        QCOMPARE(b->grantAutomation("zxmr_module", "duties", "keep", ""), QStringLiteral("this module has no end date to keep"));
        QCOMPARE(wallet().count("grant_automation"), 0);
    }

    // An end it cannot read is not a reason to lift it: nothing is granted.
    void grantingAgainWithoutKnowingTheEndGrantsNothing() {
        start();
        wallet().answer("automation_status", "{\"ok\":false,\"error\":\"busy\"}");
        wallet().calls.clear();
        QVERIFY(!b->grantAutomation("zxmr_module", "duties", "keep", "1 Jan 2100").isEmpty());
        QCOMPARE(wallet().count("grant_automation"), 0);
    }

    void automationIsRefusedWithoutAnUnlockedTestWallet() {
        start();
        QCOMPARE(b->grantAutomation("ZXMR module", "duties", "none", ""), QStringLiteral("a module's name, such as zxmr_module"));
        QCOMPARE(b->grantAutomation("zxmr_module", "everything", "none", ""), QStringLiteral("the scope is duties or duties+payouts"));
        wallet().answer("wallet_status", kClosed);
        QCOMPARE(b->grantAutomation("zxmr_module", "duties", "none", ""), QStringLiteral("open the wallet first: only an unlocked wallet can be automated"));
        wallet().answer("wallet_status", "{\"ok\":true,\"state\":\"ready\",\"wallet\":\"w\",\"network\":\"mainnet\"}");
        QCOMPARE(b->grantAutomation("zxmr_module", "duties", "none", ""), QStringLiteral("automation is for test networks only"));
        QCOMPARE(wallet().count("grant_automation"), 0);
        wallet().answer("wallet_status", kOpen);
        wallet().answer("automation_status", "{\"ok\":true,\"grants\":[]}");
        wallet().answer("grant_automation", "{\"ok\":false,\"error\":\"not authorized\"}");
        QCOMPARE(b->grantAutomation("zxmr_module", "duties", "none", ""), QStringLiteral("not authorized"));
    }

    // Revoke names the wallet, and the module or "" for every module on it.
    void automationIsRevoked() {
        start();
        QCOMPARE(b->revokeAutomation("w", "zxmr_module"), QString());
        QCOMPARE(b->revokeAutomation("w", ""), QString());
        QList<QVariantList> args;
        for (const FakeWalletBackend::Call &c : wallet().calls) if (c.method == "revoke_automation") args << c.args;
        QCOMPARE(args, (QList<QVariantList>{{QStringLiteral("w"), QStringLiteral("zxmr_module")}, {QStringLiteral("w"), QString()}}));
        QCOMPARE(b->revokeAutomation("", "zxmr_module"), QStringLiteral("no wallet named"));
        wallet().answer("revoke_automation", "{\"ok\":false,\"error\":\"not authorized\"}");
        QCOMPARE(b->revokeAutomation("w", ""), QStringLiteral("not authorized"));
    }

    // The backend revoked it in memory but could not write that down: said as the answer, and the
    // grant stays listed, hot, marked unsaved, until a save succeeds. What it dropped is passed on.
    void aRevokeThatWasNotSavedIsSaidAndKeepsTheWalletHot() {
        start();
        wallet().answer("revoke_automation", "{\"ok\":true,\"revoked\":[{\"wallet\":\"w\",\"module\":\"zxmr_module\"}],\"cancelled\":[],"
                                             "\"warning\":\"revoked until restart, but automation.json could not be written (disk full)\"}");
        wallet().answer("automation_status", "{\"ok\":true,\"grants\":[],\"unsaved\":[{\"wallet\":\"w\",\"module\":\"zxmr_module\","
                                             "\"scope\":\"duties\",\"hot\":true,\"open\":true}],"
                                             "\"dropped\":[{\"wallet\":\"till\",\"module\":\"zxmr_module\",\"scope\":\"duties\",\"why\":\"another wallet\"}]}");
        const QString said = b->revokeAutomation("w", "zxmr_module");
        QVERIFY2(said.startsWith(QStringLiteral("Revoked for now, but not saved")), qPrintable(said));
        QVERIFY2(said.contains(QStringLiteral("disk full")), qPrintable(said));
        const QJsonObject shown = parse(b->automationJson());
        const QJsonArray grants = shown.value("grants").toArray();
        QCOMPARE(grants.size(), 1);
        QCOMPARE(grants.at(0).toObject().value("module").toString(), QStringLiteral("zxmr_module"));
        QCOMPARE(grants.at(0).toObject().value("unsaved").toBool(), true);
        QCOMPARE(grants.at(0).toObject().value("hot").toBool(), true);
        QCOMPARE(shown.value("dropped").toArray().size(), 1);
        // Revoked again, and written this time: no warning, nothing left listed.
        wallet().answer("revoke_automation", "{\"ok\":true,\"revoked\":[],\"cancelled\":[]}");
        wallet().answer("automation_status", "{\"ok\":true,\"grants\":[],\"unsaved\":[],\"dropped\":[]}");
        QCOMPARE(b->revokeAutomation("w", "zxmr_module"), QString());
        QCOMPARE(parse(b->automationJson()).value("grants").toArray().size(), 0);
    }

    // Built against a backend without automation, the app says so and calls nothing.
    void automationNeedsTheBackendsMethods() {
        struct Without { QString automation_status() { return {}; } };
        static_assert(!canAutomate<Without>, "a backend without grant_automation");
        static_assert(canAutomate<FakeWalletBackend>, "a backend with automation");
        static_assert(CanWatchAutomation<FakeWalletBackend>::value, "a backend with automation_changed");
        static_assert(!CanWatchAutomation<Without>::value, "a backend without automation_changed");
        Without w;
        QVERIFY(!parse(automation::grant(w, QStringLiteral("{}"))).value("ok").toBool());
        QVERIFY(!parse(automation::status(w)).value("ok").toBool());
    }
};

QTEST_GUILESS_MAIN(BackendTest)
#include "backend_test.moc"
