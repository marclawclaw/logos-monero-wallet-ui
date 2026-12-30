#pragma once

// Stands in for the logos_sdk.h the builder generates: the typed clients the backend calls,
// answered by the test instead of phi_monero_wallet_backend and intents_module, so
// tests/backend/backend_test.cpp drives the backend's slots with no Basecamp and no wallet.

#include <cstdint>
#include <functional>
#include <string>

#include <QHash>
#include <QList>
#include <QString>
#include <QTimer>
#include <QVariant>

struct Timeout {
    Timeout() = default;
    explicit Timeout(int ms) : ms(ms) {}
    int ms = 20000;
};

namespace logos {
struct CallError {
    std::string code, message, origin;
    bool ok() const { return code.empty(); }
};
template <typename T>
struct AsyncResult {
    T value{};
    CallError error;
    bool ok() const { return error.ok(); }
};
enum class SubStatus { Armed, Lost, Abandoned };
}  // namespace logos

// phi_monero_wallet_backend. Every call is recorded; `answers` answers a method, else {"ok":true}.
// A sync call that gets no reply returns "", as the generated client does.
class FakeWalletBackend {
public:
    struct Call {
        QString method;
        QVariantList args;
    };
    QList<Call> calls;
    QHash<QString, std::function<QString(const QVariantList &)>> answers;

    int count(const QString &method) const {
        int n = 0;
        for (const Call &c : calls) n += c.method == method;
        return n;
    }
    void answer(const QString &method, const QString &reply) {
        answers[method] = [reply](const QVariantList &) { return reply; };
    }

    QString wallet_status() { return call("wallet_status"); }
    QString node_health() { return call("node_health"); }
    QString node_config() { return call("node_config"); }
    QString set_node_config(const QString &c) { return call("set_node_config", {c}); }
    QString tor_use() { return call("tor_use"); }
    QString set_tor_use(const QString &m) { return call("set_tor_use", {m}); }
    QString set_local_sends(const QString &v) { return call("set_local_sends", {v}); }
    QString local_node() { return call("local_node"); }
    QString list_networks() { return call("list_networks"); }
    QString list_wallets() { return call("list_wallets"); }
    QString set_active_network(const QString &n) { return call("set_active_network", {n}); }
    QString balances(qint64 account) { return call("balances", {account}); }
    QString receive_info(qint64 account) { return call("receive_info", {account}); }
    QString history() { return call("history"); }
    QString job_status(const QString &id) { return call("job_status", {id}); }
    QString open_wallet(const QString &name, const QString &password) { return call("open_wallet", {name, password}); }
    QString create_wallet(const QString &name, const QString &password, const QString &label) {
        return call("create_wallet", {name, password, label});
    }
    QString restore_from_seed(const QString &p) { return call("restore_from_seed", {p}); }
    QString restore_from_keys(const QString &p) { return call("restore_from_keys", {p}); }
    QString change_password(const QString &o, const QString &n) { return call("change_password", {o, n}); }
    QString reveal_seed(const QString &p) { return call("reveal_seed", {p}); }
    QString reveal_view_key(const QString &p) { return call("reveal_view_key", {p}); }
    // Not in phi_monero_wallet_backend yet (README, "Needs from the backend"): the shape asked for there.
    QString reveal_tx_key(const QString &p, const QString &txid) { return call("reveal_tx_key", {p, txid}); }
    // Automation, as marclawclaw's backend fork has it (branch automation).
    QString grant_automation(const QString &doc) { return call("grant_automation", {doc}); }
    QString revoke_automation(const QString &wallet, const QString &module) { return call("revoke_automation", {wallet, module}); }
    QString automation_status() { return call("automation_status"); }
    void onAutomation_changed(std::function<void(QString)> cb) { automationChanged = std::move(cb); }
    std::function<void(QString)> automationChanged;
    QString forget_wallet(const QString &name) { return call("forget_wallet", {name}); }
    QString close_wallet() { return call("close_wallet"); }
    QString create_subaddress(qint64 account, const QString &label) { return call("create_subaddress", {account, label}); }
    QString set_subaddress_label(qint64 account, qint64 index, const QString &label) {
        return call("set_subaddress_label", {account, index, label});
    }
    QString prepare_send(const QString &s) { return call("prepare_send", {s}); }
    QString send_status(const QString &id) { return call("send_status", {id}); }
    void send_statusAsync(const QString &id, std::function<void(QString)> cb, Timeout) {
        const QString reply = call("send_status", {id});
        QTimer::singleShot(0, [cb, reply] { cb(reply); });
    }
    QString confirm_send(const QString &id) { return call("confirm_send", {id}); }
    QString cancel_send(const QString &id) { return call("cancel_send", {id}); }
    void cancel_sendAsync(const QString &id, std::function<void(QString)> cb, Timeout) {
        const QString reply = call("cancel_send", {id});
        QTimer::singleShot(0, [cb, reply] { cb(reply); });
    }
    bool address_valid(const QString &a) { return call("address_valid", {a}) != QLatin1String("false"); }
    QString format_xmr(const QString &a) { return call("format_xmr", {a}); }

