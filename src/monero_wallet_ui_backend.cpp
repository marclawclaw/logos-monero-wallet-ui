#include "monero_wallet_ui_backend.h"

#include <memory>

#include <QByteArray>
#include <QDateTime>
#include <QDebug>
#include <QHash>
#include <QJsonArray>
#include <QJsonDocument>
#include <QRegularExpression>
#include <QStringList>

#include "logos_sdk.h"
#include "qrcodegen.hpp"
#include "backend_ahead.h"
#include "access_end.h"

namespace {
QJsonObject parse(const QString &s) { return QJsonDocument::fromJson(s.toUtf8()).object(); }
QString compact(const QJsonValue &v) {
    if (v.isArray()) return QString::fromUtf8(QJsonDocument(v.toArray()).toJson(QJsonDocument::Compact));
    if (v.isObject()) return QString::fromUtf8(QJsonDocument(v.toObject()).toJson(QJsonDocument::Compact));
    return {};
}
QString stripOk(const QString &reply) { QJsonObject o = parse(reply); o.remove("ok"); return compact(o); }
QString explainSendError(const QString &error) {
    if (!error.contains(QStringLiteral("double spend"), Qt::CaseInsensitive)) return error;
    return error + QStringLiteral("\nThe network rejected this send because its funds were already used. "
                                  "Check Activity and your available balance before trying again.");
}
constexpr int kReadPollMs = 3000;
constexpr int kPendingHistoryPollMs = 15000;
constexpr int kJobPollMs = 750;
constexpr int kSendPollMs = 700;
const QString kIntentsModule = QStringLiteral("intents_module");
constexpr int kIntentsCallMs = 10000;
const QString kUnlock = QStringLiteral("monero.wallet.unlock");
const QString kManage = QStringLiteral("monero.accounts.manage");
const QString kSend = QStringLiteral("monero.wallet.send");
const QString kReview = QStringLiteral("monero.wallet.review_send");
const QString kReceive = QStringLiteral("monero.wallet.receive_address");
const QString kTxKey = QStringLiteral("monero.wallet.tx_key");
const QString kAutomate = QStringLiteral("monero.wallet.automate");
// The typed client of the phi_monero_wallet_backend this app is built against.
using WalletBackendClient = std::decay_t<decltype(std::declval<LogosModules &>().phi_monero_wallet_backend)>;
// An answer whose call failed is sent this many times in all, the wait between growing by this.
constexpr int kAnswerTries = 3;
constexpr int kAnswerRetryMs = 2000;
// A waiting ask's result is read again this often, in case its settled event was lost.
constexpr int kAskPollMs = 15000;
// Unloading waits for each answer, and a send's cancel, at most this long: once each.
constexpr int kUnloadCallMs = 2000;
// What phi_monero_wallet_backend answers about a send it doesn't know: it started over.
const QString kUnknownRequest = QStringLiteral("unknown requestId");
// An open that failed on its password: the person can try again on the same sheet.
bool wrongPassword(const QString &error) {
    static const QRegularExpression re(QStringLiteral("invalid password|wrong password"),
                                       QRegularExpression::CaseInsensitiveOption);
    return re.match(error).hasMatch();
}
// The Send form's rule for an amount in XMR (at most 12 places), and more than zero.
bool xmrAmount(const QString &amt) {
    static const QRegularExpression amount(QStringLiteral("^[0-9]*\\.?[0-9]{1,12}$"));
    static const QRegularExpression nonZero(QStringLiteral("[1-9]"));
    return amount.match(amt).hasMatch() && nonZero.match(amt).hasMatch();
}
// An amount in atomic units, as a decimal string with no leading zeros.
QString atomicNumber(QString a) {
    while (a.size() > 1 && a.startsWith(QLatin1Char('0'))) a.remove(0, 1);
    return a;
}
// An amount xmrAmount() accepts, in atomic units (1 XMR = 1e12), exactly: no floating point.
QString atomicOf(const QString &xmr) {
    const int dot = xmr.indexOf(QLatin1Char('.'));
    const QString whole = dot < 0 ? xmr : xmr.left(dot);
    const QString frac = dot < 0 ? QString() : xmr.mid(dot + 1);
    return atomicNumber(whole + frac.leftJustified(12, QLatin1Char('0')));
}
// The engine's refusals a person can retry on the same sheet: a mistyped password, a wallet busy building.
bool retryable(const QString &error) {
    return wrongPassword(error) || error.contains(QStringLiteral("busy"), Qt::CaseInsensitive);
}
}

void MoneroWalletUiBackend::say(const QString &line) {
    const QString cur = lastError();
    if (cur.isEmpty()) { setLastError(line); return; }
    // The read poll runs every 3 s, so a failure that lasts stacks the same sentence once per
    // tick. Saying it twice adds nothing the first line did not.
    if (cur.split(QLatin1Char('\n')).contains(line)) return;
    setLastError(cur + QLatin1Char('\n') + line);
}

// A poll that answers again takes back the line its failure left.
void MoneroWalletUiBackend::unsay(const QString &context) {
    if (context.isEmpty() || lastError().isEmpty()) return;
    QStringList kept;
    for (const QString &l : lastError().split(QLatin1Char('\n')))
        if (!l.startsWith(context + QStringLiteral(": "))) kept << l;
    setLastError(kept.join(QLatin1Char('\n')));
}

bool MoneroWalletUiBackend::ok(const QString &reply, const QString &context) {
    const QJsonObject o = parse(reply);
    if (o.value("ok").toBool()) { unsay(context); return true; }
    QString e = o.value("error").toString();
    // An empty reply is a call that timed out, not a refusal.
    if (e.isEmpty()) e = reply.trimmed().isEmpty() ? QStringLiteral("the wallet backend did not answer")
                                                   : QStringLiteral("the wallet backend refused the request");
    say(context.isEmpty() ? e : QStringLiteral("%1: %2").arg(context, e));
    return false;
}

// Clear before a user-initiated action, so its outcome is what the error line shows.
void MoneroWalletUiBackend::clearAndRefresh() {
    setLastError({});
    refresh();
}

void MoneroWalletUiBackend::onContextReady() {
    QObject::connect(&m_readPoll, &QTimer::timeout, [this] { readTick(true); });
    QObject::connect(&m_jobPoll, &QTimer::timeout, [this] { pollJob(); });
    // intents_module has given up on the unlock on screen: nobody waits for its answer any more.
    m_unlockExpiry.setSingleShot(true);
    QObject::connect(&m_unlockExpiry, &QTimer::timeout, [this] {
        const QString shown = QString::fromStdString(m_unlocks.shownDispatch());
        const std::vector<std::string> dropped = m_unlocks.expire(QDateTime::currentMSecsSinceEpoch());
        if (dropped.empty()) return;
        qInfo().noquote() << "phi_monero_wallet_ui: monero.wallet.unlock dropped: intents_module gave up on it";
        // Before the PROPs clear, so the view still knows the request its sheet shows.
        emit unlockExpired(shown);
        for (const std::string &d : dropped) m_unlockRequesters.remove(QString::fromStdString(d));
        answerUnlocks({});
        for (const std::string &d : dropped) released(QString::fromStdString(d));
    });
    QObject::connect(&m_sendPoll, &QTimer::timeout, [this] { pollSend(); });
    // intents_module has given up on the share request on screen: nobody waits for its answer any more.
    m_shareExpiry.setSingleShot(true);
    QObject::connect(&m_shareExpiry, &QTimer::timeout, [this] {
        const QString dispatch = m_share.dispatch;
        if (dispatch.isEmpty()) return;
        qInfo().noquote() << "phi_monero_wallet_ui:" << (m_share.kind == AddressShare ? kReceive : kTxKey)
                          << "dropped: intents_module gave up on it";
        emit shareExpired(dispatch);
        clearShare();
        released(dispatch);
    });
    // intents_module has given up on the automate request on screen: nobody waits for its answer any more.
    // Not while a grant is going out: that one is answered with how it went.
    m_automateExpiry.setSingleShot(true);
    QObject::connect(&m_automateExpiry, &QTimer::timeout, [this] {
        const QString dispatch = m_automate.dispatch;
        if (dispatch.isEmpty() || m_granting) return;
        qInfo().noquote() << "phi_monero_wallet_ui:" << kAutomate << "dropped: intents_module gave up on it";
        emit automateExpired(dispatch);
        clearAutomate();
        released(dispatch);
    });
    // Subscribe first, then reconcile; never call out synchronously from an event callback
    // (it runs on the IPC read stack and would block the thread delivering its own reply).
    auto &b = modules().phi_monero_wallet_backend;
    b.onWallet_state_changed([this](QString) { QTimer::singleShot(0, [this] { refresh(); }); });
    b.onSync_progress([this](QString) { QTimer::singleShot(0, [this] { readTick(false); }); });
    b.onBalance_changed([this](QString) { QTimer::singleShot(0, [this] { loadBalances(); }); });
    b.onSend_status_changed([this](QString, QString) { QTimer::singleShot(0, [this] { pollSend(); }); });
    automation::watch(b, [this] { QTimer::singleShot(0, this, [this] { loadAutomation(); }); });
    auto intents = modules().bind_intents(kIntentsModule);
    intents.onSettled([this](QString handle) {
        QTimer::singleShot(0, this, [this, handle] {
            const int kind = m_asks.kindOf(handle.toStdString());
            if (kind >= 0) fetchAsk(kind);
        });
    });
    // intents_module started over (armed again), or went away for good: what it held is gone, and
    // would never settle.
    intents.onSubscriptionStatus([this](logos::SubStatus status, std::uint64_t generation) {
        if (!((status == logos::SubStatus::Armed && generation > 1) || status == logos::SubStatus::Abandoned)) return;
        QTimer::singleShot(0, this, [this] {
            for (int kind : m_asks.restarted()) askChanged(kind);
        });
    });
    QObject::connect(&m_askPoll, &QTimer::timeout, [this] {
        for (int k = 0; k < AskKinds; ++k) fetchAsk(k);
    });
    m_readPoll.start(kReadPollMs);
    refresh();
}

// The read poll's tick, and a sync progress event: one out at a time, as the next would start inside it.
void MoneroWalletUiBackend::readTick(bool all) {
    if (m_unloading) return;
    if (m_ticking) return;
    m_ticking = true;
    loadStatus();
    if (all) loadBalances();
    syncHistoryToHeight();
    // Read only on a refresh otherwise: a busy engine then left Receive without an address.
    if (all && parse(receiveJson()).value("address").toString().isEmpty()) loadReceive();
    // A grant can come or go from outside this app (another custodian, an expiry): the badge follows.
    if (all) loadAutomation();
    m_ticking = false;
}

void MoneroWalletUiBackend::loadStatus() {
    if (m_unloading) return;
    auto &b = modules().phi_monero_wallet_backend;
    const quint64 n = beginRead(StatusRead);
    const QString s = b.wallet_status();
    if (newest(StatusRead, n) && ok(s, "status")) setStatusJson(stripOk(s));
    if (m_unloading) return;  // begun during the call above: no second one
    const quint64 m = beginRead(HealthRead);
    const QString h = b.node_health();
    if (newest(HealthRead, m) && !h.isEmpty()) setNodeHealthJson(stripOk(h));
}

// The daemon this network points at. The RPC password is redacted by the backend to a
// hasPassword flag before it reaches here, so nothing secret lands in a PROP.
void MoneroWalletUiBackend::loadNodeConfig() {
    if (m_unloading) return;
    const quint64 n = beginRead(NodeConfigRead);
    const QString c = modules().phi_monero_wallet_backend.node_config();
    if (newest(NodeConfigRead, n) && !c.isEmpty() && parse(c).value("ok").toBool()) setNodeConfigJson(stripOk(c));
}

void MoneroWalletUiBackend::saveNodeConfig(QString configJson) {
    if (closing("saving the node")) return;
    setLastError({});
    if (!ok(modules().phi_monero_wallet_backend.set_node_config(configJson), "node")) return;
    readsChanged();
    loadNodeConfig();
    loadStatus();
}

void MoneroWalletUiBackend::loadTorUse() {
    if (m_unloading) return;
    const quint64 n = beginRead(TorUseRead);
    const QString t = modules().phi_monero_wallet_backend.tor_use();
    if (newest(TorUseRead, n) && !t.isEmpty() && parse(t).value("ok").toBool()) setTorUseJson(stripOk(t));
}

QString MoneroWalletUiBackend::setTorUse(QString mode) {
    if (closing("storing Use Tor for")) return QStringLiteral("the app is closing");
    const QJsonObject o = parse(modules().phi_monero_wallet_backend.set_tor_use(mode));
    if (!o.value("ok").toBool()) {
        const QString e = o.value("error").toString();
        return e.isEmpty() ? QStringLiteral("The wallet backend did not store the choice.") : e;
    }
    readsChanged();
    loadTorUse();
    loadNodeConfig();
    loadStatus();
    return {};
}

