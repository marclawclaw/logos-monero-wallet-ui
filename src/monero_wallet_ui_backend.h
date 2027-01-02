#pragma once

#include <functional>

#include <QElapsedTimer>
#include <QHash>
#include <QJsonObject>
#include <QObject>
#include <QSet>
#include <QString>
#include <QTimeZone>
#include <QTimer>

#include "rep_monero_wallet_ui_source.h"
#include "logos_module_context.h"
#include "unlock_book.h"
#include "ask_book.h"

// The Monero wallet backend. Every backend-module call is made here over the generated typed
// client; the QML half renders and collects the password.
//
// Two clocks and one lifecycle: m_readPoll refreshes steady state as a backstop behind the
// backend's events, m_jobPoll follows a wallet lifecycle job (open/create/restore/close/change
// password) to settlement, and m_sendPoll follows a send. Secrets are SLOT arguments and SLOT
// return values — never published as properties, never logged.
class MoneroWalletUiBackend : public MoneroWalletUiSimpleSource,
                              public LogosModuleContext
{
public:
    void refresh() override;
    void refreshHistory() override;
    void clearAndRefresh() override;

    // Wallet management.
    void setActiveNetwork(QString network) override;
    void openWallet(QString name, QString password) override;
    void createWallet(QString name, QString password, QString label) override;
    void restoreFromSeed(QString name, QString password, QString seed, int restoreHeight, QString label) override;
    void restoreFromKeys(QString name, QString password, QString address, QString viewKey, QString spendKey,
                         int restoreHeight, QString label) override;
    void changePassword(QString oldPassword, QString newPassword) override;
    QString revealSeed(QString password) override;
    QString revealViewKey(QString password) override;
    void closeWallet() override;
    void forgetWallet(QString name) override;
    void saveNodeConfig(QString configJson) override;
    QString setTorUse(QString mode) override;
    QString setLocalSends(QString via) override;
    void refreshLocalNode() override;

    // Receiving.
    void createSubaddress(QString label) override;
    void selectSubaddress(int index) override;
    void setReceiveAmount(QString amountXmr) override;
    void setSubaddressLabel(int index, QString label) override;

    // Spending.
    void prepareSend(QString sendJson) override;
    void confirmSend() override;
    void cancelSend() override;
    void dismissSend() override;
    QString reviewSend(QString requestId, QString handedOverBy) override;
    bool addressValid(QString address) override;
    QString formatXmr(QString atomic) override;

    // Intents delivered through intents_module.
    void dismissUnlock(QString request) override;
    void takeSendFill() override;
    QString shareAddress(QString request, int index) override;
    QString shareTxKey(QString request, QString password) override;
    void dismissShare(QString request) override;
    QString approveAutomate(QString request, QString wallet, QString module, QString scope, QString network,
                            QString held, QString heldEnd, QString end, QString newEnd) override;
    void declineAutomate(QString request) override;
    void dismissAutomateOpen(QString request) override;
    /// intents_module's delivery, through the generated glue, which takes it from intents_module
    /// only. The hand-offs are answered on arrival; monero.wallet.unlock once an open settles, other
    /// than on a wrong password; monero.wallet.review_send once the send settles. Each is answered
    /// on unload at the latest, and one arriving during the unload is answered cancelled. Once the
    /// unload is done, one is refused ({"ok":false}): nothing queued would run.
    /// It runs on the backend's thread, but can arrive inside the event loop a call out spins
    /// (logos_caller.h), in the middle of other work: it only takes the delivery, and queues the rest.
    /// The queued ones run one at a time, in the order they arrived.
    QString deliver(const QString &dispatch, const QString &intent, const QString &paramsJson,
                    const QString &requester);

    // Automation (testnet only).
    QString grantAutomation(QString module, QString scope, QString end, QString shownEnd) override;
    // The clock and the time zone the end dates are read by. Tests fix both; by default the system's.
    void setClock(std::function<qint64()> now, const QTimeZone &zone);
    QString revokeAutomation(QString wallet, QString module) override;

    // Asks to other apps, through intents_module.
    void askNodeConfigure(QString network) override;
    void askTorManage() override;

protected:
    void onContextReady() override;
    // Withdraws the asks still open and answers every delivery, so none waits in intents_module for
    // a backend that is gone; done once every answer's call has answered.
    LogosShutdown aboutToUnload() override;

private:
    void say(const QString &line);
    void unsay(const QString &context);
    bool ok(const QString &reply, const QString &context);
    void loadStatus();
    void loadRegistry();
    void loadNodeConfig();
    void loadTorUse();
    void publishReceiveSelection();
    void loadBalances();
    void loadReceive();
    void loadAutomation();
    // automationJson (and the sheet on screen) from the last answer, read by the clock now.
    void publishAutomation();
    QString automateSheetJson(const QJsonObject &published) const;
    qint64 nowSecs() const;
    QTimeZone zone() const;
    void readHistory(bool quiet);
    void syncHistoryToHeight();
    void readTick(bool all);
    bool startJob(const QString &kind, const std::function<QString()> &call);
    void track(const QString &reply, const QString &kind);
    void pollJob();
    void pollSend();
    QString qrModulesJson(const QString &text) const;
    void takeUnlock(const QString &dispatch, const QString &wallet, const QString &requester);
    void answerUnlocks(const UnlockBook::Answers &answers);
    void takeSend(const QString &dispatch, const QJsonObject &params, const QString &requester);
    void takeReview(const QString &dispatch, const QJsonObject &params, const QString &requester);
    void answerReview();
    // monero.wallet.review_send with exactAmount: why the preview isn't one transaction paying exactly
    // that, "" when it is. A send that isn't comes off the sheet, cancelled, and the review fails.
    QString inexact(const QJsonObject &preview) const;
    void refuseInexact(const QString &id, const QString &why);
    // monero.wallet.receive_address and monero.wallet.tx_key: one request to share at a time, held
    // for the person (shareJson) until they share or decline, or intents_module gives up on it.
    enum ShareKind { AddressShare, TxKeyShare };
    void takeShare(ShareKind kind, const QString &dispatch, const QJsonObject &params, const QString &requester);
    // Answers the share on screen and takes it off.
    void answerShare(bool ok, const QJsonObject &data, const QString &error);
    void clearShare();
    // monero.wallet.automate: one request at a time, held for the person (automateJson) until they
    // approve or decline, or intents_module gives up on it. Granting happens only in approveAutomate.
    void takeAutomate(const QString &dispatch, const QJsonObject &params, const QString &requester);
    // Answers the automate request on screen and takes it off.
    void answerAutomate(bool ok, const QJsonObject &data, const QString &error);
    void clearAutomate();
    void sendForgotten(const QString &error);
    // The delivery's answer. It stays held (m_held) until the answer's call has answered.
    void respondIntent(const QString &intent, const QString &dispatch, bool ok, const QString &dataJson,
                       const QString &error);
    struct Answer {
        QString intent, dispatch;
        bool ok = false;
        QString dataJson, error;
    };
    void sendAnswer(const Answer &a, int attempt);
    // A delivery is done with: answered, or dropped as intents_module no longer waits for it.
    void released(const QString &dispatch);
    // During an unload, unloadFinished() once nothing it waits for is left; true once it ran.
    bool finishUnload();
    // An unload has begun: nothing new starts. Logs what didn't.
    bool closing(const char *what) const;

    // One ask of each kind at a time (m_asks), reported in its *AskJson.
    enum AskKind { NodeAsk, TorAsk, AskKinds };
    void ask(AskKind kind, const QString &intent, const QJsonObject &params);
    void fetchAsk(int kind);
    void askChanged(int kind);
    void withdraw(const std::vector<AskBook::Withdraw> &asks);
    // Cancels a send nobody can confirm any more, then answers the review that showed it, if any.
    void cancelUndecided(const QString &id, const QString &review);

    // A call to phi_monero_wallet_backend spins the event loop until it answers, so a tick, an event or
    // the view can start the same read inside it, and the older reply returns last. Only the newest
    // read of a kind applies; readsChanged() drops every read out, once a switch or a save changed
    // what it reads.
    enum Read { StatusRead, HealthRead, NetworksRead, WalletsRead, NodeConfigRead, TorUseRead, LocalNodeRead,
                BalancesRead, ReceiveRead, HistoryRead, AutomationRead, Reads };
    quint64 beginRead(Read r) { return ++m_reads[r]; }
    bool newest(Read r, quint64 n) const { return m_reads[r] == n; }
    void readsChanged() { for (quint64 &r : m_reads) ++r; }
    quint64 m_reads[Reads] = {};
    // One of each poll's reads out at a time.
    bool m_ticking = false;
    bool m_jobReading = false;
    bool m_sendReading = false;
    // Each settle's number in lastJobJson: job ids start over with phi_monero_wallet_backend.
    qint64 m_settles = 0;

    QTimer m_readPoll;
    QTimer m_jobPoll;
    QTimer m_sendPoll;
    // The scanned height the rows on screen describe; -1 is "none read".
    qint64 m_historyHeight = -1;
    QElapsedTimer m_historyReadAge;
    bool m_historyHasPending = false;
    QString m_pendingKind;
    // The lifecycle call out now, "" when none.
    QString m_startingJob;
    // A prepare_send is out; the send confirmed, so a second press doesn't confirm it again.
    bool m_preparing = false;
    QString m_confirmed;
    // The wallet an open in flight is for.
    QString m_pendingName;
    QString m_lastQrFor;
    QString m_receiveAmount;
    // The monero.wallet.unlock deliveries: the one on screen (unlockWallet, unlockRequest), and those
    // waiting on an open. m_unlockExpiry drops the one on screen at intents_module's deadline.
    UnlockBook m_unlocks;
    QHash<QString, QString> m_unlockRequesters;  // by dispatch, until answered
    QTimer m_unlockExpiry;
    // The monero.wallet.review_send delivery waiting for an answer.
    QString m_reviewDispatch;
    // Its exactAmount, in atomic units and as given; "" when it asked for none.
    QString m_reviewExact, m_reviewExactXmr;
    // The share request on screen: its delivery ("" when none waits), what it asks for, and the timer
    // that drops it at intents_module's deadline.
    struct Share {
        QString dispatch, requester, wallet, label, txid;
        ShareKind kind = AddressShare;
        bool fresh = false;
        // Only the main address (index 0) will do.
        bool primary = false;
    } m_share;
    QTimer m_shareExpiry;
    // The monero.wallet.automate request on screen: its delivery ("" when none waits), who Logos says
    // asked, and what it asked.
    struct Automate {
        QString dispatch, requester, wallet, module, scope, purpose;
    } m_automate;
    QTimer m_automateExpiry;
    // The last good automation_status() (grants, unsaved, expired, dropped): the end of each grant is
    // re-read from it by the clock on every read, with no call.
    QJsonObject m_automationRaw;
    std::function<qint64()> m_clock;
    QTimeZone m_zone;
    // An approved grant is out at phi_monero_wallet_backend.
    bool m_granting = false;
    // aboutToUnload ran: nothing new starts, and a delivery is answered cancelled. Once the unload is
    // done (unloadFinished() called once, or Synchronous returned), a delivery is refused.
    bool m_unloading = false;
    bool m_unloadFinished = false;
    // What an unload waits for: each delivery deliver() took, until its answer's call has answered or
    // it is dropped unanswered; and the calls out that would leave work behind in intents_module or
    // phi_monero_wallet_backend: an ask's request, a withdrawal, the unload's cancel or read of a send.
    QSet<QString> m_held;
    int m_callsOut = 0;
    void callBack() { --m_callsOut; finishUnload(); }
    // The deliveries deliver() took, still to run; one runs at a time (m_taking).
    QList<std::function<void()>> m_takes;
    bool m_taking = false;
    void takeNext();
    AskBook m_asks{AskKinds};
    // Reads the waiting asks' results again, for a settled event that never came.
    QTimer m_askPoll;
};