    void onWallet_state_changed(std::function<void(QString)> cb) { walletStateChanged = std::move(cb); }
    void onSync_progress(std::function<void(QString)> cb) { syncProgress = std::move(cb); }
    void onBalance_changed(std::function<void(QString)> cb) { balanceChanged = std::move(cb); }
    void onSend_status_changed(std::function<void(QString, QString)> cb) { sendStatusChanged = std::move(cb); }
    std::function<void(QString)> walletStateChanged, syncProgress, balanceChanged;
    std::function<void(QString, QString)> sendStatusChanged;

private:
    QString call(const QString &method, const QVariantList &args = {}) {
        calls.push_back({method, args});
        const auto it = answers.constFind(method);
        return it != answers.constEnd() ? (*it)(args) : QStringLiteral("{\"ok\":true}");
    }
};

// intents_module, as bound by bind_intents(). Every respond is recorded; `replies` says, in turn,
// what each gets back: taken, refused (it no longer waits for the delivery), or a call that failed
// (no reply in time). Once they run out, it is taken. A request is refused as unavailable, or its
// call fails, as `requestReplies` says. Replies arrive from the event loop.
class FakeIntents {
public:
    enum Reply { Take, Refuse, Fail };
    struct Respond {
        QString dispatch;
        bool ok = false;
        QString dataJson, error;
    };
    QList<Respond> responds;
    QList<Reply> replies;
    QList<Reply> requestReplies;
    QStringList requests;
    // While set, each respond's reply waits here until the test lets it through: an answer in flight.
    bool holdReplies = false;
    QList<std::function<void()>> heldReplies;
    void releaseReplies() {
        const auto held = heldReplies;
        heldReplies.clear();
        for (const auto &fire : held) fire();
    }
    std::function<void(QString)> settled;
    std::function<void(logos::SubStatus, std::uint64_t)> subscription;

    Reply next() { return replies.isEmpty() ? Take : replies.takeFirst(); }
};

class IntentsClient {
public:
    explicit IntentsClient(FakeIntents *f) : f(f) {}
    void onSettled(std::function<void(QString)> cb) { f->settled = std::move(cb); }
    void onSubscriptionStatus(std::function<void(logos::SubStatus, std::uint64_t)> cb) { f->subscription = std::move(cb); }
    void requestAsyncResult(const QString &intent, const QString &, std::function<void(logos::AsyncResult<QString>)> cb, Timeout) {
        f->requests << intent;
        logos::AsyncResult<QString> res;
        if (!f->requestReplies.isEmpty() && f->requestReplies.takeFirst() == FakeIntents::Fail)
            res.error = {"timeout", "no reply from intents_module", "intents_module"};
        else
            res.value = QStringLiteral("{\"ok\":false,\"error\":\"unavailable\"}");
        later([cb, res] { cb(res); });
    }
    void resultAsyncResult(const QString &, const QString &, std::function<void(logos::AsyncResult<QString>)> cb, Timeout) {
        later([cb] { cb({QStringLiteral("{\"ok\":false,\"error\":\"unknown_handle\"}"), {}}); });
    }
    void cancelAsync(const QString &, const QString &, std::function<void(QString)> cb, Timeout) {
        later([cb] { cb(QStringLiteral("{\"ok\":true}")); });
    }
    void respondAsync(const QString &dispatch, bool ok, const QString &data, const QString &error,
                      std::function<void(QString)> cb, Timeout) {
        const FakeIntents::Reply r = take(dispatch, ok, data, error);
        later([cb, r] { cb(r == FakeIntents::Fail ? QString() : reply(r)); });
    }
    void respondAsyncResult(const QString &dispatch, bool ok, const QString &data, const QString &error,
                            std::function<void(logos::AsyncResult<QString>)> cb, Timeout) {
        const FakeIntents::Reply r = take(dispatch, ok, data, error);
        logos::AsyncResult<QString> res;
        if (r == FakeIntents::Fail) res.error = {"timeout", "no reply from intents_module", "intents_module"};
        else res.value = reply(r);
        if (f->holdReplies) f->heldReplies.push_back([cb, res] { cb(res); });
        else later([cb, res] { cb(res); });
    }

private:
    FakeIntents *f;
    static QString reply(FakeIntents::Reply r) {
        return r == FakeIntents::Take ? QStringLiteral("{\"ok\":true}") : QStringLiteral("{\"ok\":false}");
    }
    FakeIntents::Reply take(const QString &dispatch, bool ok, const QString &data, const QString &error) {
        f->responds.push_back({dispatch, ok, data, error});
        return f->next();
    }
    static void later(std::function<void()> fn) { QTimer::singleShot(0, std::move(fn)); }
};

struct LogosModules {
    FakeWalletBackend phi_monero_wallet_backend;
    FakeIntents intents;
    IntentsClient bind_intents(const QString &) { return IntentsClient(&intents); }
};