QString MoneroWalletUiBackend::setLocalSends(QString via) {
    if (closing("storing local sends")) return QStringLiteral("the app is closing");
    const QJsonObject o = parse(modules().phi_monero_wallet_backend.set_local_sends(via));
    if (!o.value("ok").toBool()) {
        const QString e = o.value("error").toString();
        return e.isEmpty() ? QStringLiteral("The wallet backend did not store the choice.") : e;
    }
    readsChanged();
    loadTorUse();
    loadStatus();
    return {};
}

// Not on the read poll: with monerod_module absent this costs the node module's 1.5 s bound.
void MoneroWalletUiBackend::refreshLocalNode() {
    if (m_unloading) return;
    const quint64 n = beginRead(LocalNodeRead);
    const QString r = modules().phi_monero_wallet_backend.local_node();
    if (!newest(LocalNodeRead, n)) return;
    setLocalNodeJson(r.isEmpty() ? QStringLiteral("{}") : stripOk(r));
}

// The wallet registry and the network list: what the Wallets screen renders while nothing is open.
void MoneroWalletUiBackend::loadRegistry() {
    if (m_unloading) return;
    auto &b = modules().phi_monero_wallet_backend;
    const quint64 i = beginRead(NetworksRead);
    const QString n = b.list_networks();
    if (newest(NetworksRead, i) && ok(n, "networks")) { QJsonObject o = parse(n); o.remove("ok"); setNetworksJson(compact(o)); }
    if (m_unloading) return;  // begun during the call above: no second one
    const quint64 j = beginRead(WalletsRead);
    const QString w = b.list_wallets();
    if (newest(WalletsRead, j)) setWalletsJson(ok(w, "wallets") ? compact(parse(w).value("wallets")) : QStringLiteral("[]"));
}

void MoneroWalletUiBackend::loadBalances() {
    if (m_unloading) return;
    const QJsonObject st = parse(statusJson());
    const QString state = st.value("state").toString();
    if (state != "ready" && state != "syncing") { setBalancesJson({}); return; }
    const quint64 n = beginRead(BalancesRead);
    const QString r = modules().phi_monero_wallet_backend.balances(0);
    if (!newest(BalancesRead, n)) return;
    const QJsonObject o = parse(r);
    if (o.value("ok").toBool()) { setBalancesJson(stripOk(r)); return; }
    // Unread, not failed: building a transaction holds the engine's wallet lock for ~15 s, and
    // the view already renders an unread balance as an em-dash. Reporting it turned every send
    // into a column of red while the send itself was going fine.
    setBalancesJson({});
    if (!o.value("busy").toBool()) ok(r, "balances");
}

void MoneroWalletUiBackend::loadReceive() {
    if (m_unloading) return;
    const QJsonObject st = parse(statusJson());
    const QString state = st.value("state").toString();
    if (state != "ready" && state != "syncing") {
        setReceiveJson({}); setQrModulesJson({}); setReceiveUri({}); m_lastQrFor.clear();
        return;
    }
    const quint64 n = beginRead(ReceiveRead);
    const QString r = modules().phi_monero_wallet_backend.receive_info(0);
    if (!newest(ReceiveRead, n)) return;
    if (!ok(r, "receive")) { setReceiveJson({}); return; }
    setReceiveJson(stripOk(r));
    publishReceiveSelection();
}

// The QR and the copy target follow the SELECTED subaddress and any requested amount, so a
// merchant can show a per-customer address rather than the account's primary one.
void MoneroWalletUiBackend::publishReceiveSelection() {
    const QJsonObject rc = parse(receiveJson());
    const QJsonArray subs = rc.value("subaddresses").toArray();
    int idx = selectedSubaddress();
    if (idx < 0 || idx >= subs.size()) idx = 0;
    QString addr = rc.value("address").toString();
    if (idx < subs.size()) {
        const QString a = subs.at(idx).toObject().value("address").toString();
        if (!a.isEmpty()) addr = a;
    }
    if (addr.isEmpty()) { setReceiveUri({}); setQrModulesJson({}); m_lastQrFor.clear(); return; }

    // BIP-21 shaped, as monero-wallet-gui and the wallets that read these QRs expect.
    QString uri = QStringLiteral("monero:") + addr;
    if (!m_receiveAmount.isEmpty()) uri += QStringLiteral("?tx_amount=") + m_receiveAmount;
    setReceiveUri(uri);
    if (uri != m_lastQrFor) { m_lastQrFor = uri; setQrModulesJson(qrModulesJson(uri)); }
}

// A module matrix rather than an image: the design system ships no QR control, and
// Basecamp's ui_qml sandbox blocks every URL import, data: URIs included, so the view
// draws the modules itself as rectangles. nayuki's qrcodegen (MIT) is vendored.
QString MoneroWalletUiBackend::qrModulesJson(const QString &text) const {
    using qrcodegen::QrCode;
    const QrCode qr = QrCode::encodeText(text.toUtf8().constData(), QrCode::Ecc::MEDIUM);
    const int n = qr.getSize();
    QString bits;
    bits.reserve(n * n);
    for (int y = 0; y < n; ++y)
        for (int x = 0; x < n; ++x) bits += qr.getModule(x, y) ? QLatin1Char('1') : QLatin1Char('0');
    return QString::fromUtf8(QJsonDocument(QJsonObject{{"size", n}, {"bits", bits}}).toJson(QJsonDocument::Compact));
}

// NB: does NOT clear lastError. It is called from pollJob() right after a job failure is
// recorded, and from event callbacks — clearing here erased the one message the user needed.
// The explicit user-initiated entry points clear it before they act.
void MoneroWalletUiBackend::refresh() {
    if (m_unloading) return;
    setDataLoading(true);
    loadStatus();
    loadRegistry();
    loadNodeConfig();
    loadTorUse();
    loadBalances();
    loadReceive();
    refreshHistory();
    loadAutomation();
    setDataLoading(false);
}

void MoneroWalletUiBackend::refreshHistory() { readHistory(false); }

// Confirmations change with the scanned height, while an outgoing transaction can leave the
// pool or fail without a new block. Re-read on either a new height or a short interval while a
// pending row is visible. A busy engine sends no heights; history() has no timed lock, so skip it.
void MoneroWalletUiBackend::syncHistoryToHeight() {
    if (m_unloading) return;
    const QJsonObject st = parse(statusJson());
    const QString state = st.value("state").toString();
    if (st.value("busy").toBool() || (state != "ready" && state != "syncing")) return;
    const QJsonValue wh = st.value("walletHeight");
    if (!wh.isDouble()) return;
    const bool heightChanged = wh.toVariant().toLongLong() != m_historyHeight;
    const bool pendingDue = m_historyHasPending
        && (!m_historyReadAge.isValid() || m_historyReadAge.elapsed() >= kPendingHistoryPollMs);
    if (heightChanged || pendingDue) readHistory(true);
}

// `quiet` is a re-read nobody asked for: it keeps the rows already on screen rather than blanking
// the tab over a transient unread, and stays off the error line.
void MoneroWalletUiBackend::readHistory(bool quiet) {
    if (m_unloading) return;
    const QJsonObject st = parse(statusJson());
    const QString state = st.value("state").toString();
    if (state != "ready" && state != "syncing") {
        if (!quiet) { setHistoryJson({}); m_historyHeight = -1; m_historyHasPending = false; m_historyReadAge.invalidate(); }
        return;
    }
    const quint64 n = beginRead(HistoryRead);
    const QString r = modules().phi_monero_wallet_backend.history();
    if (!newest(HistoryRead, n)) return;
    if (quiet ? parse(r).value("ok").toBool() : ok(r, "history")) {
        const QString rowsJson = stripOk(r);
        if (rowsJson != historyJson()) setHistoryJson(rowsJson);
        m_historyHasPending = false;
        for (const QJsonValue &row : parse(r).value("rows").toArray()) {
            const QJsonObject tx = row.toObject();
            if (tx.value("pending").toBool() && !tx.value("failed").toBool()) {
                m_historyHasPending = true;
                break;
            }
        }
        m_historyReadAge.restart();
        // Watermarked only on success, so a read that failed is tried again on the next tick.
        m_historyHeight = st.value("walletHeight").toVariant().toLongLong();
    } else if (!quiet) {
        setHistoryJson({});
        m_historyHeight = -1;
        m_historyHasPending = false;
        m_historyReadAge.invalidate();
    }
}

// ---- automation (testnet only) ------------------------------------------------------------
// A custodian lets a module use ONE wallet, while it is open, without a person confirming. The app
// shows every such wallet as hot, with Revoke, and grants only on the wallet the person unlocked.

qint64 MoneroWalletUiBackend::nowSecs() const { return m_clock ? m_clock() : QDateTime::currentSecsSinceEpoch(); }
QTimeZone MoneroWalletUiBackend::zone() const { return m_zone.isValid() ? m_zone : QTimeZone::systemTimeZone(); }
void MoneroWalletUiBackend::setClock(std::function<qint64()> now, const QTimeZone &zone) {
    m_clock = std::move(now);
    m_zone = zone;
    publishAutomation();
}

void MoneroWalletUiBackend::loadAutomation() {
    if (m_unloading) return;
    if constexpr (!canAutomate<WalletBackendClient>) {
        if (automationJson().isEmpty()) setAutomationJson(QStringLiteral("{\"supported\":false,\"grants\":[],\"expired\":[]}"));
        return;
    }
    const quint64 n = beginRead(AutomationRead);
    const QString r = automation::status(modules().phi_monero_wallet_backend);
    if (!newest(AutomationRead, n)) return;
    const QJsonObject o = parse(r);
    // Unread is not "no grants": what is shown stays until a read answers.
    if (o.contains("ok") && !o.value("ok").toBool()) return;
    if (!o.value("grants").isArray()) return;
    m_automationRaw = o;
    publishAutomation();
}

// What the page shows of the grants: the backend's answer, and for each grant what to say of its end,
// read by the clock now. A grant whose end has passed is no grant here either, even if the backend has not
// moved it yet (it admits nothing there): it is listed as ended, never as hot.
void MoneroWalletUiBackend::publishAutomation() {
    if (m_automationRaw.isEmpty()) return;
    const qint64 now = nowSecs();
    const QTimeZone tz = zone();
    auto endOf = [](const QJsonObject &g) { return qint64(g.value("expiresAt").toDouble(0)); };
    auto withEnd = [&](QJsonObject g, qint64 readAt) {
        const access_end::Label l = access_end::labelFor(endOf(g), readAt, tz);
        g.insert("end", QJsonObject{{"state", l.state}, {"text", l.text}, {"date", l.date}});
        return g;
    };
    auto same = [](const QJsonObject &a, const QJsonObject &b) {
        return a.value("wallet") == b.value("wallet") && a.value("module") == b.value("module");
    };
    QJsonArray grants, expired;
    for (const QJsonValue &v : m_automationRaw.value("grants").toArray()) {
        const QJsonObject g = v.toObject();
        if (access_end::inForce(endOf(g), now)) grants.append(withEnd(g, now));
        else expired.append(withEnd(g, endOf(g)));
    }
    // A revoke the backend could not write to disk is still in its file: it comes back at the next
    // start, so it stays listed (and hot) until a write succeeds, marked so the page can say so.
    for (const QJsonValue &v : m_automationRaw.value("unsaved").toArray()) {
        QJsonObject g = v.toObject();
        if (!access_end::inForce(endOf(g), now)) continue;
        g.insert("unsaved", true);
        grants.append(withEnd(g, now));
    }
    for (const QJsonValue &v : m_automationRaw.value("expired").toArray()) {
        const QJsonObject g = v.toObject();
        bool listed = false;
        for (const QJsonValue &e : expired) listed = listed || same(e.toObject(), g);
        // Never beside a grant in force for the same module and wallet (it was renewed since).
        for (const QJsonValue &e : grants) listed = listed || same(e.toObject(), g);
        if (!listed) expired.append(withEnd(g, qMax(now, endOf(g))));
    }
    // One line a wallet, for the title: the grant to look at first.
    QJsonObject summaries;
    QHash<QString, QJsonObject> first;
    QHash<QString, int> count;
    for (const QJsonValue &v : grants) {
        const QJsonObject g = v.toObject();
        const QString w = g.value("wallet").toString();
        count[w] += 1;
        const int u = access_end::urgency(g.value("end").toObject().value("state").toString());
        const bool better = !first.contains(w) || u > access_end::urgency(first[w].value("end").toObject().value("state").toString())
                            || (u == access_end::urgency(first[w].value("end").toObject().value("state").toString())
                                && endOf(g) > 0 && (endOf(first[w]) == 0 || endOf(g) < endOf(first[w])));
        if (better) first[w] = g;
    }
    for (auto it = first.constBegin(); it != first.constEnd(); ++it) {
        const QJsonObject e = it.value().value("end").toObject();
        QString who = it.value().value("module").toString();
        if (count[it.key()] > 1) who += QStringLiteral(" and %1 more").arg(count[it.key()] - 1);
        summaries.insert(it.key(), QJsonObject{{"line", who + QStringLiteral(" may use it · ") + e.value("text").toString()},
                                               {"state", e.value("state").toString()},
                                               {"module", it.value().value("module").toString()}});
    }
    for (const QJsonValue &v : expired) {
        const QJsonObject g = v.toObject();
        const QString w = g.value("wallet").toString();
        if (summaries.contains(w)) continue;
        summaries.insert(w, QJsonObject{{"line", g.value("module").toString() + QStringLiteral("'s access ended on ")
                                                  + g.value("end").toObject().value("date").toString()},
                                        {"state", QStringLiteral("ended")},
                                        {"module", g.value("module").toString()}});
    }
    const QString newDate = access_end::dateText(access_end::defaultEnd(now), tz);
    const QJsonObject published{{"supported", true}, {"grants", grants}, {"expired", expired},
                                {"dropped", m_automationRaw.value("dropped").toArray()},
                                {"newEnd", QJsonObject{{"date", newDate}, {"text", QStringLiteral("until ") + newDate}}},
                                {"summaries", summaries}};
    const QString json = compact(published);
    if (json != automationJson()) setAutomationJson(json);
    // The sheet on screen says what the module holds and when 90 days would end: keep that true.
    if (!m_automate.dispatch.isEmpty()) {
        const QString sheet = automateSheetJson(published);
        if (sheet != automateJson()) setAutomateJson(sheet);
    }
}

QString MoneroWalletUiBackend::automateSheetJson(const QJsonObject &published) const {
    QJsonObject o{{"request", m_automate.dispatch}, {"requester", m_automate.requester}, {"wallet", m_automate.wallet},
                  {"module", m_automate.module}, {"scope", m_automate.scope}, {"purpose", m_automate.purpose},
                  {"held", QString()}};
    const QString newDate = access_end::dateText(access_end::defaultEnd(nowSecs()), zone());
    o.insert("newEnd", QJsonObject{{"date", newDate}, {"text", QStringLiteral("until ") + newDate}});
    for (const QJsonValue &v : published.value("grants").toArray()) {
        const QJsonObject g = v.toObject();
        if (g.value("wallet").toString() != m_automate.wallet || g.value("module").toString() != m_automate.module
            || g.value("unsaved").toBool()) continue;
        o.insert("held", g.value("scope").toString());
        o.insert("heldEnd", g.value("end"));
        // What approveAutomate checks it against: the end's date, or "none".
        o.insert("heldKey", g.value("end").toObject().value("state").toString() == QLatin1String("none")
                                ? QStringLiteral("none") : g.value("end").toObject().value("date").toString());
    }
    for (const QJsonValue &v : published.value("expired").toArray()) {
        const QJsonObject g = v.toObject();
        if (g.value("wallet").toString() == m_automate.wallet && g.value("module").toString() == m_automate.module)
            o.insert("ended", QJsonObject{{"date", g.value("end").toObject().value("date")}});
    }
    return compact(o);
}

QString MoneroWalletUiBackend::grantAutomation(QString module, QString scope, QString end, QString shownEnd) {
    if (closing("granting automation")) return QStringLiteral("the app is closing");
    if constexpr (!canAutomate<WalletBackendClient>) return QStringLiteral("this wallet's backend cannot automate a wallet");
    static const QRegularExpression name(QStringLiteral("^[a-z][a-z0-9_]{0,63}$"));
    module = module.trimmed();
    if (!name.match(module).hasMatch()) return QStringLiteral("a module's name, such as zxmr_module");
    if (scope != QLatin1String("duties") && scope != QLatin1String("duties+payouts"))
        return QStringLiteral("the scope is duties or duties+payouts");
    if (end != QLatin1String("days") && end != QLatin1String("none") && end != QLatin1String("keep"))
        return QStringLiteral("the end is 90 days, no end date, or the end it has");
    loadStatus();
    if (m_unloading) return QStringLiteral("the app is closing");
    const QJsonObject st = parse(statusJson());
    const QString state = st.value("state").toString();
    if (state != QLatin1String("ready") && state != QLatin1String("syncing"))
        return QStringLiteral("open the wallet first: only an unlocked wallet can be automated");
    if (st.value("network").toString() == QLatin1String("mainnet")) return QStringLiteral("automation is for test networks only");
    const QString wallet = st.value("wallet").toString();
    QJsonObject doc{{"wallet", wallet}, {"module", module}, {"scope", scope}};
    // The end is decided here, from one reading of the clock, and the date the sheet showed must be the
    // date that is granted. A whole number of seconds, never a float.
    const qint64 now = nowSecs();
    if (end == QLatin1String("days")) {
        const qint64 until = access_end::defaultEnd(now);
        const QString date = access_end::dateText(until, zone());
        if (date != shownEnd)
            return QStringLiteral("90 days from now ends on %1, not on %2: check it again").arg(date, shownEnd);
        doc.insert("expiresAt", until);
    } else if (end == QLatin1String("none")) {
        if (!shownEnd.isEmpty()) return QStringLiteral("this is not what was shown");
    } else {
        // Keep the end the module has now: the page showed it, and it stays.
        const QJsonObject held = parse(automation::status(modules().phi_monero_wallet_backend));
        if (m_unloading) return QStringLiteral("the app is closing");
        if (!held.value("ok").toBool() || !held.value("grants").isArray())
            return QStringLiteral("the wallet backend did not say when this grant ends, so it was not changed");
        qint64 kept = 0;
        for (const QJsonValue &v : held.value("grants").toArray()) {
            const QJsonObject g = v.toObject();
            if (g.value("wallet").toString() != wallet || g.value("module").toString() != module) continue;
            kept = qint64(g.value("expiresAt").toDouble(0));
        }
        if (kept <= 0 || !access_end::inForce(kept, now)) return QStringLiteral("this module has no end date to keep");
        if (access_end::dateText(kept, zone()) != shownEnd)
            return QStringLiteral("its end date is now %1, not %2: check it again").arg(access_end::dateText(kept, zone()), shownEnd);
        doc.insert("expiresAt", kept);
    }
    const QJsonObject o = parse(automation::grant(modules().phi_monero_wallet_backend, compact(doc)));
    if (!o.value("ok").toBool()) {
        const QString e = o.value("error").toString();
        return e.isEmpty() ? QStringLiteral("the wallet backend did not answer") : e;
    }
    qInfo().noquote() << "phi_monero_wallet_ui: automation granted to" << module << "on" << wallet << "(" + scope + ")";
    loadAutomation();
    return {};
}

QString MoneroWalletUiBackend::revokeAutomation(QString wallet, QString module) {
    if (closing("revoking automation")) return QStringLiteral("the app is closing");
    if constexpr (!canAutomate<WalletBackendClient>) return QStringLiteral("this wallet's backend cannot automate a wallet");
    if (wallet.isEmpty()) return QStringLiteral("no wallet named");
    const QJsonObject o = parse(automation::revoke(modules().phi_monero_wallet_backend, wallet, module.trimmed()));
    if (!o.value("ok").toBool()) {
        const QString e = o.value("error").toString();
        return e.isEmpty() ? QStringLiteral("the wallet backend did not answer") : e;
    }
    loadAutomation();
    // Revoked, but the backend could not write that down: the grant comes back when it restarts.
    // Said as the answer, and the page keeps the wallet hot (loadAutomation lists it as unsaved).
    const QString warning = o.value("warning").toString();
    if (!warning.isEmpty()) {
        qWarning().noquote() << "phi_monero_wallet_ui: automation revoke on" << wallet << "is not saved:" << warning;
        return QStringLiteral("Revoked for now, but not saved: the grant comes back when the wallet backend restarts. "
                              "Revoke again to try saving it. (%1)").arg(warning);
    }
    qInfo().noquote() << "phi_monero_wallet_ui: automation revoked on" << wallet << (module.isEmpty() ? QStringLiteral("(every module)") : module);
    return {};
}

// ---- wallet management -------------------------------------------------------------------

void MoneroWalletUiBackend::setActiveNetwork(QString network) {
    if (closing("switching network")) return;
    setLastError({});
    if (!ok(modules().phi_monero_wallet_backend.set_active_network(network), "network")) return;
    readsChanged();
    refresh();
}

// A lifecycle call answers a job id; the job settles later. Track exactly one at a time.
void MoneroWalletUiBackend::track(const QString &reply, const QString &kind) {
    if (!ok(reply, kind)) return;
    const QString id = parse(reply).value("jobId").toString();
    if (id.isEmpty()) { say(kind + ": no job id returned"); return; }
    m_pendingKind = kind;
    setPendingJobId(id);
    setBusy(true);
    m_jobPoll.start(kJobPollMs);
}

void MoneroWalletUiBackend::pollJob() {
    if (m_unloading) return;
    const QString id = pendingJobId();
    if (id.isEmpty()) { m_jobPoll.stop(); setBusy(false); return; }
    // One read out: the next tick would read again inside this one, and the job would settle twice.
    if (m_jobReading) return;
    m_jobReading = true;
    const QString reply = modules().phi_monero_wallet_backend.job_status(id);
    m_jobReading = false;
    // Settled or replaced meanwhile: the reply is about a job no longer followed. Or the app began
    // closing: nothing follows from it.
    if (pendingJobId() != id || m_unloading) return;
    const QJsonObject st = parse(reply);
    QString state = st.value("state").toString();
    // A refusal, unlike no reply, is final: the backend no longer knows the job (it started
    // over), which never settles. Waiting on it kept every wallet action disabled.
    if (!reply.trimmed().isEmpty() && !st.value("ok").toBool()) state = QStringLiteral("failed");
    if (state != "done" && state != "failed") return;
    m_jobPoll.stop();
    // Settled from what it was, all before refresh() below: a job the person starts in the event loop
    // that spins replaces m_pendingKind and m_pendingName.
    const QString kind = m_pendingKind;
    const QString name = m_pendingName;
    m_pendingName.clear();
    // Its number makes each settle new to the view: two that end alike (a mistyped password twice) set
    // the same text, which a replica doesn't hear, and the second left its sheet waiting. Not the job's
    // id: those start over with phi_monero_wallet_backend.
    QJsonObject last{{"n", ++m_settles}, {"jobId", id}, {"kind", kind}, {"state", state},
                     {"error", st.value("error").toString()}};
    setLastJobJson(compact(last));
    if (state == "failed") say(kind + ": " + st.value("error").toString());
    // The unlock requests waiting on this open hear how it went; any open that opens a wallet
    // answers the one on screen too: ok only for the wallet asked for.
    // A mistyped password answers none of them: they go back on screen with the sheet, which says
    // to try again.
    if (kind == QLatin1String("open")) {
        const bool opened = state == QLatin1String("done");
        const std::string wallet = opened ? name.toStdString() : std::string();
        const std::string shown = m_unlocks.shownDispatch();
        UnlockBook::Answers answers = m_unlocks.jobSettled(id.toStdString(), opened, wallet, state.toStdString(),
                                                           !opened && wrongPassword(st.value("error").toString()));
        if (opened) for (auto &a : m_unlocks.walletOpened(wallet)) answers.push_back(a);
        answerUnlocks(answers);
        if (!m_unlocks.shownDispatch().empty() && m_unlocks.shownDispatch() != shown) {
            qInfo().noquote() << "phi_monero_wallet_ui: monero.wallet.unlock is on screen again: the password was wrong";
            emit unlockRequested(unlockWallet(), unlockRequest());
        }
    }
    setPendingJobId({});
    setBusy(false);
    readsChanged();
    refresh();
}

// A second press of the button that started the job in flight starts nothing: the view's copy of
// busy lags. A second job used to replace the first as the one followed, so the first was never
// heard of again, and the second's failure (a close with no wallet open) read as the outcome.
bool MoneroWalletUiBackend::startJob(const QString &kind, const std::function<QString()> &call) {
    if (closing(kind.toUtf8().constData())) return false;
    if (m_startingJob == kind || (!pendingJobId().isEmpty() && m_pendingKind == kind)) {
        qInfo().noquote() << "phi_monero_wallet_ui:" << kind << "is already running";
        return false;
    }
    setLastError({});
    m_startingJob = kind;
    const QString reply = call();
    m_startingJob.clear();
    if (m_unloading) {
        qInfo().noquote() << "phi_monero_wallet_ui:" << kind << "started as the app closed: not followed";
        return true;
    }
    track(reply, kind);
    return true;
}

void MoneroWalletUiBackend::openWallet(QString name, QString password) {
    const QString before = pendingJobId();
    if (!startJob("open", [&] { return modules().phi_monero_wallet_backend.open_wallet(name, password); })) return;
    const bool started = !pendingJobId().isEmpty() && pendingJobId() != before;
    if (started) m_pendingName = name;
    // The open sent for the wallet another app asked to unlock answers it once it settles; one
    // refused at once answers it now.
    answerUnlocks(m_unlocks.openSent(name.toStdString(), started ? pendingJobId().toStdString() : std::string(),
                                     lastError().isEmpty() ? "the open was refused" : lastError().toStdString()));
}

void MoneroWalletUiBackend::createWallet(QString name, QString password, QString label) {
    startJob("create", [&] { return modules().phi_monero_wallet_backend.create_wallet(name, password, label); });
}

void MoneroWalletUiBackend::restoreFromSeed(QString name, QString password, QString seed, int restoreHeight, QString label) {
    QJsonObject p{{"name", name}, {"password", password}, {"seed", seed},
                  {"restoreHeight", restoreHeight < 0 ? 0 : restoreHeight}, {"label", label}};
    startJob("restore", [&] { return modules().phi_monero_wallet_backend.restore_from_seed(compact(p)); });
}

void MoneroWalletUiBackend::restoreFromKeys(QString name, QString password, QString address, QString viewKey,
                                            QString spendKey, int restoreHeight, QString label) {
    QJsonObject p{{"name", name}, {"password", password}, {"address", address}, {"viewKey", viewKey},
                  {"spendKey", spendKey}, {"restoreHeight", restoreHeight < 0 ? 0 : restoreHeight}, {"label", label}};
    startJob("restore", [&] { return modules().phi_monero_wallet_backend.restore_from_keys(compact(p)); });
}

void MoneroWalletUiBackend::changePassword(QString oldPassword, QString newPassword) {
    startJob("change password", [&] { return modules().phi_monero_wallet_backend.change_password(oldPassword, newPassword); });
}

// Returned, not published: the QML shows it once and drops it.
QString MoneroWalletUiBackend::revealSeed(QString password) {
    if (closing("revealing the seed")) return {};
    setLastError({});
    const QString r = modules().phi_monero_wallet_backend.reveal_seed(password);
    return ok(r, "reveal seed") ? parse(r).value("seed").toString() : QString();
}

QString MoneroWalletUiBackend::revealViewKey(QString password) {
    if (closing("revealing the view key")) return {};
    setLastError({});
    const QString r = modules().phi_monero_wallet_backend.reveal_view_key(password);
    return ok(r, "reveal view key") ? parse(r).value("viewKey").toString() : QString();
}

// The backend settles a forget before it answers, so the job poller sees it done (or failed)
// on its first read and refresh() reloads the wallet list without it.
void MoneroWalletUiBackend::forgetWallet(QString name) {
    startJob("forget", [&] { return modules().phi_monero_wallet_backend.forget_wallet(name); });
}

void MoneroWalletUiBackend::closeWallet() {
    startJob("close", [&] { return modules().phi_monero_wallet_backend.close_wallet(); });
}

// ---- spending ----------------------------------------------------------------------------

void MoneroWalletUiBackend::createSubaddress(QString label) {
    if (closing("creating an address")) return;
    setLastError({});
    const QString r = modules().phi_monero_wallet_backend.create_subaddress(0, label);
    if (!ok(r, "subaddress")) return;
    loadReceive();
    // Select what was just made: the point of creating one is to hand it out.
    const int idx = parse(r).value("index").toInt(-1);
    if (idx >= 0) { setSelectedSubaddress(idx); publishReceiveSelection(); }
}

void MoneroWalletUiBackend::selectSubaddress(int index) {
    setSelectedSubaddress(index < 0 ? 0 : index);
    publishReceiveSelection();
}

void MoneroWalletUiBackend::setReceiveAmount(QString amountXmr) {
    m_receiveAmount = amountXmr.trimmed();
    publishReceiveSelection();
}

void MoneroWalletUiBackend::setSubaddressLabel(int index, QString label) {
    if (closing("labelling an address")) return;
    setLastError({});
    if (ok(modules().phi_monero_wallet_backend.set_subaddress_label(0, index, label), "label")) loadReceive();
}

void MoneroWalletUiBackend::prepareSend(QString sendJson) {
    if (closing("preparing a send")) return;
    // One send on screen. A second Review, sent before the view saw the first's, was refused by
    // the backend ("a send is already in flight"), and that refusal sat under the first.
    if (m_preparing || !sendRequestId().isEmpty()) return;
    setSendError({});
    m_preparing = true;
    ++m_callsOut;  // an unload waits for it, to cancel what it prepares
    const QString r = modules().phi_monero_wallet_backend.prepare_send(sendJson);
    m_preparing = false;
    --m_callsOut;
    const QJsonObject o = parse(r);
    // Prepared as the app closed: nobody can confirm it, and it would hold the backend's one send.
    if (m_unloading) {
        const QString id = o.value("requestId").toString();
        if (o.value("ok").toBool() && !id.isEmpty()) cancelUndecided(id, {});
        finishUnload();
        return;
    }
    if (!o.value("ok").toBool()) { setSendError(o.value("error").toString()); return; }
    m_confirmed.clear();
    setSendRequestId(o.value("requestId").toString());
    setSendStatusJson(QStringLiteral("{\"state\":\"preparing\"}"));
    m_sendPoll.start(kSendPollMs);
}

void MoneroWalletUiBackend::pollSend() {
    if (m_unloading) return;
    const QString id = sendRequestId();
    if (id.isEmpty()) { m_sendPoll.stop(); return; }
    // One read out: an event or the next tick would read again inside this one.
    if (m_sendReading) return;
    m_sendReading = true;
    const QString r = modules().phi_monero_wallet_backend.send_status(id);
    m_sendReading = false;
    // Dismissed, cancelled or replaced meanwhile: the reply is about a send no longer on screen. Or
    // the app began closing, which answered its review.
    if (sendRequestId() != id || m_unloading) return;
    // No reply is not an answer: the next tick asks again. Stopping here left the send on screen
    // as it was, with nothing to say how it ended.
    if (r.trimmed().isEmpty()) return;
    const QJsonObject o = parse(r);
    if (!o.value("ok").toBool()) { sendForgotten(o.value("error").toString()); return; }
    const QString state = o.value("state").toString();
    // A handed-over send that had to be exact is checked before the sheet shows its preview.
    if (state == QLatin1String("previewed") && !m_reviewDispatch.isEmpty() && !m_reviewExact.isEmpty()
        && parse(reviewJson()).value("requestId").toString() == id) {
        const QString why = inexact(o.value("preview").toObject());
        if (!why.isEmpty()) { refuseInexact(id, why); return; }
    }
    setSendStatusJson(stripOk(r));
    if (state == "failed" || state == "unknown") setSendError(explainSendError(o.value("error").toString()));
    // Before the reads below: Done, pressed in the event loop they spin, takes the send off the
    // screen, and it would then be answered cancelled, a payment that went out too.
    answerReview();
    if (state == "sent" || state == "failed" || state == "cancelled" || state == "unknown") {
        m_sendPoll.stop();
        // An unknown outcome may or may not have moved money, so refresh the same as a send:
        // Activity is where the answer will show up.
        if (state == "sent" || state == "unknown") { loadBalances(); refreshHistory(); }
    }
}

// phi_monero_wallet_backend refuses the status of a send it doesn't know: it started over, and the send
// never settles. Keeping it on screen wedged the Send tab: its form stayed hidden and every hand-over
// was refused as busy. One the person confirmed may have gone out: its outcome is unknown, as when
// the engine dies mid-broadcast. One still to be decided never went out: the form comes back.
void MoneroWalletUiBackend::sendForgotten(const QString &error) {
    m_sendPoll.stop();
    QJsonObject st = parse(sendStatusJson());
    const QString was = st.value("state").toString();
    // Settled already: forgetting it now changes nothing about how it went, so it stays as it
    // settled, txids included.
    if (was == "sent" || was == "failed" || was == "cancelled" || was == "unknown") return;
    if (m_confirmed == sendRequestId() || was == QLatin1String("committing")) {
        st.insert("state", QStringLiteral("unknown"));
        st.insert("error", error);
        setSendError({});
        setSendStatusJson(compact(st));
        answerReview();  // before the reads, as in pollSend()
        loadBalances();
        refreshHistory();
        return;
    }
    setSendError(error);
    answerReview();
    setSendRequestId({});
    setSendStatusJson(QStringLiteral("{}"));
    setReviewJson({});
}

void MoneroWalletUiBackend::confirmSend() {
    if (closing("sending")) return;
    const QString id = sendRequestId();
    // Once per send. Send stays up until the view sees the state move on, and a second press was
    // refused ("send is committing, not previewed"), a line that stayed on screen through "Sent".
    if (id.isEmpty() || m_confirmed == id) return;
    m_confirmed = id;
    setSendError({});
    const QString r = modules().phi_monero_wallet_backend.confirm_send(id);
    if (sendRequestId() != id || m_unloading) return;  // dismissed, or the app closing, while the call was out
    const QJsonObject o = parse(r);
    // Refused outright, it can be confirmed again; no reply may have broadcast, and the poll says.
    if (!r.trimmed().isEmpty() && !o.value("ok").toBool()) {
        m_confirmed.clear();
        setSendError(o.value("error").toString());
    }
    m_sendPoll.start(kSendPollMs);
}

void MoneroWalletUiBackend::cancelSend() {
    if (closing("cancelling the send")) return;
    const QString id = sendRequestId();
    if (id.isEmpty()) return;
    const QString r = modules().phi_monero_wallet_backend.cancel_send(id);
    if (sendRequestId() != id || m_unloading) return;  // dismissed, or the app closing, while the call was out
    const QJsonObject o = parse(r);
    if (!o.value("ok").toBool()) {
        // The backend refuses to cancel a broadcast already in progress. Wiping the sheet here
        // would tell the user their transaction was cancelled while it was on its way.
        setSendError(o.value("error").toString());
        m_sendPoll.start(kSendPollMs);
        return;
    }
    dismissSend();
}

// Adopt a send another module prepared, for review here (monero.wallet.review_send). Only a
// send still awaiting a decision is adopted, and never over one already on screen: the sheet
// shows one send, and replacing it would hide what the person was deciding.
// `handedOverBy` is the module that raised the intent. The backend records who called
// prepare_send, and only that module may hand its send over: request ids are sequential, so
// otherwise any app could put another's payment in front of the person under its own name.
// A backend too old to record a requester reports none, and the view says so.
// Answers "" once adopted, or why not: busy, unknown request, not your request.
QString MoneroWalletUiBackend::reviewSend(QString requestId, QString handedOverBy) {
    if (closing("taking a send for review")) return QStringLiteral("closing");
    if (requestId.isEmpty()) return QStringLiteral("unknown request");
    // A prepare_send still out would put its own send over this one as it answers.
    if (m_preparing || !sendRequestId().isEmpty()) return QStringLiteral("busy");
    const QString r = modules().phi_monero_wallet_backend.send_status(requestId);
    // One the person started while the read was out keeps the sheet.
    if (m_preparing || !sendRequestId().isEmpty()) return QStringLiteral("busy");
    if (m_unloading) return QStringLiteral("closing");
    const QJsonObject o = parse(r);
    if (!o.value("ok").toBool()) return QStringLiteral("unknown request");
    const QString state = o.value("state").toString();
    if (state != "preparing" && state != "previewed") return QStringLiteral("unknown request");
    const QString requester = o.value("requester").toString();
    if (!requester.isEmpty() && requester != handedOverBy) return QStringLiteral("not your request");
    // Asked to be exact (takeReview), and already previewed as something else: never shown, and cancelled
    // here, as nobody may confirm it.
    if (state == QLatin1String("previewed")) {
        const QString why = inexact(o.value("preview").toObject());
        if (!why.isEmpty()) {
            const QJsonObject c = parse(modules().phi_monero_wallet_backend.cancel_send(requestId));
            if (!c.value("ok").toBool())
                qWarning().noquote() << "phi_monero_wallet_ui: the inexact send was not cancelled:" << c.value("error").toString();
            return why;
        }
    }
    setSendError({});
    m_confirmed.clear();
    setSendRequestId(requestId);
    setSendStatusJson(stripOk(r));
    m_sendPoll.start(kSendPollMs);
    return {};
}

// Take a settled send off the screen. NOT cancel_send: that is refused on every terminal state
// ("send already sent"), and the refusal used to leave sendRequestId set — which kept the sheet
// up, disabled the address, amount, priority and Review controls, and so wedged the Send tab for
// the rest of the session after one successful broadcast.
void MoneroWalletUiBackend::dismissSend() {
    m_sendPoll.stop();
    setSendRequestId({});
    setSendStatusJson(QStringLiteral("{}"));
    setSendError({});
    answerReview();
    setReviewJson({});
}

bool MoneroWalletUiBackend::addressValid(QString address) {
    if (m_unloading) return false;
    return modules().phi_monero_wallet_backend.address_valid(address);
}

QString MoneroWalletUiBackend::formatXmr(QString atomic) {
    if (m_unloading) return {};
    return modules().phi_monero_wallet_backend.format_xmr(atomic);
}

// ---- intents delivered through intents_module ---------------------------------------------
// The only way this app's intents are answered: the view answers none. Taken at once, acted
// on after this call returns.

QString MoneroWalletUiBackend::deliver(const QString &dispatch, const QString &intent,
                                       const QString &paramsJson, const QString &requester) {
    const QJsonObject params = parse(paramsJson);
    std::function<void()> take;
    if (intent == kManage) {
        // A hand-off: arriving is the request, and Basecamp has brought the app forward.
        qInfo().noquote() << "phi_monero_wallet_ui: monero.accounts.manage for" << requester;
        take = [this, dispatch] {
            respondIntent(kManage, dispatch, true, {}, {});
            emit accountsManageRequested();
        };
    } else if (intent == kUnlock) {
        const QString wallet = params.value("wallet").toString();
        take = [this, dispatch, wallet, requester] { takeUnlock(dispatch, wallet, requester); };
    } else if (intent == kSend) {
        take = [this, dispatch, params, requester] { takeSend(dispatch, params, requester); };
    } else if (intent == kReview) {
        take = [this, dispatch, params, requester] { takeReview(dispatch, params, requester); };
    } else if (intent == kReceive) {
        take = [this, dispatch, params, requester] { takeShare(AddressShare, dispatch, params, requester); };
    } else if (intent == kTxKey) {
        take = [this, dispatch, params, requester] { takeShare(TxKeyShare, dispatch, params, requester); };
    } else if (intent == kAutomate) {
        take = [this, dispatch, params, requester] { takeAutomate(dispatch, params, requester); };
    } else {
        return QStringLiteral("{\"ok\":false}");
    }
    // The unload is done (unloadFinished() called, or Synchronous returned): the host may tear the
    // backend down before anything queued here runs, so an answer might never go out. Refused, so
    // intents_module hears at once that it wasn't taken.
    if (m_unloadFinished) {
        qInfo().noquote() << "phi_monero_wallet_ui: refused" << intent << "for" << requester << "as the app has closed";
        return QStringLiteral("{\"ok\":false}");
    }
    // Taken, during an unload too: intents_module ends a request only on its answer, so a refusal
    // left the requester waiting for intents_module's backstop, to hear timeout instead of cancelled.
    // Held until its answer's call has answered, so an unload waits for it.
    m_held.insert(dispatch);
    // Run in the order they arrived: taking one can read the status, and one run in the event loop
    // that read spins would act before it.
    m_takes.push_back([this, dispatch, intent, requester, take] {
        // Taken as the app began closing, or during the unload: nobody will see it.
        if (m_unloading) {
            qInfo().noquote() << "phi_monero_wallet_ui:" << intent << "for" << requester << "answered cancelled as the app closes";
            respondIntent(intent, dispatch, false, {}, QStringLiteral("cancelled"));
            return;
        }
        take();
    });
    QTimer::singleShot(0, this, [this] { takeNext(); });
    return QStringLiteral("{\"ok\":true}");
}

// One at a time, each from the event loop: one queued while another runs waits for it to return.
// Quitting stops the event loop, so what is left waits for the unload, which answers it cancelled.
void MoneroWalletUiBackend::takeNext() {
    if (m_taking || m_takes.isEmpty()) return;
    m_taking = true;
    m_takes.takeFirst()();
    m_taking = false;
    if (!m_takes.isEmpty()) QTimer::singleShot(0, this, [this] { takeNext(); });
}

// A wallet already open answers at once; otherwise the request waits for the person.
void MoneroWalletUiBackend::takeUnlock(const QString &dispatch, const QString &wallet, const QString &requester) {
    static const QRegularExpression control(QStringLiteral("[\\p{Cc}\\p{Cf}\\p{Zl}\\p{Zp}]"),
                                            QRegularExpression::UseUnicodePropertiesOption);
    if (wallet.isEmpty() || wallet.size() > 256 || wallet.contains(control)) {
        qInfo().noquote() << "phi_monero_wallet_ui: monero.wallet.unlock for" << requester << "names no wallet";
        respondIntent(kUnlock, dispatch, false, {}, QStringLiteral("bad_request"));
        return;
    }
    loadStatus();
    // The app began closing while the status was read.
    if (m_unloading) { respondIntent(kUnlock, dispatch, false, {}, QStringLiteral("cancelled")); return; }
    const QJsonObject st = parse(statusJson());
    const QString state = st.value("state").toString();
    const bool open = state == QLatin1String("ready") || state == QLatin1String("syncing");
    // Nobody is asked to close a wallet for one that is not there.
    if (open && st.value("wallet").toString() != wallet) {
        bool known = false;
        for (const QJsonValue &v : QJsonDocument::fromJson(walletsJson().toUtf8()).array())
            known = known || v.toObject().value("name").toString() == wallet;
        if (!known) {
            qInfo().noquote() << "phi_monero_wallet_ui: monero.wallet.unlock for" << requester << "names a wallet that is not here";
            respondIntent(kUnlock, dispatch, false, {}, QStringLiteral("no such wallet"));
            return;
        }
    }
    // An open running now for the same wallet answers this request too.
    const bool opening = m_pendingKind == QLatin1String("open") && !pendingJobId().isEmpty();
    m_unlockRequesters.insert(dispatch, requester);
    answerUnlocks(m_unlocks.take(dispatch.toStdString(), wallet.toStdString(),
                                 open ? st.value("wallet").toString().toStdString() : std::string(),
                                 opening ? pendingJobId().toStdString() : std::string(),
                                 opening ? m_pendingName.toStdString() : std::string(),
                                 QDateTime::currentMSecsSinceEpoch()));
    if (m_unlocks.shownDispatch() == dispatch.toStdString()) {
        qInfo().noquote() << "phi_monero_wallet_ui: monero.wallet.unlock for" << requester << "is on screen";
        emit unlockRequested(wallet, dispatch);
    } else if (opening && m_pendingName == wallet) {
        qInfo().noquote() << "phi_monero_wallet_ui: monero.wallet.unlock for" << requester << "waits on the open in flight";
    }
}

// The open sheet closed with no open sent for the wallet it showed.
void MoneroWalletUiBackend::dismissUnlock(QString request) {
    answerUnlocks(m_unlocks.dismiss(request.toStdString()));
}

// Sends each answer, then shows what waits on screen, and when intents_module gives up on it.
// A refusal other than cancelled or bad_request reaches the requester as failed, its reason logged.
void MoneroWalletUiBackend::answerUnlocks(const UnlockBook::Answers &answers) {
    for (const auto &a : answers) {
        const QString error = a.error == "failed" ? QString::fromStdString(a.why) : QString::fromStdString(a.error);
        qInfo().noquote() << "phi_monero_wallet_ui: monero.wallet.unlock answered" << (a.ok ? QStringLiteral("ok") : error);
        m_unlockRequesters.remove(QString::fromStdString(a.dispatch));
        respondIntent(kUnlock, QString::fromStdString(a.dispatch), a.ok, {}, error);
    }
    // The request first: the view reads it when the wallet changes.
    setUnlockRequester(m_unlockRequesters.value(QString::fromStdString(m_unlocks.shownDispatch())));
    setUnlockRequest(QString::fromStdString(m_unlocks.shownDispatch()));
    setUnlockWallet(QString::fromStdString(m_unlocks.shownWallet()));
    const qint64 due = m_unlocks.shownDeadline();
    if (due == 0) { m_unlockExpiry.stop(); return; }
    m_unlockExpiry.start(int(qMax<qint64>(0, due - QDateTime::currentMSecsSinceEpoch())));
}

// monero.wallet.send: the Send tab is filled for the person to review and send here; the request
// itself sends nothing. Strings only: a number has already lost the exact amount meant.
void MoneroWalletUiBackend::takeSend(const QString &dispatch, const QJsonObject &params, const QString &requester) {
    static const QRegularExpression space(QStringLiteral("\\s"), QRegularExpression::UseUnicodePropertiesOption);
    static const QRegularExpression amount(QStringLiteral("^[0-9]*\\.?[0-9]{1,12}$"));
    static const QRegularExpression nonZero(QStringLiteral("[1-9]"));
    const QString to = params.value("address").isString() ? params.value("address").toString().trimmed() : QString();
    const QString amt = params.value("amount").isString() ? params.value("amount").toString().trimmed() : QString();
    // The Send form's own rule for an amount (at most 12 places), and more than zero.
    if (to.isEmpty() || to.contains(space) || to.size() > 256 || !amount.match(amt).hasMatch() || !nonZero.match(amt).hasMatch()) {
        qInfo().noquote() << "phi_monero_wallet_ui: monero.wallet.send for" << requester << "is a bad request";
        respondIntent(kSend, dispatch, false, {}, QStringLiteral("bad_request"));
        return;
    }
    loadStatus();
    if (m_unloading) { respondIntent(kSend, dispatch, false, {}, QStringLiteral("cancelled")); return; }
    const QJsonObject st = parse(statusJson());
    const QString state = st.value("state").toString();
    if ((state == QLatin1String("ready") || state == QLatin1String("syncing")) && st.value("watchOnly").toBool()) {
        respondIntent(kSend, dispatch, false, {}, QStringLiteral("view-only wallet"));
        return;
    }
    // Never over a send already on screen.
    if (!sendRequestId().isEmpty()) { respondIntent(kSend, dispatch, false, {}, QStringLiteral("busy")); return; }
    const QJsonObject fill{{"address", to}, {"amount", amt}, {"by", requester},
                           {"at", QDateTime::currentMSecsSinceEpoch()},
                           {"network", parse(networksJson()).value("active").toString()}};
    setSendFillJson(compact(fill));
    qInfo().noquote() << "phi_monero_wallet_ui: monero.wallet.send for" << requester << "fills the Send tab";
    respondIntent(kSend, dispatch, true, {}, {});
}

void MoneroWalletUiBackend::takeSendFill() { setSendFillJson({}); }

// monero.wallet.review_send: a send the requester prepared goes on the sheet for the person to decide.
void MoneroWalletUiBackend::takeReview(const QString &dispatch, const QJsonObject &params, const QString &requester) {
    const QString id = params.value("requestId").isString() ? params.value("requestId").toString().trimmed() : QString();
    if (id.isEmpty()) { respondIntent(kReview, dispatch, false, {}, QStringLiteral("bad_request")); return; }
    // exactAmount: one transaction paying exactly this many XMR to the send's address, the fee on top.
    QString exact;
    if (params.contains("exactAmount")) {
        exact = params.value("exactAmount").isString() ? params.value("exactAmount").toString().trimmed() : QString();
        if (!xmrAmount(exact)) {
            qInfo().noquote() << "phi_monero_wallet_ui: monero.wallet.review_send for" << requester << "is a bad request: exactAmount";
            respondIntent(kReview, dispatch, false, {}, QStringLiteral("bad_request"));
            return;
        }
    }
    loadStatus();
    if (m_unloading) { respondIntent(kReview, dispatch, false, {}, QStringLiteral("cancelled")); return; }
    const QString state = parse(statusJson()).value("state").toString();
    if (state != QLatin1String("ready") && state != QLatin1String("syncing")) {
        respondIntent(kReview, dispatch, false, {}, QStringLiteral("no wallet open"));
        return;
    }
    if (!m_reviewDispatch.isEmpty() || !sendRequestId().isEmpty()) {
        respondIntent(kReview, dispatch, false, {}, QStringLiteral("busy"));
        return;
    }
    m_reviewExact = exact.isEmpty() ? QString() : atomicOf(exact);
    m_reviewExactXmr = exact;
    const QString refusal = reviewSend(id, requester);
    if (m_unloading) { m_reviewExact.clear(); respondIntent(kReview, dispatch, false, {}, QStringLiteral("cancelled")); return; }
    if (!refusal.isEmpty()) {
        m_reviewExact.clear();
        m_reviewExactXmr.clear();
        qInfo().noquote() << "phi_monero_wallet_ui: monero.wallet.review_send for" << requester << "refused:" << refusal;
        respondIntent(kReview, dispatch, false, {}, refusal);
        return;
    }
    m_reviewDispatch = dispatch;
    QJsonObject review{{"requestId", id}, {"requester", requester}};
    if (!exact.isEmpty()) review.insert("exactAmount", exact);
    setReviewJson(compact(review));
    qInfo().noquote() << "phi_monero_wallet_ui: monero.wallet.review_send for" << requester << "is on screen";
    emit reviewRequested();
    answerReview();   // it may have settled already
}

// Once the send under review settles: its txids once broadcast; "cancelled" when the person
// cancels or dismisses it; "unknown" when the broadcast may or may not have gone out; "gone" when
// phi_monero_wallet_backend forgot it before it was confirmed (sendForgotten).
void MoneroWalletUiBackend::answerReview() {
    if (m_reviewDispatch.isEmpty()) return;
    const QString id = parse(reviewJson()).value("requestId").toString();
    const QJsonObject send = parse(sendStatusJson());
    QString st;
    if (sendRequestId().isEmpty() || sendRequestId() != id) st = QStringLiteral("cancelled");
    else if (sendError() == kUnknownRequest) st = QStringLiteral("gone");
    else st = send.value("state").toString();
    if (st.isEmpty() || st == QLatin1String("preparing") || st == QLatin1String("previewed") || st == QLatin1String("committing"))
        return;
    const QString dispatch = m_reviewDispatch;
    m_reviewDispatch.clear();
    m_reviewExact.clear();
    m_reviewExactXmr.clear();
    qInfo().noquote() << "phi_monero_wallet_ui: monero.wallet.review_send answered" << st;
    if (st == QLatin1String("sent"))
        respondIntent(kReview, dispatch, true, compact(QJsonObject{{"requestId", id}, {"txids", send.value("txids").toString()}}), {});
    else if (st == QLatin1String("gone"))
        respondIntent(kReview, dispatch, false, {}, QStringLiteral("the wallet backend no longer knows this send"));
    else if (st == QLatin1String("failed")) {
        const QString e = send.value("error").toString();
        respondIntent(kReview, dispatch, false, {}, e.isEmpty() ? QStringLiteral("failed") : e);
    } else
        respondIntent(kReview, dispatch, false, {}, st);
}

// ---- sharing: monero.wallet.receive_address and monero.wallet.tx_key ------------------------------
// Each hands another module something of the open wallet's, once the person agreed on the share sheet:
// an address, or the key of a transaction it sent. One waits at a time. With no wallet open, or another
// than the one named, it waits for the person to open it; intents_module gives up on it after 10 minutes.

void MoneroWalletUiBackend::takeShare(ShareKind kind, const QString &dispatch, const QJsonObject &params,
                                      const QString &requester) {
    const QString intent = kind == AddressShare ? kReceive : kTxKey;
    auto refuse = [&](const char *why) {
        qInfo().noquote() << "phi_monero_wallet_ui:" << intent << "for" << requester << "is a bad request:" << why;
        respondIntent(intent, dispatch, false, {}, QStringLiteral("bad_request"));
    };
    static const QRegularExpression control(QStringLiteral("\\p{Cc}"), QRegularExpression::UseUnicodePropertiesOption);
    static const QRegularExpression txidHex(QStringLiteral("^[0-9a-fA-F]{64}$"));
    Share share;
    share.kind = kind;
    share.dispatch = dispatch;
    share.requester = requester;
    // Every one optional but the txid; "" names no wallet, as one left out.
    if (params.contains("wallet")) {
        if (!params.value("wallet").isString()) return refuse("wallet is not a string");
        share.wallet = params.value("wallet").toString().trimmed();
        if (share.wallet.size() > 256 || share.wallet.contains(control)) return refuse("wallet");
    }
    if (kind == AddressShare) {
        if (params.contains("label")) {
            if (!params.value("label").isString()) return refuse("label is not a string");
            share.label = params.value("label").toString().trimmed();
            if (share.label.size() > 64 || share.label.contains(control)) return refuse("label");
        }
        if (params.contains("fresh")) {
            if (!params.value("fresh").isBool()) return refuse("fresh is not a bool");
            share.fresh = params.value("fresh").toBool();
        }
        if (params.contains("primary")) {
            if (!params.value("primary").isBool()) return refuse("primary is not a bool");
            share.primary = params.value("primary").toBool();
        }
        // A new address is never the main one.
        if (share.primary && share.fresh) return refuse("primary and fresh together");
    } else {
        share.txid = params.value("txid").isString() ? params.value("txid").toString().trimmed().toLower() : QString();
        if (!txidHex.match(share.txid).hasMatch()) return refuse("txid is not 64 hex characters");
        if constexpr (!canRevealTxKey<WalletBackendClient>) {
            respondIntent(intent, dispatch, false, {}, QStringLiteral("this wallet's backend cannot reveal transaction keys"));
            return;
        }
    }
    if (!m_share.dispatch.isEmpty() || !m_automate.dispatch.isEmpty()) {
        qInfo().noquote() << "phi_monero_wallet_ui:" << intent << "for" << requester << "refused: another request waits for the person";
        respondIntent(intent, dispatch, false, {}, QStringLiteral("busy"));
        return;
    }
    m_share = share;
    setShareJson(compact(QJsonObject{{"request", dispatch}, {"kind", kind == AddressShare ? "address" : "txKey"},
                                     {"requester", requester}, {"wallet", share.wallet}, {"label", share.label},
                                     {"fresh", share.fresh}, {"primary", share.primary}, {"txid", share.txid}}));
    m_shareExpiry.start(int(UnlockBook::kBrokerDeadlineMs));
    qInfo().noquote() << "phi_monero_wallet_ui:" << intent << "for" << requester << "is on screen";
    emit shareRequested(dispatch);
}

QString MoneroWalletUiBackend::shareAddress(QString request, int index) {
    if (closing("sharing an address")) return QStringLiteral("the app is closing");
    const QString gone = QStringLiteral("this request is no longer waiting");
    if (request.isEmpty() || request != m_share.dispatch || m_share.kind != AddressShare) return gone;
    if (m_share.fresh && index >= 0) return QStringLiteral("a new address was asked for");
    if (m_share.primary && index != 0) return QStringLiteral("the main address was asked for");
    loadStatus();
    if (m_unloading) return QStringLiteral("the app is closing");
    if (request != m_share.dispatch) return gone;
    const QJsonObject st = parse(statusJson());
    const QString state = st.value("state").toString();
    if (state != QLatin1String("ready") && state != QLatin1String("syncing")) return QStringLiteral("no wallet is open");
    const QString wallet = st.value("wallet").toString();
    if (!m_share.wallet.isEmpty() && wallet != m_share.wallet) return QStringLiteral("another wallet is open");
    QString address, label;
    int at = index;
    if (index < 0) {
        const QString r = modules().phi_monero_wallet_backend.create_subaddress(0, m_share.label);
        if (m_unloading) return QStringLiteral("the app is closing");
        const QJsonObject o = parse(r);
        if (!o.value("ok").toBool()) {
            const QString e = o.value("error").toString();
            return e.isEmpty() ? QStringLiteral("the wallet backend did not answer") : e;
        }
        address = o.value("address").toString();
        at = o.value("index").toInt(-1);
        label = m_share.label;
        loadReceive();  // the new address in Receive's list
    } else {
        const QJsonObject rc = parse(modules().phi_monero_wallet_backend.receive_info(0));
        if (m_unloading) return QStringLiteral("the app is closing");
        if (!rc.value("ok").toBool()) return QStringLiteral("the wallet backend did not answer");
        for (const QJsonValue &v : rc.value("subaddresses").toArray()) {
            const QJsonObject a = v.toObject();
            if (a.value("index").toInt(-1) == index) { address = a.value("address").toString(); label = a.value("label").toString(); }
        }
        if (address.isEmpty() && index == 0) address = rc.value("address").toString();
        if (address.isEmpty()) return QStringLiteral("this wallet has no such address");
    }
    if (request != m_share.dispatch) return gone;
    if (address.isEmpty() || at < 0) return QStringLiteral("the wallet backend gave no address");
    qInfo().noquote() << "phi_monero_wallet_ui: monero.wallet.receive_address answered with address" << at << "of account 0";
    answerShare(true, QJsonObject{{"address", address}, {"wallet", wallet}, {"network", st.value("network").toString()},
                                  {"accountIndex", 0}, {"addressIndex", at}, {"label", label}}, {});
    return {};
}

// The password goes to phi_monero_wallet_backend, which hands it to the engine to check; it is kept
// nowhere, and the key only goes into the answer.
QString MoneroWalletUiBackend::shareTxKey(QString request, QString password) {
    if (closing("sharing a transaction key")) return QStringLiteral("the app is closing");
    const QString gone = QStringLiteral("this request is no longer waiting");
    if (request.isEmpty() || request != m_share.dispatch || m_share.kind != TxKeyShare) return gone;
    loadStatus();
    if (m_unloading) return QStringLiteral("the app is closing");
    if (request != m_share.dispatch) return gone;
    const QJsonObject st = parse(statusJson());
    const QString state = st.value("state").toString();
    if (state != QLatin1String("ready") && state != QLatin1String("syncing")) return QStringLiteral("no wallet is open");
    const QString wallet = st.value("wallet").toString();
    if (!m_share.wallet.isEmpty() && wallet != m_share.wallet) return QStringLiteral("another wallet is open");
    const QString txid = m_share.txid;
    const QString r = revealTxKey(modules().phi_monero_wallet_backend, password, txid);
    if (m_unloading) return QStringLiteral("the app is closing");
    if (request != m_share.dispatch) return gone;
    if (r.trimmed().isEmpty()) return QStringLiteral("the wallet backend did not answer");
    const QJsonObject o = parse(r);
    if (!o.value("ok").toBool()) {
        QString e = o.value("error").toString();
        if (e.isEmpty()) e = QStringLiteral("the wallet backend refused the request");
        if (retryable(e)) return e;
        qInfo().noquote() << "phi_monero_wallet_ui: monero.wallet.tx_key refused:" << e;
        say(QStringLiteral("transaction key: ") + e);  // the sheet goes with the request
        answerShare(false, {}, e);
        return e;
    }
    // The main key, then one per output for a transaction that paid a subaddress: 32 bytes each.
    static const QRegularExpression keys(QStringLiteral("^([0-9a-fA-F]{64})+$"));
    const QString key = o.value("txKey").toString();
    if (!keys.match(key).hasMatch()) {
        answerShare(false, {}, QStringLiteral("the wallet backend gave no transaction key"));
        return QStringLiteral("the wallet backend gave no transaction key");
    }
    qInfo().noquote() << "phi_monero_wallet_ui: monero.wallet.tx_key answered for" << txid;
    answerShare(true, QJsonObject{{"txid", txid}, {"txKey", key.toLower()}, {"wallet", wallet}}, {});
    return {};
}

void MoneroWalletUiBackend::dismissShare(QString request) {
    if (request.isEmpty() || request != m_share.dispatch) return;
    qInfo().noquote() << "phi_monero_wallet_ui:" << (m_share.kind == AddressShare ? kReceive : kTxKey) << "declined";
    answerShare(false, {}, QStringLiteral("cancelled"));
}

void MoneroWalletUiBackend::answerShare(bool ok, const QJsonObject &data, const QString &error) {
    const QString dispatch = m_share.dispatch;
    const QString intent = m_share.kind == AddressShare ? kReceive : kTxKey;
    if (dispatch.isEmpty()) return;
    clearShare();
    respondIntent(intent, dispatch, ok, ok ? compact(data) : QString(), error);
}

void MoneroWalletUiBackend::clearShare() {
    m_share = Share();
    m_shareExpiry.stop();
    setShareJson({});
}

// ---- monero.wallet.automate ------------------------------------------------------------------------
// A module asks the person to let it use one wallet (testnet only). The request is held on a review sheet
// that shows what Logos says about who asks and what was asked; nothing is granted until approveAutomate,
// which grants exactly what that sheet showed. One waits at a time. With the wallet closed, or another
// open, the view takes the person to its password prompt first; intents_module gives up after 10 minutes.

void MoneroWalletUiBackend::takeAutomate(const QString &dispatch, const QJsonObject &params, const QString &requester) {
    auto refuse = [&](const char *why) {
        qInfo().noquote() << "phi_monero_wallet_ui:" << kAutomate << "for" << requester << "is a bad request:" << why;
        respondIntent(kAutomate, dispatch, false, {}, QStringLiteral("bad_request"));
    };
    auto fail = [&](const QString &why) {
        qInfo().noquote() << "phi_monero_wallet_ui:" << kAutomate << "for" << requester << "refused:" << why;
        respondIntent(kAutomate, dispatch, false, {}, why);
    };
    // Control characters, and the format ones (zero-width, bidirectional) and line and paragraph
    // separators that make a line read as another than it is.
    static const QRegularExpression control(QStringLiteral("[\\p{Cc}\\p{Cf}\\p{Zl}\\p{Zp}]"),
                                            QRegularExpression::UseUnicodePropertiesOption);
    static const QRegularExpression moduleName(QRegularExpression::anchoredPattern(QStringLiteral("[a-z][a-z0-9_]{0,63}")));
    // Strings exactly as given: what is shown is what is granted.
    if (!params.value("wallet").isString()) return refuse("wallet is not a string");
    if (!params.value("module").isString()) return refuse("module is not a string");
    if (!params.value("scope").isString()) return refuse("scope is not a string");
    const QString wallet = params.value("wallet").toString();
    const QString module = params.value("module").toString();
    const QString scope = params.value("scope").toString();
    if (wallet.isEmpty() || wallet.size() > 256 || wallet.contains(control)) return refuse("wallet");
    if (!moduleName.match(module).hasMatch()) return refuse("module is not a module name");
    if (scope != QLatin1String("duties") && scope != QLatin1String("duties+payouts")) return refuse("scope");
    QString purpose;
    if (params.contains("purpose")) {
        if (!params.value("purpose").isString()) return refuse("purpose is not a string");
        purpose = params.value("purpose").toString().trimmed();
        if (purpose.toUcs4().size() > 256 || purpose.contains(control)) return refuse("purpose");
    }
    if constexpr (!canAutomate<WalletBackendClient>) {
        fail(QStringLiteral("this wallet's backend cannot automate a wallet"));
        return;
    }
    if (!m_automate.dispatch.isEmpty() || !m_share.dispatch.isEmpty() || !m_unlocks.shownDispatch().empty()) {
        fail(QStringLiteral("busy"));
        return;
    }
    loadStatus();
    if (m_unloading) { respondIntent(kAutomate, dispatch, false, {}, QStringLiteral("cancelled")); return; }
    const QJsonObject st = parse(statusJson());
    const QString state = st.value("state").toString();
    const bool open = state == QLatin1String("ready") || state == QLatin1String("syncing");
    // The network the wallet is on: the open one's, else the registry's, which for a wallet never opened
    // is the network the open will use (the active one).
    QString network;
    if (open && st.value("wallet").toString() == wallet) {
        network = st.value("network").toString();
    } else {
        const QString r = modules().phi_monero_wallet_backend.list_wallets();
        if (m_unloading) { respondIntent(kAutomate, dispatch, false, {}, QStringLiteral("cancelled")); return; }
        const QJsonObject o = parse(r);
        if (!o.value("ok").toBool()) { fail(QStringLiteral("the wallet backend did not answer")); return; }
        bool known = false;
        for (const QJsonValue &v : o.value("wallets").toArray()) {
            const QJsonObject w = v.toObject();
            if (w.value("name").toString() != wallet) continue;
            known = true;
            network = w.value("network").toString();
        }
        if (!known) return refuse("no such wallet");
        if (network.isEmpty()) network = st.value("activeNetwork").toString();
        if (network.isEmpty()) network = parse(networksJson()).value("active").toString();
    }
    if (network == QLatin1String("mainnet")) return refuse("automation is for test networks only");
    if (network.isEmpty()) { fail(QStringLiteral("the wallet's network is not known")); return; }
    // What the module holds now, for the sheet to show.
    loadAutomation();
    if (m_unloading) { respondIntent(kAutomate, dispatch, false, {}, QStringLiteral("cancelled")); return; }
    // Taken while this ran.
    if (!m_automate.dispatch.isEmpty() || !m_share.dispatch.isEmpty() || !m_unlocks.shownDispatch().empty()) {
        fail(QStringLiteral("busy"));
        return;
    }
    m_automate = Automate{dispatch, requester, wallet, module, scope, purpose};
    setAutomateJson(automateSheetJson(parse(automationJson())));
    m_automateExpiry.start(int(UnlockBook::kBrokerDeadlineMs));
    qInfo().noquote() << "phi_monero_wallet_ui:" << kAutomate << "for" << requester << "is on screen: module" << module
                      << "on" << wallet << "(" + scope + ")";
    emit automateRequested(dispatch);
}

// Grants exactly what the review sheet showed, if the open wallet, its network and what the module holds
// are still that. A refusal that the person can't fix leaves the request waiting; one that ends it
// answers the requester, and says why on the page.
QString MoneroWalletUiBackend::approveAutomate(QString request, QString wallet, QString module, QString scope,
                                               QString network, QString held, QString heldEnd, QString end,
                                               QString newEnd) {
    if (closing("granting automation")) return QStringLiteral("the app is closing");
    const QString gone = QStringLiteral("this request is no longer waiting");
    if (request.isEmpty() || request != m_automate.dispatch) return gone;
    // The close of an answer already out for this request, or a second press.
    if (m_granting) return QStringLiteral("this is being granted");
    if (wallet != m_automate.wallet || module != m_automate.module || scope != m_automate.scope)
        return QStringLiteral("this is not what was asked");
    if (end != QLatin1String("days") && end != QLatin1String("none")) return QStringLiteral("this is not what was shown");
    if (end == QLatin1String("none") && !newEnd.isEmpty()) return QStringLiteral("this is not what was shown");
    auto refuseEnd = [&](const QString &why) {
        qInfo().noquote() << "phi_monero_wallet_ui:" << kAutomate << "not granted:" << why;
        return why;
    };
    auto end_ = [&](const QString &answer, const QString &why) {
        qInfo().noquote() << "phi_monero_wallet_ui:" << kAutomate << "refused:" << why;
        say(QStringLiteral("automation: ") + why);  // the sheet goes with the request
        answerAutomate(false, {}, answer);
        return why;
    };
    if constexpr (!canAutomate<WalletBackendClient>) {
        return end_(QStringLiteral("failed"), QStringLiteral("this wallet's backend cannot automate a wallet"));
    }
    loadStatus();
    if (m_unloading) return QStringLiteral("the app is closing");
    if (request != m_automate.dispatch) return gone;
    const QJsonObject st = parse(statusJson());
    const QString state = st.value("state").toString();
    if (state != QLatin1String("ready") && state != QLatin1String("syncing")) return QStringLiteral("no wallet is open");
    if (st.value("wallet").toString() != m_automate.wallet) return QStringLiteral("another wallet is open");
    const QString openNetwork = st.value("network").toString();
    if (openNetwork == QLatin1String("mainnet"))
        return end_(QStringLiteral("bad_request"), QStringLiteral("automation is for test networks only"));
    if (openNetwork.isEmpty() || openNetwork != network) return QStringLiteral("the wallet's network is not the one shown");
    // What the module holds now, read again: the sheet may have shown it a moment ago.
    const QJsonObject status = parse(automation::status(modules().phi_monero_wallet_backend));
    if (m_unloading) return QStringLiteral("the app is closing");
    if (request != m_automate.dispatch) return gone;
    if (!status.value("ok").toBool() || !status.value("grants").isArray()) return QStringLiteral("the wallet backend did not answer");
    const qint64 now = nowSecs();
    const QTimeZone tz = zone();
    QString holds;
    qint64 holdsEnd = 0;
    for (const QJsonValue &v : status.value("grants").toArray()) {
        const QJsonObject g = v.toObject();
        if (g.value("wallet").toString() != m_automate.wallet || g.value("module").toString() != m_automate.module) continue;
        // One that has run out holds nothing (it admits nothing; the sheet showed it as ended).
        if (!access_end::inForce(qint64(g.value("expiresAt").toDouble(0)), now)) continue;
        holds = g.value("scope").toString();
        holdsEnd = qint64(g.value("expiresAt").toDouble(0));
    }
    // What it holds, scope and end, is what the sheet said: the end is part of what the person approves.
    const QString holdsEndText = holds.isEmpty() ? QString() : holdsEnd > 0 ? access_end::dateText(holdsEnd, tz) : QStringLiteral("none");
    if (holds != held || holdsEndText != heldEnd) {
        loadAutomation();
        return QStringLiteral("what this module holds changed while you looked: check it again");
    }
    QJsonObject doc{{"wallet", m_automate.wallet}, {"module", m_automate.module}, {"scope", m_automate.scope}};
    // The end is read at this press, from one reading of the clock; the date the sheet showed beside "90 days"
    // is the date that is granted, or nothing is. Raised again for a module that holds the wallet, this is a
    // renewal: it is always granted afresh, from now, whatever end the grant had (none included), and never wider
    // than asked: the scope in the document is the one asked and shown.
    qint64 until = 0;
    if (end == QLatin1String("days")) {
        until = access_end::defaultEnd(now);
        const QString date = access_end::dateText(until, tz);
        if (date != newEnd) {
            loadAutomation();
            publishAutomation();
            return refuseEnd(QStringLiteral("90 days from now ends on %1, not on %2: check it again").arg(date, newEnd));
        }
        doc.insert("expiresAt", until);
    }
    // The unload waits for this answer, rather than saying cancelled for a grant that went through.
    m_granting = true;
    const QString reply = automation::grant(modules().phi_monero_wallet_backend, compact(doc));
    m_granting = false;
    const QJsonObject g = parse(reply);
    if (!g.value("ok").toBool()) {
        QString e = g.value("error").toString();
        if (e.isEmpty()) e = QStringLiteral("the wallet backend did not answer, so this may have been granted: check Settings");
        loadAutomation();
        return end_(QStringLiteral("failed"), e);
    }
    // The answer says what the backend recorded; only that exactly is reported as granted.
    const QJsonObject granted = g.value("grant").toObject();
    const qint64 recorded = qint64(granted.value("expiresAt").toDouble(0));
    if (granted.value("wallet").toString() != m_automate.wallet || granted.value("module").toString() != m_automate.module
        || granted.value("scope").toString() != m_automate.scope || recorded != until) {
        loadAutomation();
        return end_(QStringLiteral("failed"), QStringLiteral("the wallet backend did not confirm what was shown: check Settings"));
    }
    const QJsonObject done{{"wallet", m_automate.wallet}, {"module", m_automate.module}, {"scope", m_automate.scope},
                           {"network", openNetwork}, {"expiresAt", until > 0 ? QJsonValue(until) : QJsonValue(QJsonValue::Null)}};
    qInfo().noquote() << "phi_monero_wallet_ui: automation granted to" << m_automate.module << "on" << m_automate.wallet
                      << "(" + m_automate.scope + ")" << (until > 0 ? "until " + access_end::dateText(until, tz) : QStringLiteral("with no end date"));
    loadAutomation();
    answerAutomate(true, done, {});
    return {};
}

void MoneroWalletUiBackend::declineAutomate(QString request) {
    if (request.isEmpty() || request != m_automate.dispatch || m_granting) return;
    qInfo().noquote() << "phi_monero_wallet_ui:" << kAutomate << "declined";
    answerAutomate(false, {}, QStringLiteral("cancelled"));
}

// The prompt for the wallet's password went away. It also goes away when the wallet opened.
void MoneroWalletUiBackend::dismissAutomateOpen(QString request) {
    if (request.isEmpty() || request != m_automate.dispatch || m_granting) return;
    // An open running for the wallet asked for is the prompt's answer; one for another wallet is not.
    if (m_pendingKind == QLatin1String("open") && !pendingJobId().isEmpty() && m_pendingName == m_automate.wallet) return;
    loadStatus();
    if (m_unloading || request != m_automate.dispatch) return;
    const QJsonObject st = parse(statusJson());
    const QString state = st.value("state").toString();
    if ((state == QLatin1String("ready") || state == QLatin1String("syncing")) && st.value("wallet").toString() == m_automate.wallet) return;
    qInfo().noquote() << "phi_monero_wallet_ui:" << kAutomate << "declined at the password prompt";
    answerAutomate(false, {}, QStringLiteral("cancelled"));
}

void MoneroWalletUiBackend::answerAutomate(bool ok, const QJsonObject &data, const QString &error) {
    const QString dispatch = m_automate.dispatch;
    if (dispatch.isEmpty()) return;
    clearAutomate();
    respondIntent(kAutomate, dispatch, ok, ok ? compact(data) : QString(), error);
}

void MoneroWalletUiBackend::clearAutomate() {
    m_automate = Automate();
    m_automateExpiry.stop();
    setAutomateJson({});
}

// Why a preview isn't what an exact review asked for: one transaction, paying exactly m_reviewExact to
// the send's address (the fee comes on top, as it always does here). "" when it is, or none was asked.
// phi_monero_wallet_backend builds with wallet2's create_transactions_2, which splits a payment it can't
// fit in one transaction; the amount itself it never changes, but the check doesn't rely on that.
QString MoneroWalletUiBackend::inexact(const QJsonObject &preview) const {
    if (m_reviewExact.isEmpty()) return {};
    const int txCount = preview.value("txCount").toInt(1);
    if (txCount != 1)
        return QStringLiteral("it needs %1 transactions, and one paying exactly %2 XMR was asked for").arg(txCount).arg(m_reviewExactXmr);
    const QString amount = atomicNumber(preview.value("amount").toString());
    if (amount != m_reviewExact) {
        const QString pays = preview.value("amountXmr").toString();
        return QStringLiteral("it pays %1 XMR, not exactly the %2 XMR asked for").arg(pays.isEmpty() ? amount + QStringLiteral(" atomic units") : pays, m_reviewExactXmr);
    }
    return {};
}

// An exact review whose preview turned out otherwise: off the sheet before the person could confirm it,
// answered failed, and cancelled at phi_monero_wallet_backend, as nobody may confirm it.
void MoneroWalletUiBackend::refuseInexact(const QString &id, const QString &why) {
    m_sendPoll.stop();
    const QString dispatch = m_reviewDispatch;
    const QString requester = parse(reviewJson()).value("requester").toString();
    m_reviewDispatch.clear();
    m_reviewExact.clear();
    m_reviewExactXmr.clear();
    setSendRequestId({});
    setSendStatusJson(QStringLiteral("{}"));
    setReviewJson({});
    setSendError(QStringLiteral("A payment %1 prepared was not shown: %2.").arg(requester.isEmpty() ? QStringLiteral("another app") : requester, why));
    qInfo().noquote() << "phi_monero_wallet_ui: monero.wallet.review_send refused:" << why;
    respondIntent(kReview, dispatch, false, {}, why);
    const QJsonObject c = parse(modules().phi_monero_wallet_backend.cancel_send(id));
    if (!c.value("ok").toBool())
        qWarning().noquote() << "phi_monero_wallet_ui: the inexact send was not cancelled:" << c.value("error").toString();
}

// intents_module passes a provider's cancelled, bad_request and failed on, and turns any other
// error into failed, with no data: the reason is logged here instead.
void MoneroWalletUiBackend::respondIntent(const QString &intent, const QString &dispatch, bool ok,
                                          const QString &dataJson, const QString &error) {
    if (dispatch.isEmpty() || !isContextReady()) {
        qWarning().noquote() << "phi_monero_wallet_ui: no intents_module to answer" << intent << dispatch << "to";
        released(dispatch);
        return;
    }
    QString code = error;
    if (!ok && code != QLatin1String("cancelled") && code != QLatin1String("bad_request")) {
        qInfo().noquote() << "phi_monero_wallet_ui: answered failed:" << error;
        code = QStringLiteral("failed");
    }
    sendAnswer({intent, dispatch, ok, dataJson.isEmpty() ? QStringLiteral("{}") : dataJson, ok ? QString() : code}, 1);
}

// An answer often reports what already happened (an open, a broadcast), so one whose call failed
// is sent again, kAnswerTries in all. A repeat is safe: intents_module drops an answer it no longer
// waits for. That refusal is final: its deadline passed, or the asker withdrew. During an unload an
// answer has kUnloadCallMs and one try; a retry already waiting goes out as that try. The delivery
// is released once the answer is settled, either way.
void MoneroWalletUiBackend::sendAnswer(const Answer &a, int attempt) {
    if (!isContextReady()) { released(a.dispatch); return; }
    modules().bind_intents(kIntentsModule).respondAsyncResult(a.dispatch, a.ok, a.dataJson, a.error,
        [this, a, attempt](logos::AsyncResult<QString> reply) {
            QTimer::singleShot(0, this, [this, a, attempt, reply] {
                const QJsonObject r = parse(reply.value);
                if (reply.ok() && r.value("ok").toBool()) { released(a.dispatch); return; }
                const QString what = QStringLiteral("%1 %2 (%3)").arg(a.intent, a.dispatch,
                                                                    a.ok ? QStringLiteral("ok") : a.error);
                if (reply.ok() && r.contains("ok")) {
                    qWarning().noquote() << "phi_monero_wallet_ui: intents_module refused the answer to" << what << "(it no longer waits for it)";
                    released(a.dispatch);
                    return;
                }
                const QString why = reply.ok() ? QStringLiteral("no answer")
                                               : QString::fromStdString(reply.error.code + ": " + reply.error.message);
                if (attempt >= kAnswerTries || m_unloading) {
                    qWarning().noquote() << "phi_monero_wallet_ui: gave up on the answer to" << what << "after" << attempt
                                         << (attempt == 1 ? "try:" : "tries:") << why;
                    released(a.dispatch);
                    return;
                }
                qWarning().noquote() << "phi_monero_wallet_ui: the answer to" << what << "did not reach intents_module (" + why + "), sending it again";
                QTimer::singleShot(kAnswerRetryMs * attempt, this, [this, a, attempt] { sendAnswer(a, attempt + 1); });
            });
        },
        Timeout(m_unloading ? kUnloadCallMs : kIntentsCallMs));
}

void MoneroWalletUiBackend::released(const QString &dispatch) {
    m_held.remove(dispatch);
    finishUnload();
}

bool MoneroWalletUiBackend::finishUnload() {
    if (!m_unloading || m_unloadFinished || !m_held.isEmpty() || m_callsOut > 0) return m_unloadFinished;
    m_unloadFinished = true;
    unloadFinished();
    return true;
}

bool MoneroWalletUiBackend::closing(const char *what) const {
    if (m_unloading) qInfo().noquote() << "phi_monero_wallet_ui:" << what << "not started: the app is closing";
    return m_unloading;
}

// ---- asks, through intents_module ------------------------------------------------------------
//
// Each ask goes to the app that provides its intent, which the person may first have to pick or
// open. Only the newest ask of a kind counts: a newer one withdraws the older, and a late answer
// to the older is dropped. Every ask ends once, as refused, ok, error or cancelled.

void MoneroWalletUiBackend::askNodeConfigure(QString network) {
    ask(NodeAsk, QStringLiteral("monero.node.configure"), {{"network", network}});
}

void MoneroWalletUiBackend::askTorManage() {
    ask(TorAsk, QStringLiteral("tor.manage"), {});
}

void MoneroWalletUiBackend::ask(AskKind kind, const QString &intent, const QJsonObject &params) {
    if (closing(intent.toUtf8().constData())) return;
    std::vector<AskBook::Withdraw> older;
    const int n = m_asks.ask(kind, {}, older);
    withdraw(older);
    // No intents_module to ask yet: it ends as unavailable.
    if (!isContextReady()) m_asks.unsent(kind, n);
    askChanged(kind);
    if (m_asks.at(kind).state != "asking") return;
    // An unload waits for the reply, to withdraw what intents_module took meanwhile.
    ++m_callsOut;
    modules().bind_intents(kIntentsModule).requestAsyncResult(intent, compact(params),
        [this, kind, n](logos::AsyncResult<QString> reply) {
            QTimer::singleShot(0, this, [this, kind, n, reply] {
                const QJsonObject r = parse(reply.value);
                std::vector<AskBook::Withdraw> late;
                const bool changed = m_asks.requested(kind, n, reply.ok(), r.value("ok").toBool(),
                                                      r.value("handle").toString().toStdString(),
                                                      r.value("receipt").toString().toStdString(),
                                                      r.value("error").toString().toStdString(), late);
                withdraw(late);  // replaced, or the backend unloading, while intents_module took it
                callBack();
                if (!changed) return;
                askChanged(kind);
                if (m_asks.at(kind).state != "waiting") return;
                if (!m_askPoll.isActive()) m_askPoll.start(kAskPollMs);
                fetchAsk(kind);  // it may have settled before this reply
            });
        },
        Timeout(kIntentsCallMs));
}

void MoneroWalletUiBackend::fetchAsk(int kind) {
    const AskBook::Ask &a = m_asks.at(kind);
    if (a.state != "waiting" || !isContextReady() || m_asks.closed()) return;
    const int n = a.n;
    modules().bind_intents(kIntentsModule).resultAsyncResult(QString::fromStdString(a.handle), QString::fromStdString(a.receipt),
        [this, kind, n](logos::AsyncResult<QString> reply) {
            QTimer::singleShot(0, this, [this, kind, n, reply] {
                if (!reply.ok()) return;  // read again on the next poll
                const QJsonObject r = parse(reply.value);
                bool changed = false;
                // unknown_handle: intents_module started over, or dropped the result.
                if (!r.value("ok").toBool()) changed = m_asks.forgotten(kind, n);
                else if (r.value("state").toString() == QLatin1String("settled")) {
                    const QJsonObject result = r.value("result").toObject();
                    changed = m_asks.settled(kind, n, result.value("ok").toBool(),
                                             result.value("error").toString().toStdString());
                }
                if (changed) askChanged(kind);
            });
        },
        Timeout(kIntentsCallMs));
}

// Publishes the kind's ask; once it ends, what follows from it.
void MoneroWalletUiBackend::askChanged(int kind) {
    const AskBook::Ask &a = m_asks.at(kind);
    QJsonObject o{{"n", a.n}, {"state", QString::fromStdString(a.state)}};
    if (!a.error.empty()) o.insert("error", QString::fromStdString(a.error));
    const QString json = compact(o);
    if (kind == NodeAsk) setNodeAskJson(json);
    else if (kind == TorAsk) setTorAskJson(json);
    if (!m_asks.waiting()) m_askPoll.stop();
    // The node the Monero Node app may have started or switched.
    if (kind == NodeAsk && a.state == "ok") refreshLocalNode();
}

// intents_module drops the requests, and any answer their providers still send.
// An unload waits for the withdrawals.
void MoneroWalletUiBackend::withdraw(const std::vector<AskBook::Withdraw> &asks) {
    if (asks.empty() || !isContextReady()) return;
    for (const AskBook::Withdraw &w : asks) {
        ++m_callsOut;
        modules().bind_intents(kIntentsModule).cancelAsync(QString::fromStdString(w.handle), QString::fromStdString(w.receipt),
            [this](QString) { QTimer::singleShot(0, this, [this] { callBack(); }); },
            Timeout(kIntentsCallMs / 5));
    }
}

// Nothing waits in intents_module for a backend that is gone: the asks still open are withdrawn,
// and every delivery is answered with what is true. An unlock on screen is cancelled, as no open was
// sent for it; one on an open fails, as nobody will hear how it went. A hand-over on the sheet that
// the person hasn't confirmed is cancelled at phi_monero_wallet_backend, so it doesn't hold its one
// send for the preview's 120 s, and answered cancelled (failed if that cancel is refused or gets no
// answer); one confirmed is answered as its status reads now, failed while it may still go out. The
// person's own send still to be decided is cancelled too. A delivery taken just before, or during the
// unload, is answered cancelled. Done once every delivery's answer has had its reply (each answer one
// try within kUnloadCallMs) and the calls above have answered; nothing new starts meanwhile.
LogosShutdown MoneroWalletUiBackend::aboutToUnload() {
    m_unloading = true;
    m_readPoll.stop();
    m_askPoll.stop();
    m_unlockExpiry.stop();
    m_jobPoll.stop();
    m_sendPoll.stop();
    // Held until everything below has gone out, so no answer that settles at once finishes early.
    ++m_callsOut;
    withdraw(m_asks.close());
    for (const auto &a : m_unlocks.close()) {
        const QString error = a.error == "failed" ? QString::fromStdString(a.why) : QString::fromStdString(a.error);
        qInfo().noquote() << "phi_monero_wallet_ui: monero.wallet.unlock answered" << QString::fromStdString(a.error) << "as the app closes";
        respondIntent(kUnlock, QString::fromStdString(a.dispatch), false, {}, error);
    }
    setUnlockRequest({});
    setUnlockWallet({});
    // A share on screen was never agreed to.
    if (!m_share.dispatch.isEmpty()) {
        qInfo().noquote() << "phi_monero_wallet_ui:" << (m_share.kind == AddressShare ? kReceive : kTxKey) << "answered cancelled as the app closes";
        answerShare(false, {}, QStringLiteral("cancelled"));
    }
    m_shareExpiry.stop();
    // A request for automation on screen was never agreed to; one being granted is answered with how it went.
    if (!m_automate.dispatch.isEmpty() && !m_granting) {
        qInfo().noquote() << "phi_monero_wallet_ui:" << kAutomate << "answered cancelled as the app closes";
        answerAutomate(false, {}, QStringLiteral("cancelled"));
    }
    m_automateExpiry.stop();
    const QString id = sendRequestId();
    const QString state = parse(sendStatusJson()).value("state").toString();
    const bool undecided = !id.isEmpty() && m_confirmed != id
        && (state == QLatin1String("preparing") || state == QLatin1String("previewed"));
    const QString review = m_reviewDispatch;
    m_reviewDispatch.clear();
    if (undecided) {
        cancelUndecided(id, review);
    } else if (!review.isEmpty() && isContextReady()) {
        // Confirmed: how it stands now, read once. Still going out, its outcome is unknown.
        ++m_callsOut;
        modules().phi_monero_wallet_backend.send_statusAsync(id,
            [this, review, id](QString reply) {
                QTimer::singleShot(0, this, [this, review, id, reply] {
                    const QJsonObject o = parse(reply);
                    const QString st = o.value("ok").toBool() ? o.value("state").toString() : QString();
                    const bool sent = st == QLatin1String("sent");
                    const QString why = st == QLatin1String("failed") || st == QLatin1String("cancelled")
                        ? (o.value("error").toString().isEmpty() ? st : o.value("error").toString())
                        : QStringLiteral("the app closed during the broadcast");
                    const QString data = sent ? compact(QJsonObject{{"requestId", id}, {"txids", o.value("txids").toString()}}) : QString();
                    respondIntent(kReview, review, sent, data, sent ? QString() : why);
                    callBack();
                });
            },
            Timeout(kUnloadCallMs));
    } else if (!review.isEmpty()) {
        respondIntent(kReview, review, false, {}, QStringLiteral("cancelled"));
    }
    --m_callsOut;
    return finishUnload() ? LogosShutdown::Synchronous : LogosShutdown::Asynchronous;
}

void MoneroWalletUiBackend::cancelUndecided(const QString &id, const QString &review) {
    if (!isContextReady()) {
        if (!review.isEmpty()) respondIntent(kReview, review, false, {}, QStringLiteral("not cancelled as the app closed"));
        return;
    }
    ++m_callsOut;
    modules().phi_monero_wallet_backend.cancel_sendAsync(id,
        [this, review](QString reply) {
            QTimer::singleShot(0, this, [this, review, reply] {
                const bool cancelled = parse(reply).value("ok").toBool();
                if (!cancelled) qWarning().noquote() << "phi_monero_wallet_ui: the send on screen was not cancelled as the app closes:" << reply;
                if (!review.isEmpty())
                    respondIntent(kReview, review, false, {}, cancelled ? QStringLiteral("cancelled")
                                                                        : QStringLiteral("not cancelled as the app closed"));
                callBack();
            });
        },
        Timeout(kUnloadCallMs));
}
