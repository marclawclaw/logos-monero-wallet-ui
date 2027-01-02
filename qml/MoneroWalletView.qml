import QtQuick 2.15
import QtQuick.Controls 2.15
import QtQuick.Layouts 1.15
import Logos.Controls
import Logos.Icons
import Logos.Layouts
import Logos.Theme

// The Monero wallet: one app, as every Monero wallet is one app. With nothing open it shows the
// Wallets screen (open · create · restore); with a wallet open it shows balances, send, receive
// and activity, and keeps close / change password / show seed under Settings, where Monero GUI
// keeps them.
//
// It takes the wallet password — as a SLOT argument only — and shows a seed as a SLOT return
// value only. Never a PROP: a PROP is cached in the replica and broadcast to every connected one.
//
// Every string this view did not author is rendered PlainText: LogosText is AutoText, and a
// wallet name is user input. EMPTY JSON means "not read yet" → em-dash.
Item {
    id: root
    objectName: "moneroWalletRoot"
    anchors.fill: parent

    Rectangle { anchors.fill: parent; color: Theme.palette.background }

    readonly property var backend: logos.module("phi_monero_wallet_ui")
    property bool ready: false

    // The wallet a card or another app named; "" when the Open dialog asks for a name too.
    property string openTarget: ""
    // Forget a wallet (ADR-0015): offered only once the backend has forgetWallet (logos-monero-wallet-backend
    // and -core-module, filed); until then the button and its warning stay out of sight.
    readonly property bool canForget: ready && backend !== null && typeof backend.forgetWallet === "function"
    property string forgetTarget: ""
    function openWalletNamed(name) { root.openTarget = name; openNameField.text = name; openWalletSheet.open() }
    // A send another app asked us to fill in (monero.wallet.send): { address, amount, by, at }. It
    // goes into the Send tab as if typed, for the person to review and send here; the request
    // itself sends nothing. Held until a wallet is open when none is yet, but only for
    // pendingSendTtlMs and only on the network it arrived on: a fill that turns up long after the
    // request, or on another network, is one the person no longer connects with who asked.
    property var pendingSend: null
    readonly property int pendingSendTtlMs: 10 * 60 * 1000
    // Who filled the Send fields, and with what. The "Filled in by" line shows while the fields
    // still hold exactly that, so typing over either takes the attribution away with it.
    property string filledBy: ""
    property string filledAddress: ""
    property string filledAmount: ""
    readonly property bool showFilledBy: filledBy !== "" && sendAddr.text === filledAddress && sendAmt.text === filledAmount
    property string shownSecret: ""
    property string secretKind: ""
    // Receive-tab selection and the inline label editor.
    property int labelIndex: -1
    property string labelDraft: ""
    // Which transaction row is expanded, by txid (an index would follow the wrong row when
    // the list re-sorts under a new confirmation).
    property string openTx: ""
    property bool clearNodePassword: false
    // The four intents this app provides come through intents_module: the backend answers them and
    // holds what waits for the person here. An unlock to show, a send to fill in, a handed-over
    // send on the sheet. The view answers none itself.
    readonly property string backendUnlock: ready ? (backend.unlockWallet || "") : ""
    readonly property string backendFill: ready ? (backend.sendFillJson || "") : ""
    readonly property var backendReview: ready ? j(backend.reviewJson, "{}") : ({})
    readonly property bool unlockPending: backendUnlock !== ""
    // Another app asked for a wallet while this one is open: the open sheet offers to close it first.
    readonly property bool unlockSwitching: unlockPending && walletOpen
    // The intents_module request the open sheet shows, handed back when it closes without an open.
    property string backendUnlockRequest: ""
    // What another app asked this wallet to share (monero.wallet.receive_address, monero.wallet.tx_key),
    // as the backend holds it until the person shares or declines on the share sheet. With no wallet
    // open it waits, said on the Wallets screen; named for a wallet, that wallet's open sheet comes up.
    readonly property var backendShare: ready ? j(backend.shareJson, "{}") : ({})
    readonly property string shareRequest: backendShare.request || ""
    readonly property bool shareIsTxKey: backendShare.kind === "txKey"
    // Asked of another wallet than the one open: the sheet says so, and offers to close this one.
    readonly property bool shareOtherWallet: shareRequest !== "" && walletOpen && !!backendShare.wallet && status.wallet !== backendShare.wallet
    property string shareError: ""
    property bool shareSending: false
    // The address picked on the sheet: -1 a new one; 0 the main address, the only choice when it is asked for alone.
    property int sharePick: -1
    // The request whose wallet's open sheet was offered, once.
    property string shareOpenOffered: ""
    onShareRequestChanged: Qt.callLater(root.showShare)
    function showShare() {
        if (root.shareRequest === "") { if (shareSheet.opened) shareSheet.close(); return }
        if (root.walletOpen) {
            if (!shareSheet.opened) { root.shareError = ""; root.sharePick = root.backendShare.primary ? 0 : -1; shareSheet.open() }
            return
        }
        if (shareSheet.opened) shareSheet.close()
        if (root.backendShare.wallet && root.shareOpenOffered !== root.shareRequest && !openWalletSheet.opened && root.sheetJob === "") {
            root.shareOpenOffered = root.shareRequest
            root.openWalletNamed(root.backendShare.wallet)
        }
    }
    // The backend answers; a refusal it can't retry also takes the request, and the sheet, away.
    function share() {
        var req = root.shareRequest, pw = sharePw.text
        sharePw.text = ""
        root.shareError = ""
        root.shareSending = true
        var call = root.shareIsTxKey ? backend.shareTxKey(req, pw) : backend.shareAddress(req, root.sharePick)
        logos.watch(call, function (e) {
            root.shareSending = false
            if (e && req === root.shareRequest) root.shareError = root.friendlyError(e)
        }, function () { root.shareSending = false; root.shareError = "The wallet backend did not answer." })
    }
    // The transaction asked for, as Activity has it.
    readonly property string shareTxSummary: {
        if (!shareIsTxKey || !historyRead) return ""
        for (var i = 0; i < history.length; i++) {
            var t = history[i]
            if (t.txid === backendShare.txid)
                return (t.direction === "out" ? "You sent " : "You received ") + root.trimXmr(t.amountXmr) + " XMR · " + root.whenOf(t.timestamp)
        }
        return "It isn't in this wallet's activity."
    }

    // ---- monero.wallet.automate: a module asks to use ONE wallet (testnet only) ----
    // The backend holds the request (automateJson) until the person approves or declines on the review
    // sheet, and grants exactly what that sheet shows. Where the person goes depends on the wallet it names:
    // open, the review; another open, a sheet offering to switch; closed, its password prompt first.
    readonly property var automateAsk: ready ? j(backend.automateJson, "{}") : ({})
    readonly property string automateAskRequest: automateAsk.request || ""
    // "" none waits; "review" its wallet is open; "other" another is; "open" none is, so it is opened first.
    readonly property string automateAskStage: automateAskRequest === "" ? "" : !walletOpen ? "open"
                                               : status.wallet === automateAsk.wallet ? "review" : "other"
    // What the module holds on that wallet now ("" nothing), as the sheet shows it and the backend checks it.
    readonly property string automateAskHeld: root.automateAsk.held || ""
    // The end the person chose on the sheet: "days" (90 days, the date beside it) or "none". The words and
    // the dates are the backend's (access_end.h); this only says which one was picked.
    property string automateAskEnd: "days"
    readonly property var automateAskNewEnd: automateAsk.newEnd || ({})
    readonly property var automateAskHeldEnd: automateAsk.heldEnd || null
    readonly property var automateAskEnded: automateAsk.ended || null
    readonly property string automateAskScopeTitle: root.automateAsk.scope === "duties+payouts" ? "Its duties and its payouts" : "Its duties"
    property string automateAskError: ""
    property bool automateAskSending: false
    // The request whose wallet's password prompt was offered, once; and the one the prompt now on screen is for.
    property string automateAskOpenOffered: ""
    property string automateAskOpenFor: ""
    onAutomateAskStageChanged: Qt.callLater(root.showAutomateAsk)
    onAutomateAskRequestChanged: Qt.callLater(root.showAutomateAsk)
    onBusyChanged: Qt.callLater(root.showAutomateAsk)
    function openForAutomateAsk() {
        root.automateAskOpenOffered = root.automateAskRequest
        root.automateAskOpenFor = root.automateAskRequest
        root.openWalletNamed(root.automateAsk.wallet)
    }
    function showAutomateAsk() {
        var stage = root.automateAskStage
        if (stage === "") { if (automateAskSheet.opened) automateAskSheet.close(); return }
        if (stage === "open") {
            if (automateAskSheet.opened) automateAskSheet.close()
            // Straight to the wallet's password prompt, once; Cancel there declines, and the Wallets screen says it waits.
            if (root.automateAskOpenOffered !== root.automateAskRequest && !openWalletSheet.opened && root.sheetJob === "" && !root.busy)
                root.openForAutomateAsk()
            return
        }
        if (!automateAskSheet.opened) { root.automateAskError = ""; automateAskSheet.open() }
    }
    // Only what the sheet shows is sent back, and the backend grants only if that is still true.
    function approveAutomateAsk() {
        var req = root.automateAskRequest, a = root.automateAsk
        root.automateAskError = ""
        root.automateAskSending = true
        // What was shown: what it holds and until when, and the choice with the date beside it.
        logos.watch(backend.approveAutomate(req, root.status.wallet || "", a.module || "", a.scope || "", root.displayedNetwork,
                                            root.automateAskHeld, a.heldKey || "", root.automateAskEnd,
                                            root.automateAskEnd === "days" ? (root.automateAskNewEnd.date || "") : ""),
                    function (e) {
                        root.automateAskSending = false
                        if (e && req === root.automateAskRequest) root.automateAskError = root.friendlyError(e)
                    },
                    function () { root.automateAskSending = false; root.automateAskError = "The wallet backend did not answer." })
    }

    // ---- automation (testnet only): a module using ONE wallet, while it is open, with no one confirming ----
    // phi_monero_wallet_backend's grants. A wallet with one is HOT: badged on its card, in the title and
    // under it on every tab while open, each with Revoke. Granted only on the wallet the person unlocked.
    readonly property var automation: ready ? j(backend.automationJson, "{}") : ({})
    readonly property bool automationSupported: automation.supported === true
    readonly property var automationGrants: automation.grants || []
    function grantsOn(wallet) { return root.automationGrants.filter(function (g) { return g.wallet === wallet }) }
    readonly property var openGrants: walletOpen ? grantsOn(status.wallet || "") : []
    readonly property bool openHot: openGrants.length > 0
    // A module's name in a title, which does not wrap an unbroken word: the whole name is in the text under it.
    function shortModule(m) { return m.length > 18 ? m.slice(0, 17) + "…" : m }
    function hotLine(grants) { return "Hot · automated by " + grants.map(function (g) { return root.shortModule(g.module) }).join(", ") }
    // Grants that reached their end: they admit nothing, so they are not hot. Listed until renewed, dismissed or revoked.
    readonly property var automationExpired: automation.expired || []
    function expiredOn(wallet) { return root.automationExpired.filter(function (g) { return g.wallet === wallet }) }
    readonly property var openExpired: walletOpen ? expiredOn(status.wallet || "") : []
    // One line a wallet for its title, and the state of the grant to look at first (backend, from the clock).
    readonly property var hotFirst: {
        var gs = root.openGrants, m = root.openSummary ? root.openSummary.module : ""
        for (var i = 0; i < gs.length; i++) if (gs[i].module === m) return gs[i]
        return gs.length > 0 ? gs[0] : null
    }
    readonly property var openSummary: walletOpen && automation.summaries ? (automation.summaries[status.wallet || ""] || null) : null
    // A tone for a state: a warning from 14 days before the end, red and bold from 3 days; ended is a warning.
    function endColor(state) {
        return state === "urgent" ? Theme.palette.error : (state === "soon" || state === "ended") ? Theme.palette.warning : Theme.palette.textSecondary
    }
    function endStrong(state) { return state === "urgent" || state === "ended" }
    // A grant can only be renewed on the wallet that is open: access is given on a wallet the person unlocked.
    function canRenew(wallet) { return root.ready && root.walletOpen && root.status.wallet === wallet && root.displayedNetwork !== "mainnet" }
    readonly property string renewWhy: "Open this wallet to renew it: access is only given on a wallet you have unlocked."
    function renewWords(g) { return g.end && g.end.state === "none" ? "Set an end date" : "Renew" }
    // The renew sheet is the grant sheet, filled in with what the module holds.
    property string automateRenewModule: ""
    function renewAccess(g) {
        root.automateRenewModule = g.module
        root.automateRenewScope = g.scope
        automateSheet.open()
    }
    property string automateRenewScope: ""
    function scopeWords(scope) { return scope === "duties+payouts" ? "its duties and its payouts" : "its duties" }
    readonly property string dutiesWords: "It can read this wallet's view key, transaction keys, received outputs and key images, sign "
                                          + "with its spend key, and build payouts, which still wait for you to confirm them."
    // What revoking cannot take back, said wherever a grant is made or revoked.
    readonly property string revokeLimits: "Revoking stops it from then on, but it may keep this wallet's view key, so it still sees what "
                                           + "the wallet receives, and it keeps anything it already signed or sent."
    // A revoke the backend could not write down: gone for now, back at its next start.
    function hotWords(g) {
        return g.unsaved ? g.module + " is revoked for now, but that could not be saved, so it comes back when the wallet backend restarts"
                         : g.module + " uses it for " + root.scopeWords(g.scope) + " (" + (g.end ? g.end.text : "no end date") + ")"
    }
    readonly property var automationDropped: automation.dropped || []
    property var droppedSeen: ({})
    function droppedKey(d) { return d.wallet + "|" + d.module + "|" + d.grantedAt }
    readonly property var droppedShown: root.automationDropped.filter(function (d) { return root.droppedSeen[root.droppedKey(d)] !== true })
    readonly property string payoutsWords: "Its duties, and it sends the payouts it builds itself: money leaves this wallet without "
                                           + "anyone confirming."
    // One module's access to one wallet, as a label: who may use it, and when that ends (or ended), with Renew and
    // Revoke (Dismiss, once it ended) beside it. Every line is one line, eliding at its end, so the label has the
    // same height whatever the module's name or the date, and the page does not move when the status refreshes.
    // A greyed Renew says why.
    component AccessRow: ColumnLayout {
        id: access
        property var grant: ({})
        property bool ended: false
        property string tag: ""
        property bool showWho: true
        property bool canRenew: true
        property string revokeName: "accessRevoke_" + access.tag
        property string renewName: "accessRenew_" + access.tag
        signal renew()
        signal remove()
        readonly property string state: access.grant.end ? access.grant.end.state : "none"
        Layout.fillWidth: true
        spacing: Theme.spacing.tiny / 2
        LogosText { objectName: "accessWho_" + access.tag; visible: access.showWho; textFormat: Text.PlainText; Layout.fillWidth: true
                    elide: Text.ElideRight; maximumLineCount: 1; font.weight: Theme.typography.weightBold
                    text: access.ended ? access.grant.module + " had access" : access.grant.module + " may use this wallet" }
        LogosText { objectName: "accessEnd_" + access.tag; textFormat: Text.PlainText; Layout.fillWidth: true; elide: Text.ElideRight; maximumLineCount: 1
                    color: root.endColor(access.state); font.weight: root.endStrong(access.state) ? Theme.typography.weightBold : Font.Normal
                    text: access.grant.end ? (access.grant.end.text.charAt(0).toUpperCase() + access.grant.end.text.slice(1)) : "" }
        LogosText { objectName: "accessEnded_" + access.tag; visible: access.ended; textFormat: Text.PlainText; Layout.fillWidth: true; Layout.preferredWidth: 1
                    wrapMode: Text.WrapAtWordBoundaryOrAnywhere; color: Theme.palette.textSecondary; font.pixelSize: Theme.typography.secondaryText
                    text: "Access ended. " + access.grant.module + " can no longer sign with this wallet." }
        RowLayout {
            spacing: Theme.spacing.small
            LogosButton { objectName: access.renewName; text: access.ended ? "Renew" : root.renewWords(access.grant); enabled: access.canRenew
                          onClicked: access.renew() }
            LogosButton { objectName: access.revokeName; text: access.ended ? "Dismiss" : "Revoke"; enabled: root.ready
                          onClicked: access.remove() }
        }
        LogosText { objectName: "accessRenewWhy_" + access.tag; visible: !access.canRenew; textFormat: Text.PlainText; Layout.fillWidth: true
                    Layout.preferredWidth: 1; wrapMode: Text.Wrap; color: Theme.palette.textTertiary; font.pixelSize: Theme.typography.secondaryText
                    text: root.renewWhy }
    }

    property string automationNote: ""
    function revokeAutomation(wallet, module) {
        root.automationNote = ""
        logos.watch(backend.revokeAutomation(wallet, module),
                    function (e) { root.automationNote = e ? root.friendlyError(e) : "" },
                    function () { root.automationNote = "The wallet backend did not answer." })
    }
    property string automateError: ""
    property bool automateSending: false
    property string automateScope: "duties"
    // The end chosen on the grant sheet: "days" (90 days), "none", or "keep" (the end it has now).
    property string automateEnd: "days"
    readonly property bool automateModuleValid: /^[a-z][a-z0-9_]{0,63}$/.test(automateModule.text.trim())
    // What the typed module holds on the open wallet now, if anything: granting again replaces it, end time and all.
    readonly property var automateHeld: {
        var gs = root.openGrants, m = automateModule.text.trim()
        for (var i = 0; i < gs.length; i++) if (gs[i].module === m && !gs[i].unsaved) return gs[i]
        return null
    }
    // What the typed module held once, and lost when its access ended.
    readonly property var automateEnded: {
        var gs = root.openExpired, m = automateModule.text.trim()
        for (var i = 0; i < gs.length; i++) if (gs[i].module === m) return gs[i]
        return null
    }
    readonly property bool automateHasEnd: !!root.automateHeld && !!root.automateHeld.end && root.automateHeld.end.state !== "none"
    readonly property var automateNewEnd: automation.newEnd || ({})
    // The date shown for the choice: the one that is granted, or nothing is.
    readonly property string automateShownEnd: root.automateEnd === "days" ? (root.automateNewEnd.date || "")
                                               : root.automateEnd === "keep" && root.automateHeld && root.automateHeld.end ? root.automateHeld.end.date : ""
    function grantAutomation() {
        root.automateError = ""
        root.automateSending = true
        logos.watch(backend.grantAutomation(automateModule.text.trim(), root.automateScope,
                                            root.automateEnd, root.automateShownEnd), function (e) {
            root.automateSending = false
            if (e) root.automateError = root.friendlyError(e)
            else automateSheet.close()
        }, function () { root.automateSending = false; root.automateError = "The wallet backend did not answer." })
    }

    // ---- "Use Tor for": the node module's all, identifying or none, saved per network in Node before any wallet ----
    // Most private first; identifying stays the default.
    readonly property var torUseModes: ["all", "identifying", "none"]
    readonly property var torUseInfo: ready ? j(backend.torUseJson, "{}") : ({})
    readonly property string torUse: torUseModes.indexOf(torUseInfo.torUse) >= 0 ? torUseInfo.torUse : ""
    // False only from a node module that keeps the choice and has not been given it yet.
    readonly property bool torUseUnchosen: torUseInfo.torUseChosen === false
    // Saved in Node: wallets open before the reads catch up. Each network asks anew.
    property bool torUseAnswered: false
    // The network the shown setting belongs to.
    readonly property string torUseNetwork: torUseInfo.network || activeNetwork
    // The node refuses a change while a wallet is open, opening or closing.
    readonly property bool torUseLocked: walletOpen || busy || status.state === "opening" || status.state === "closing"
    // Create, restore and open wait for Node to be saved; never while a wallet is open, opening or closing.
    readonly property bool nodeSetupNeeded: ready && torUseUnchosen && !torUseAnswered && !torUseLocked
    property bool torUseSending: false
    property string torUseNote: ""
    property string nodeSetupNote: ""
    // The Node sheet's words, shared with the Bitcoin and Zcash wallets.
    readonly property string torUseIntro: "Your own node is the most private. Public sources are run by other people."
    function torUseNetworkLine() { return "For " + (root.torUseNetwork || "this network") + ". Each network has its own setting." }
    readonly property string ownNodeSummary: "A Monero node, in Logos or at an address."
    readonly property string ownNodeNote: (localSends !== ""
        ? "<b>Benefits:</b> the wallet asks only your node for the chain, so no one else's node sees your wallet's requests.<br><br>"
          + "<b>Sending:</b> payments go as Sending payments says: through a public node over Tor, which sees them but not your "
          + "IP address, or through your node, which passes them to its peers from its own IP address (over Tor when the "
          + "Monero Node app sends over Tor).<br><br>"
        : "<b>Benefits:</b> the wallet asks only your node for the chain and sends only through it, so "
          + "no one else's node sees your wallet's requests or which outputs your sends spend. Your node "
          + "passes your sends on to its peers from its own IP address.<br><br>")
                                          + "<b>Costs:</b> on mainnet about 60 GB of disk pruned or 250 GB unpruned, a first sync that "
                                          + "takes hours to days, and the node must run while you use the wallet."
    readonly property string publicSummary: "Monero nodes run by other people."
    readonly property string torUseTorIntro: "Tor hides your IP address, which can reveal where you are, from public sources, but "
                                             + "it is slower than a direct connection."
    readonly property string torUseEveryMode: "In every mode, anything on your own network is reached directly, and an onion "
                                              + "address only through Tor. Use Tor for doesn't apply to your own node."
    readonly property var torUseCopy: ({
        identifying: {
            label: "Only what identifies you",
            happens: "Each time you open the wallet, it catches up from a regular Monero node directly. Once caught up, or if "
                     + "that node stalls, it switches to a node reachable only over Tor for everything else, sends included.",
            pros: "Catching up is much faster than over Tor. The node that sees your sends, and the outputs they spend, "
                  + "never sees your IP address, and is run by someone other than the catch-up node.",
            cons: "The catch-up node can see that your IP address uses a Monero wallet, when you open it, and the block it "
                  + "starts from. If it stops answering well, the other public nodes are tried directly too. Your internet "
                  + "provider can see that you use Monero, and when. You can send only once the wallet has moved to Tor."
        },
        all: {
            label: "Everything",
            happens: "Every connection goes through Tor, to a node reachable only over Tor.",
            pros: "No node learns your IP address, and your internet provider can't see that you use Monero.",
            cons: "The slowest choice. Catching up after weeks away, or restoring, can take hours, and it stops while Tor is down."
        },
        none: {
            label: "Nothing",
            happens: "Every connection is direct; addresses over Tor aren't used.",
            pros: "The fastest choice, and it works where Tor is blocked.",
            cons: "The node sees your IP address together with your sends and the outputs they spend. Your internet provider "
                  + "can see that you use Monero."
        }
    })
    // A node you choose: each mode dials your two addresses rather than public nodes.
    readonly property var torUseChosenHappens: ({
        identifying: "Each time you open the wallet, it catches up from your direct address. Once caught up, it switches to your "
                     + "address over Tor for everything else, sends included. Without one, it uses the direct address over Tor throughout.",
        all: "Every connection goes through Tor, to your address over Tor, or to the direct address over Tor without one.",
        none: "Every connection goes to the direct address, without Tor."
    })
    // `then(error)` gets "" once the node stored it.
    function setTorUse(mode, then) {
        root.torUseSending = true
        logos.watch(backend.setTorUse(mode),
                    function (e) { root.torUseSending = false; then(e || "") },
                    function () { root.torUseSending = false; then("The wallet backend did not answer.") })
    }
    // A network's first Save: the checked mode, so an existing routing is never weakened, then the
    // node on screen. The sheet closes once the mode is stored.
    function saveNodeSetup(mode) {
        root.nodeSetupNote = ""
        root.setTorUse(mode || (root.torUse !== "" ? root.torUse : "identifying"), function (e) {
            root.nodeSetupNote = e
            if (e !== "") return
            root.torUseAnswered = true
            backend.saveNodeConfig(JSON.stringify(root.nodeDraft()))
            root.nodeSavePending = true
            nodeSheet.close()
        })
    }
    // What the open wallet is talking to, under "Use Tor for".
    // Said only while it limits what the person can do; on Tor the network chip says it (ADR-0002).
    function routeLine() {
        if (status.route === "catch_up") return "Catching up directly. Sends wait until the wallet has moved to Tor."
        if (status.route === "waiting_for_tor") return "Waiting for Tor. Nothing is fetched or sent until it is ready."
        return ""
    }

    Connections {
        target: logos
        function onViewModuleReadyChanged(moduleName, isReady) {
            if (moduleName === "phi_monero_wallet_ui") root.ready = isReady && root.backend !== null
        }
    }
    Component.onCompleted: root.ready = root.backend !== null && logos.isViewModuleReady("phi_monero_wallet_ui")
    Connections {
        target: root.ready ? root.backend : null
        function onUnlockRequested(wallet, request) { root.backendUnlockRequest = request; root.openWalletNamed(wallet) }
        // intents_module gave up on the unlock the sheet shows (10 minutes): it leaves the screen,
        // unless the person already sent an open, which answers it.
        function onUnlockExpired(request) {
            if (request !== "" && request === root.backendUnlockRequest && openWalletSheet.visible && root.sheetJob === "")
                openWalletSheet.close()
        }
        function onAccountsManageRequested() { if (root.walletOpen) root.selectTab(4) }
        function onReviewRequested() { root.selectTab(1) }
        function onAutomateRequested(request) { Qt.callLater(root.showAutomateAsk) }
        // intents_module gave up on it: the request leaves, and the sheet with it.
        function onAutomateExpired(request) { Qt.callLater(root.showAutomateAsk) }
        function onShareRequested(request) { Qt.callLater(root.showShare) }
        // intents_module gave up on it: the request leaves, and the sheet with it.
        function onShareExpired(request) { Qt.callLater(root.showShare) }
    }
    // Basecamp closing the app's tab destroys the open sheet without closing it: the unlock it showed
    // is answered as on Cancel.
    Component.onDestruction: {
        if (root.ready && root.backendUnlockRequest !== "") backend.dismissUnlock(root.backendUnlockRequest)
        // The share sheet too, as its Decline does.
        if (root.ready && root.shareRequest !== "" && shareSheet.opened) backend.dismissShare(root.shareRequest)
        // And the request for automation, on its review sheet or at its wallet's password prompt.
        if (root.ready && root.automateAskRequest !== "" && (automateAskSheet.opened || root.automateAskOpenFor === root.automateAskRequest))
            backend.declineAutomate(root.automateAskRequest)
    }
    // Also when the view comes up after the request arrived.
    onBackendUnlockChanged: {
        root.backendUnlockRequest = root.backendUnlock !== "" ? backend.unlockRequest : ""
        if (root.backendUnlock !== "") root.openWalletNamed(root.backendUnlock)
    }
    onBackendFillChanged: {
        var f = root.j(root.backendFill, "null")
        if (!f) return
        Qt.callLater(function () { backend.takeSendFill() })
        root.pendingSend = { address: String(f.address || ""), amount: String(f.amount || ""), by: String(f.by || ""),
                             at: Number(f.at || 0), network: String(f.network || "") }
        if (root.walletOpen) root.fillPendingSend()
    }

    function j(t, fb) { try { return JSON.parse(t && t.length ? t : fb) } catch (e) { return JSON.parse(fb) } }
    readonly property var status: ready ? j(backend.statusJson, "{}") : ({})
    readonly property var networks: ready ? j(backend.networksJson, "{}") : ({})
    readonly property var wallets: ready ? j(backend.walletsJson, "[]") : []
    readonly property var node: ready ? j(backend.nodeHealthJson, "{}") : ({})
    readonly property var lastJob: ready ? j(backend.lastJobJson, "{}") : ({})
    readonly property bool busy: ready && backend.busy === true
    readonly property bool balancesRead: ready && backend.balancesJson !== ""
    readonly property var balances: balancesRead ? j(backend.balancesJson, "{}") : ({})
    readonly property bool receiveRead: ready && backend.receiveJson !== ""
    readonly property var receive: receiveRead ? j(backend.receiveJson, "{}") : ({})
    readonly property bool historyRead: ready && backend.historyJson !== ""
    readonly property var history: historyRead ? (j(backend.historyJson, "{}").rows || []) : []
    readonly property var send: ready ? j(backend.sendStatusJson, "{}") : ({})
    readonly property bool sendOpen: ready && backend.sendRequestId !== ""
    // Only a live send can be cancelled — the backend refuses cancel on a settled one, so the
    // Done button dismisses instead. An empty state (the record went away under us) dismisses too.
    readonly property bool sendLive: sendOpen && (send.state === "preparing" || send.state === "previewed"
                                                  || send.state === "committing")
    readonly property bool walletOpen: status.state === "ready" || status.state === "syncing"
    // The payment on the confirm card, and whether it goes back to this wallet (ADR-0008).
    readonly property var sendPreview: send.preview || null
    readonly property bool sendToSelf: !!sendPreview && ownAddressIndex(sendPreview.destination) >= 0
    // `busy` means the engine held its wallet lock past the read deadline, so that status carries
    // the state machine and NOTHING about the chain — no `connected`, no heights (see
    // WalletRuntime::status). A transaction build holds it for ~15 s, so reading the ABSENCE of
    // `connected` as "disconnected" would raise a false alarm at exactly the moment the user is
    // reviewing a transaction, and pair it with a fabricated 0 / 0.
    readonly property bool engineBusy: ready && status.busy === true
    // The engine's OWN socket to the daemon — not the node module's separate health probe, which
    // is what the node chip shows. wallet2 keeps returning its last known daemon height after the
    // daemon goes away, so this is the difference between "your balance is current" and "this is
    // what we last heard", and the sync chip has to render that difference.
    readonly property bool engineConnected: ready && walletOpen && !engineBusy && status.connected === true
    // The engine reads the daemon's height only once synchronized, as mid catch-up that read
    // waits behind the batch; until then the node module's probe says where the chain is.
    // The node's route goes over Tor and Tor is still starting: the node module answers
    // reachable:false with a "waiting" reason, which is not a failure (ADR-0002).
    readonly property bool nodeWaitsForTor: node.reachable === false && node.route === "proxied"
                                            && /^(Tor has not started|waiting for Tor|the Tor SOCKS port)/.test(node.error || "")
    readonly property string torProgress: { var m = /(\d+)%/.exec(node.error || ""); return m && m[1] !== "0" ? m[1] + "%" : "" }
    // An open wallet drops its connection for a few seconds while it reconnects, e.g. moving from the
    // direct catch-up to Tor. That is not a failure: the chip says "Not connected" only once the
    // connection has been gone for connectGraceMs (ADR-0002).
    readonly property int connectGraceMs: 30000
    property bool connectGrace: true
    readonly property bool engineDisconnected: root.walletOpen && !root.engineBusy && !root.engineConnected
    onEngineDisconnectedChanged: { if (root.engineDisconnected) { root.connectGrace = true; connectGraceTimer.restart() } else connectGraceTimer.stop() }
    Timer { id: connectGraceTimer; interval: root.connectGraceMs; onTriggered: root.connectGrace = false }
    readonly property int chainHeight: status.daemonHeight || (node.reachable === true ? node.height || 0 : 0)
    readonly property int syncPct: status.syncPercent !== undefined ? status.syncPercent
        : (chainHeight > 0 ? Math.floor(Math.min(status.walletHeight || 0, chainHeight) * 100 / chainHeight) : 0)
    readonly property bool viewOnly: !!status.watchOnly
    readonly property var nodeCfg: ready ? j(backend.nodeConfigJson, "{}") : ({})
    readonly property var localNode: ready ? j(backend.localNodeJson, "{}") : ({})
    // The mode the node form holds. Local is offered when monerod_module can serve this network,
    // or when it is already stored, so a user whose node module went away can switch back.
    readonly property string ndMode: ndSource === "own" && ndOwnKind === "logos" ? "local" : "remote"
    readonly property bool localOffered: localNode.available === true || nodeCfg.mode === "local"
    readonly property string nodeIntentNote: askNote(nodeAsk, nodeAskCleared, "The Monero node app is not installed.", "Monero node")
    // The node form edits ONE network's config, and the network picker sits on the same screen.
    // `nodeFormNetwork` records which network the fields currently hold, so a switch cannot save
    // one network's daemon over another's: the form repopulates when the new config arrives, and
    // Save is refused until it has.
    readonly property string activeNetwork: ready ? (networks.active || "") : ""
    readonly property string displayedNetwork: status.wallet ? (status.network || status.activeNetwork || "") : activeNetwork
    readonly property var walletsOnNetwork: wallets.filter(function(wallet) {
        return !wallet.network || wallet.network === root.activeNetwork
    })
    // The network the fields actually hold, taken from the CONFIG rather than from whatever is
    // active now: on a switch the new config arrives a poll later, and claiming the new network
    // while still showing the old one's daemon is the mis-save this exists to prevent.
    property string nodeFormNetwork: ""
    // A save was sent and we are waiting to see it in the stored config. Only a write that landed
    // changes nodeCfg, so this is what tells a successful save from a refused one.
    property bool nodeSavePending: false
    // The node sheet's draft, as its radios show it: where the chain comes from, then the choice under it.
    property string ndSource: "public"          // own | public
    property string ndOwnKind: "logos"          // logos (In Logos) | address
    property string ndPublicKind: "picked"      // picked | chosen
    property bool ndOwnTor: true                // Reach it through Tor, for your node on the internet
    property string ndWhichTor: "tor"           // tor (comes with Logos) | own
    property string ndProxyText: ""
    readonly property string ndOwnAddressKind: root.addressKind(ndOwnAddr.text)
    // Which Tor shows only where Tor is used: your own node by its address, public sources unless Nothing.
    readonly property bool ndUsesTor: ndSource === "own"
        ? ndOwnKind === "address" && (ndOwnAddressKind === "onion" || (ndOwnAddressKind === "internet" && ndOwnTor))
        : torUse !== "none"
    // Where the stored record gets the chain.
    readonly property string storedSource: nodeCfg.mode === "local" ? "own-logos" : nodeCfg.own === true ? "own-address"
        : (nodeCfg.source === "default" || !nodeCfg.url) ? "public-picked" : "public-chosen"
    // With your own node stored, where payments go: the node module's `sends`, absent from an older one.
    readonly property var sends: node.sends || torUseInfo.sends || ({})
    readonly property string localSends: typeof sends.localSends === "string" ? sends.localSends : ""
    readonly property string sendsRecommended: sends.localSendsRecommended || "servers"
    readonly property var sendNode: sends.sendNode || ({})
    // For the node stored, and only while the form shows it; regtest has no public node to send through.
    readonly property bool sendsShown: localSends !== "" && !!sendNode.url && ndSource === "own"
                                       && storedSource === (ndOwnKind === "logos" ? "own-logos" : "own-address")
    property string sendsNote: ""
    readonly property string sendsServersNote: "The wallet hands your payment to a public node over Tor, then goes back to your node. That "
                                               + "node sees the payment but not your IP address, and your node's peers don't see it leave "
                                               + "your node first. Each send takes a few seconds more."
    readonly property string sendsNodeNote: ndOwnKind === "logos" && sendsRecommended === "node"
        ? "No public node is contacted. The Monero Node app sends it over Tor, so its peers can't tell it came from your node. "
          + "Until the node reaches Tor, the payment waits in it."
        : ndOwnKind === "logos"
        ? "No public node is contacted, but your node passes it to its peers from this computer's IP address, so they can tell it "
          + "came from you. On mainnet the Monero Node app can send over Tor."
        : "No public node is contacted, but your node passes it to its peers from its own IP address, unless it is set to send over Tor."
    // Your node in Logos sends over Tor only, and has no Tor peer yet: it holds payments until it has one.
    readonly property var nodeInLogos: node.mode === "local" && node.local ? node.local : ({})
    readonly property bool nodeHoldsSends: nodeInLogos.txProxyWaiting === true && localSends !== "servers"
    function setLocalSends(via) {
        root.sendsNote = ""
        logos.watch(backend.setLocalSends(via),
                    function (e) { root.sendsNote = e || "" },
                    function () { root.sendsNote = "The wallet backend did not answer." })
    }
    // The built-in Tor as the node module last saw it, on a route through it.
    readonly property var torView: node.tor || null
    readonly property string torNote: askNote(torAsk, torAskCleared, "The Tor app is not installed.", "Tor")
    onActiveNetworkChanged: {
        root.resetNodeForm()
        torUseAnswered = false; torUseNote = ""; nodeSetupNote = ""
        root.pendingSend = null   // an address for one network is no use on another
    }
    // The header's network picker: only while no wallet is open, opening or closing.
    readonly property bool canPickNetwork: ready && !torUseLocked
    onNodeCfgChanged: {
        if (root.nodeSavePending || root.nodeFormNetwork !== (root.nodeCfg.network || ""))
            root.resetNodeForm()
    }
    readonly property int selectedIndex: ready ? backend.selectedSubaddress : 0
    readonly property string selectedAddress: {
        if (!root.receiveRead) return ""
        var subs = receive.subaddresses || []
        if (root.selectedIndex >= 0 && root.selectedIndex < subs.length) return subs[root.selectedIndex].address
        return receive.address || ""
    }

    // ---- one error, one place (ADR-0013) ----
    // A sheet that starts a job (open, create, restore) stays open until the job settles: it closes on
    // success and shows the failure itself, in words. The page's error line hides while any sheet is up.
    property string sheetJob: ""
    property string sheetError: ""
    readonly property bool anySheetOpen: openWalletSheet.opened || createSheet.opened || seedSheet.opened
                                         || keysSheet.opened || addWalletSheet.opened || nodeSheet.opened || manageAddressesSheet.opened
                                         || passwordSheet.opened || secretsSheet.opened || forgetSheet.opened || shareSheet.opened || automateSheet.opened || automateAskSheet.opened
    function friendlyError(e) {
        var t = String(e || "").replace(/^(open|close|create|restore|status|registry|change password|reveal seed|reveal view key|forget)\s*:\s*/i, "").trim()
        if (/invalid password|wrong password/i.test(t)) return "Wrong password. Try again."
        if (/already exists/i.test(t)) return "A wallet with this name already exists. Choose another name."
        if (/invalid (seed|mnemonic)|electrum/i.test(t)) return "That recovery phrase isn't valid. Check the 25 words."
        return t === "" ? "" : t.charAt(0).toUpperCase() + t.slice(1)
    }
    property string secretsError: ""
    // Each reveal's ticket. Hiding the secret (the sheet closing or opening again, the wallet closing,
    // leaving Settings) takes a new one, so a late reply shows nothing, in no other sheet.
    property int revealTicket: 0
    function reveal(kind) {
        var pw = revealPw.text
        revealPw.text = ""
        root.secretsError = ""
        root.secretKind = kind
        var ticket = ++root.revealTicket, wallet = root.status.wallet
        function current() { return ticket === root.revealTicket && secretsSheet.opened && root.status.wallet === wallet }
        var call = kind === "mnemonic seed" ? backend.revealSeed(pw) : backend.revealViewKey(pw)
        logos.watch(call, function (v) {
            if (!current()) return
            root.shownSecret = v || ""
            if (!v) root.secretsError = root.friendlyError(backend.lastError || "wrong password")
        }, function () { if (current()) { root.shownSecret = ""; root.secretsError = "The wallet backend did not answer." } })
    }
    function startSheetJob(kind, call) { root.sheetError = ""; root.lateSheetJob = ""; root.sheetJobSeen = root.lastJob.n; root.sheetJob = kind; call() }
    // A job whose result never arrives (a lost reply, a status that never answers, the backend gone)
    // would hold its sheet shut for good. Past sheetJobBudgetMs, or when the backend's connection
    // changes, the sheet can close again and says the outcome isn't known; a result that comes after
    // still settles it while a sheet is open.
    property int sheetJobBudgetMs: 120000
    property string lateSheetJob: ""
    // The number of the newest settle seen when the job started, or when its sheet stopped waiting: only
    // a settle with another number is the job's. lastJob comes back when the backend's connection does,
    // with whatever settled last, which may be an earlier job of the same kind (a wrong password).
    property var sheetJobSeen: undefined
    function sheetJobLost() {
        if (root.sheetJob === "") return
        // With the connection down lastJob is empty: the number from the start stands.
        if (root.lastJob.n !== undefined) root.sheetJobSeen = root.lastJob.n
        root.lateSheetJob = root.sheetJob
        root.sheetJob = ""
        root.sheetError = "The wallet backend did not answer, so this may have been done. Check before trying again."
    }
    Timer { interval: root.sheetJobBudgetMs; running: root.sheetJob !== ""; onTriggered: root.sheetJobLost() }
    onReadyChanged: root.sheetJobLost()
    onAnySheetOpenChanged: if (!root.anySheetOpen) root.lateSheetJob = ""
    // A sheet whose job runs stays open until it settles, as its Cancel says: Escape, a press outside
    // and a drag down (LogosDialog's dragToClose follows CloseOnPressOutside) close it only before.
    function sheetClosePolicy(busy) { return busy ? Popup.NoAutoClose : Popup.CloseOnEscape | Popup.CloseOnPressOutside }
    function settleSheetJob(ok, err) {
        root.sheetJob = ""
        root.lateSheetJob = ""
        if (ok) { root.sheetError = ""; root.closeSheets(); return }
        root.sheetError = root.friendlyError(err)
        openPw.text = ""; cPw.text = ""; cPw2.text = ""; rPw.text = ""; kPw.text = ""
        oldPw.text = ""; newPw.text = ""; newPw2.text = ""
        backend.clearAndRefresh()   // the page line would repeat it once the sheet closes
    }
    // A refusal before any job starts arrives only as lastError.
    Connections {
        target: root.ready ? root.backend : null
        function onLastErrorChanged() {
            if (root.sheetJob !== "" && root.backend.lastError !== "" && root.backend.pendingJobId === "")
                root.settleSheetJob(false, root.backend.lastError)
        }
    }
    // A send handed over for review (monero.wallet.review_send, which the backend answers once it
    // settles) is on the sheet. The form above it is hidden meanwhile: its fields hold whatever the
    // person typed, not what they are being asked to approve.
    readonly property bool reviewingHandover: sendOpen && !!backendReview.requestId && backend.sendRequestId === backendReview.requestId

    onLastJobChanged: {
        var kind = root.sheetJob !== "" ? root.sheetJob : root.lateSheetJob
        if (kind === "" || lastJob.n === undefined || lastJob.n === root.sheetJobSeen) return
        if (lastJob.kind === kind && (lastJob.state === "done" || lastJob.state === "failed"))
            root.settleSheetJob(lastJob.state === "done", lastJob.error)
    }

    // Two page spaces: the Wallets screen while nothing is open, the wallet's tabs once it is.
    // The harness navigates with these rather than clicking a tab: only the active StackLayout
    // page is in the visible scene, and a text-click on a TabButton is not a reliable switch.
    property int page: 0            // 0 Home, 1 Send, 2 Receive, 3 Activity, 4 Settings
    function selectTab(i) { root.page = i; tabs.currentIndex = i }
    // Put a requested send into the Send tab (monero.wallet.send) and show it. The person
    // still presses Review, checks the address and amount, and confirms: nothing else sends.
    // A held fill is dropped, not applied, once it is older than pendingSendTtlMs, when the
    // network changed under it, or when the wallet that opened cannot spend.
    function fillPendingSend() {
        var p = root.pendingSend
        root.pendingSend = null
        if (!p || root.viewOnly || root.sendOpen) return
        if (Date.now() - p.at > root.pendingSendTtlMs || p.network !== root.activeNetwork) return
        sendAddr.text = p.address
        sendAmt.text = p.amount
        root.filledBy = p.by
        root.filledAddress = p.address
        root.filledAmount = p.amount
        root.selectTab(1)   // Send
    }
    function clearFilledBy() { root.filledBy = ""; root.filledAddress = ""; root.filledAmount = "" }
    // The wallet forms are sheets, so there is no page index to select any more. One named
    // entry point instead — for a driver, and for the intent handler above.
    function selectNetwork(network) {
        if (root.ready && !root.busy && !root.walletOpen)
            backend.setActiveNetwork(network)
    }

    function openSheet(which) {
        if (which === "open")   { openWalletSheet.open(); return }
        if (which === "create") { createSheet.open();  return }
        if (which === "add")    { addWalletSheet.open(); return }
        if (which === "addresses") { manageAddressesSheet.open(); return }
        if (which === "seed")   { seedSheet.open();    return }
        if (which === "keys")   { keysSheet.open();    return }
        if (which === "node")   { nodeSheet.open();    return }
    }
    // Populate the node form from the active network's stored config, dropping any half-finished
    // edit. `clearNodePassword` is armed by the Clear stored button and, before this, was reset
    // only by Save or Revert — so it survived leaving the page and even a network switch, and the
    // next Save cleared a password the user never meant to touch.
    function resetNodeForm() {
        if (!ndHost) return
        var c = root.nodeCfg
        var local = c.mode === "local"
        var mine = c.own === true
        var picked = c.source === "default" || !c.url
        root.ndSource = local || mine ? "own" : "public"
        root.ndOwnKind = local ? "logos" : (mine ? "address" : (root.localOffered ? "logos" : "address"))
        root.ndPublicKind = picked || mine ? "picked" : "chosen"
        ndOwnAddr.text = mine ? (c.url || "") : ""
        ndUser.text = mine ? (c.username || "") : ""
        ndHost.text = !mine && !picked ? (c.url || "") : ""
        ndOnion.text = !mine && !picked ? (c.onionUrl || "") : ""
        root.ndOwnTor = c.reachThroughTor !== false
        var ownTor = !!c.proxy && c.proxy !== "tor"
        root.ndProxyText = ownTor ? c.proxy : ""
        root.ndWhichTor = ownTor ? "own" : "tor"
        ndTrusted.checked = !!c.trusted
        root.nodeAskCleared = root.nodeAsk.n || 0
        root.torAskCleared = root.torAsk.n || 0
        ndPass.text = ""
        root.clearNodePassword = false
        root.nodeSavePending = false
        root.nodeFormNetwork = root.nodeCfg.network || ""
        root.ndStored = JSON.stringify(root.nodeDraft())
    }
    // The form as resetNodeForm() filled it: Done saves only a change from it.
    property string ndStored: ""
    function nodeDraftChanged() { return JSON.stringify(root.nodeDraft()) !== root.ndStored }
    // The node line for the sheet and Settings. In local mode it describes the node on this
    // device, including when it is stopped or serving another network.
    function nodeLine() {
        if (node.mode === "local") {
            var l = node.local || {}
            if (l.state === "unavailable") return "Local node: " + (l.error || "unavailable")
            if (l.state !== "running") return "Local node: " + (l.state || "unknown")
            if (l.network && l.network !== root.activeNetwork)
                return "Local node is running " + l.network + ", not " + root.activeNetwork
            if (node.reachable !== true) return "Local node: " + (node.error || "not answering yet")
            return "Local node · height " + node.height
                + (node.synced ? " · synced" : node.targetHeight > node.height
                   ? " / " + node.targetHeight + " · syncing" : " · waiting for peers")
        }
        return node.reachable === true
            ? ("Reachable · height " + node.height + " · " + (node.route === "proxied" ? "over Tor" : "direct") + " · " + (node.rttMs || 0) + "ms")
            : ("Node: " + (node.error || "unknown"))
    }
    // A refused first Save ends the Network sheet's scrolling body: once it is laid out there, the
    // body scrolls to it, so it shows just above the button pressed.
    function revealNodeSetupNote() {
        if (!nodeSetupNoteText.reveal || nodeSetupNoteText.y <= 0) return   // its y moves once laid out
        nodeSetupNoteText.reveal = false
        Theme.scrollIntoView(nodeSetupNoteText, nodeSheet.scrollViewItem)
    }
    // The backend asks the Monero Node app, and reads the local node again once it answers.
    function manageLocalNode() { if (root.ready) backend.askNodeConfigure(root.activeNetwork) }
    // The built-in Tor has its own app.
    function manageTor() { if (root.ready) backend.askTorManage() }
    // The backend's newest ask to each app: { n, state: asking|waiting|refused|unknown|ok|error|cancelled, error? }.
    readonly property var nodeAsk: ready ? j(backend.nodeAskJson, "{}") : ({})
    readonly property var torAsk: ready ? j(backend.torAskJson, "{}") : ({})
    // The node form's reset takes a note away: the asks up to these came before it.
    property int nodeAskCleared: 0
    property int torAskCleared: 0
    // How an ask ended, when it did not go through; nothing when the person cancelled it. Unknown:
    // the request got no answer, and may still be waiting to open the other app.
    function askNote(a, cleared, missing, app) {
        if (!(a.n > cleared)) return ""
        if (a.state === "unknown") return "The request got no answer: the " + app + " app may still open. If it doesn't, try again."
        if (a.state !== "refused" && a.state !== "error") return ""
        return a.error === "unavailable" ? missing : "That request did not go through (" + a.error + ")."
    }
    function torChipText() {
        var t = root.torView
        if (!t) return ""
        if (t.state === "ready") return t.socks ? "Connected to Tor" : "Tor's port is off"
        if (t.state === "connecting") return "Connecting to Tor… " + (t.progress || 0) + "%"
        if (t.state === "idle") return "Tor not started"
        return t.state === "blocked" ? "Tor can't connect" : "Tor is not available"
    }
    function torChipColor() {
        var t = root.torView
        if (t && t.state === "ready" && t.socks) return Theme.palette.success
        return t && (t.state === "connecting" || t.state === "idle") ? Theme.palette.warning : Theme.palette.error
    }
    // The host of http(s)://host:port/..., as the node module reads it (tor.rs host_of).
    function hostOf(url) {
        var rest = String(url || "").trim()
        var i = rest.indexOf("://")
        if (i >= 0) rest = rest.slice(i + 3)
        rest = rest.split(/[\/?#]/)[0]
        rest = rest.slice(rest.lastIndexOf("@") + 1)
        if (rest.charAt(0) === "[") return rest.slice(1).split("]")[0].toLowerCase()
        var c = rest.lastIndexOf(":")
        return (c >= 0 ? rest.slice(0, c) : rest).toLowerCase()
    }
    // lan, onion or internet, by the node module's classes (tor.rs is_own_network, is_onion); "" when empty.
    function addressKind(url) {
        var h = root.hostOf(url)
        if (h === "") return ""
        if (/\.onion$/.test(h)) return "onion"
        if (h === "localhost" || /\.(localhost|local|lan|home\.arpa)$/.test(h)) return "lan"
        var privateV4 = function (a, b) { return a === 127 || a === 10 || (a === 172 && b >= 16 && b <= 31) || (a === 192 && b === 168) }
        var v4 = h.match(/^(\d{1,3})\.(\d{1,3})\.\d{1,3}\.\d{1,3}$/)
        if (v4) return privateV4(+v4[1], +v4[2]) || (+v4[1] === 169 && +v4[2] === 254) || h === "0.0.0.0" ? "lan" : "internet"
        if (h.indexOf(":") < 0) return "internet"
        if (h === "::1" || h === "::") return "lan"
        var mapped = h.match(/^::ffff:(\d{1,3})\.(\d{1,3})\.\d{1,3}\.\d{1,3}$/)
        if (mapped) return privateV4(+mapped[1], +mapped[2]) ? "lan" : "internet"
        var s = h.indexOf("::") === 0 ? 0 : parseInt(h.split(":")[0], 16)
        return (s & 0xfe00) === 0xfc00 || (s & 0xffc0) === 0xfe80 ? "lan" : "internet"
    }
    // The engine trusts only a loopback daemon (wallet_runtime isLoopback), so Trusted shows only there.
    function isLoopback(url) {
        var h = root.hostOf(url)
        return h === "127.0.0.1" || h === "localhost" || h === "::1"
    }
    // For the radios and a driver: where the chain comes from, and optionally the choice under it.
    function chooseNodeSource(source, kind) {
        if (source === "own") {
            if (root.ndSource !== "own" && root.nodeCfg.mode !== "local" && root.nodeCfg.own !== true)
                root.ndOwnKind = root.localOffered ? "logos" : "address"
            root.ndSource = "own"
            if ((kind === "logos" && root.localOffered) || kind === "address") root.ndOwnKind = kind
        } else if (source === "public") {
            root.ndSource = "public"
            if (kind === "picked" || kind === "chosen") root.ndPublicKind = kind
        }
    }
    // What Save stores for the choice on screen. A hidden field sends what is stored, never its edits.
    function nodeDraft() {
        var c = root.nodeCfg
        var proxy = !root.ndUsesTor ? (c.proxy || "") : (root.ndWhichTor === "own" ? root.ndProxyText.trim() : "")
        var cfg = null
        if (root.ndSource === "own" && root.ndOwnKind === "logos") {
            // The record keeps its remote half as stored; without "password" the backend keeps that too.
            cfg = { mode: "local", url: c.url || "", onionUrl: c.onionUrl || "", username: c.username || "", proxy: c.proxy || "",
                    trusted: !!c.trusted, own: c.own === true, reachThroughTor: c.reachThroughTor !== false, source: c.source || "external" }
            return cfg
        }
        if (root.ndSource === "own") {
            var url = ndOwnAddr.text.trim()
            cfg = { mode: "remote", own: true, url: url, onionUrl: "", username: ndUser.text.trim(), proxy: proxy,
                    reachThroughTor: root.ndOwnTor, trusted: root.isLoopback(url) && ndTrusted.checked }
            // Omitting password KEEPS the stored one; "" clears it.
            if (ndPass.text !== "") cfg.password = ndPass.text
            else if (root.clearNodePassword) cfg.password = ""
            return cfg
        }
        if (root.ndPublicKind === "picked") return { mode: "remote", source: "default", proxy: proxy }
        var direct = ndHost.text.trim()
        cfg = { mode: "remote", url: direct, onionUrl: ndOnion.text.trim(), proxy: proxy, trusted: false }
        // A login stored for this address stays with it, and only with it.
        if (c.own !== true && c.source !== "default" && direct === (c.url || "")) cfg.username = c.username || ""
        else { cfg.username = ""; cfg.password = "" }
        return cfg
    }
    // Save is offered only for a choice that can be stored. Hidden fields never gate it.
    function nodeDraftReady() {
        if (!root.ready || root.busy || root.torUseLocked) return false
        // Empty means the form holds no other network's config, which must still be able to save.
        if (root.nodeFormNetwork !== "" && root.nodeFormNetwork !== root.activeNetwork) return false
        if (root.ndUsesTor && root.ndWhichTor === "own" && root.ndProxyText.trim() === "") return false
        if (root.ndSource === "own") return root.ndOwnKind === "logos" ? root.localOffered : ndOwnAddr.text.trim() !== ""
        return root.ndPublicKind === "picked" || ndHost.text.trim() !== ""
    }
    function localNodeLine() {
        if (root.localNode.available !== true)
            return "The Monero Node app isn't running a node for " + (root.activeNetwork || "this network") + " on this computer."
        return "Node on this device: " + ((root.localNode.status || {}).state || "unknown")
    }
    function parseQr(s) { try { return s ? JSON.parse(s) : null } catch (e) { return null } }
    function qrRuns(qr) {
        const runs = []
        for (let y = 0; y < qr.size; y++) {
            let x = 0
            while (x < qr.size) {
                if (qr.bits.charAt(y * qr.size + x) !== "1") { x++; continue }
                const start = x
                while (x < qr.size && qr.bits.charAt(y * qr.size + x) === "1") x++
                runs.push([start, y, x - start])
            }
        }
        return runs
    }
    function hideSecret() { root.revealTicket++; root.shownSecret = ""; root.secretKind = "" }

    // Copy without a C++ round trip: QML runs in the shell process, and a TextEdit's copy()
    // is the only clipboard the ui_qml sandbox exposes. Kept off-screen and cleared after use
    // so nothing lingers in a visible item.
    TextEdit { id: clipHelper; visible: false; width: 0; height: 0 }

    // The QR's side, and the widest an address under it runs before it wraps.
    readonly property int qrSize: Theme.size.controlLarge * 5
    readonly property int addressMax: Theme.size.controlLarge * 11
    // The receive QR: plain rectangles, one per run of dark modules. The sandbox refuses every URL import
    // (data: URIs included) and a Canvas never receives paint() in this host. Literal black on white:
    // a QR is a contrast target, not a themed surface.
    component QrView: Rectangle {
        id: qrv
        property int size: root.qrSize
        readonly property var qr: root.ready ? root.parseQr(backend.qrModulesJson) : null
        readonly property int quiet: 2
        readonly property int cell: qr ? Math.max(1, Math.floor(size / (qr.size + quiet * 2))) : 0
        color: Theme.colors.white
        implicitWidth: qr ? cell * (qr.size + quiet * 2) : 0
        implicitHeight: implicitWidth
        Repeater {
            model: qrv.qr ? root.qrRuns(qrv.qr) : []
            Rectangle {
                required property var modelData
                x: (modelData[0] + qrv.quiet) * qrv.cell; y: (modelData[1] + qrv.quiet) * qrv.cell
                width: modelData[2] * qrv.cell; height: qrv.cell; color: Theme.colors.black
            }
        }
    }

    // An "i" beside a choice; its dialog holds the explanation, one paragraph per line.
    component ChoiceInfo: LogosInfoButton {
        id: choiceInfo
        property var lines: []   // [{ name: objectName, text: StyledText }]
        dialogContentItem: ColumnLayout {
            spacing: Theme.spacing.medium
            Repeater {
                model: choiceInfo.lines
                LogosText {
                    required property var modelData
                    objectName: modelData.name || ""
                    Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap; textFormat: Text.StyledText
                    color: Theme.palette.textSecondary; text: modelData.text || ""
                }
            }
        }
    }

    // A tag beside a choice in a Flow, centred on the choice's line: beside its label while it fits,
    // under it on a phone.
    component Centred: Item {
        property real line: 0
        default property alias tag: slot.data
        implicitWidth: slot.childrenRect.width
        implicitHeight: Math.max(line, slot.childrenRect.height)
        Item { id: slot; anchors.verticalCenter: parent.verticalCenter; width: childrenRect.width; height: childrenRect.height }
    }

    // One "Sending payments" route under Your own node: its tag and its "i" beside the radio while
    // they fit, under it on a phone.
    component SendsOption: Flow {
        id: sendsOption
        property string via: ""
        property string label: ""
        property string note: ""
        Layout.fillWidth: true
        spacing: Theme.spacing.small
        LogosRadioButton { id: sendsRadio; width: Math.min(implicitWidth, sendsOption.width)
                           objectName: "localSends_" + sendsOption.via; checkable: false; checked: root.localSends === sendsOption.via
                           text: sendsOption.label; onClicked: if (!checked) root.setLocalSends(sendsOption.via) }
        Centred { line: sendsRadio.height; visible: root.sendsRecommended === sendsOption.via
                  LogosBadge { objectName: "localSendsRecommended_" + sendsOption.via; text: "Recommended"; color: Theme.palette.success } }
        Centred { line: sendsRadio.height
                  ChoiceInfo { objectName: "localSendsInfo_" + sendsOption.via; title: sendsOption.label
                               lines: [{ name: "localSendsNote_" + sendsOption.via, text: sendsOption.note }] } }
    }

    // One "Use Tor for" option: its label and tags, beside it while they fit, under it on a phone;
    // what happens, pros and cons behind its "i".
    component TorUseOption: Flow {
        id: option
        property string prefix: ""
        property string mode: ""
        property bool checked: false
        property bool choosable: true
        property bool explained: true
        // For a node you choose rather than one picked for you.
        property bool chosen: false
        signal picked()
        readonly property var copy: option.chosen
            ? Object.assign({}, root.torUseCopy[mode] || ({}), { happens: root.torUseChosenHappens[mode] })
            : (root.torUseCopy[mode] || ({}))
        Layout.fillWidth: true
        spacing: Theme.spacing.small
        LogosRadioButton { id: optionRadio; width: Math.min(implicitWidth, option.width)
                           objectName: option.prefix + option.mode; checkable: false; checked: option.checked
                           enabled: option.choosable; text: option.copy.label || ""; onClicked: option.picked() }
        Centred { line: optionRadio.height; visible: option.mode === "identifying"
                  LogosBadge { objectName: option.prefix + "recommended_" + option.mode; text: "Recommended"; color: Theme.palette.success } }
        Centred {
            line: optionRadio.height; visible: option.explained
            ChoiceInfo {
                objectName: option.prefix + "info_" + option.mode
                title: option.copy.label || ""
                lines: [["What happens", "happens_", option.copy.happens], ["Pros", "pros_", option.copy.pros], ["Cons", "cons_", option.copy.cons]]
                       .map(function (l) { return { name: option.prefix + l[1] + option.mode, text: "<b>" + l[0] + ":</b> " + (l[2] || "") } })
            }
        }
    }
    property string copied: ""
    Timer { id: copiedTimer; interval: 1400; onTriggered: root.copied = "" }
    function copyText(what, text) {
        if (!text) return
        clipHelper.text = text
        clipHelper.selectAll()
        clipHelper.copy()
        clipHelper.text = ""
        root.copied = what
        copiedTimer.restart()
    }
    function shortId(s) { return s && s.length > 20 ? s.slice(0, 10) + "…" + s.slice(-8) : (s || "") }
    function whenOf(ts) { return ts ? new Date(ts * 1000).toLocaleString(Qt.locale(), Locale.ShortFormat) : "—" }
    function xmrOf(atomic) { return root.ready ? backend.formatXmr(String(atomic || "0")) : "" }
    // monero zeroes an outgoing amount when every output came back to the same account, "so that
    // it's less confusing" (wallet2.cpp, process_new_transaction). The raw row then reads
    // −0.000000000000 XMR, which is faithful and unreadable: only the fee actually left.
    function isSelfSend(r) { return !!r && r.direction === "out" && r.amount === "0" }

    // ---- display helpers (ADR-0004, ADR-0007) ----
    // A send's error as phi_monero_wallet_backend gives it, except "unknown requestId": it started over
    // and no longer knows the send. Unconfirmed, nothing went out; confirmed, the outcome is unknown.
    function sendErrorText(e, confirmed) {
        if (e !== "unknown requestId") return e || ""
        return confirmed ? "The wallet backend restarted while sending it."
                         : "The wallet backend restarted, and this payment wasn't sent. Review it again."
    }
    // An XMR amount as people read it: the engine's 12 decimals without trailing zeros, at least one.
    function trimXmr(s) {
        var t = String(s === undefined || s === null ? "" : s).trim()
        if (t === "" || t.indexOf(".") < 0) return t
        t = t.replace(/0+$/, "")
        return t.charAt(t.length - 1) === "." ? t + "0" : t
    }
    // The network chip's state, said once (ADR-0002): what a person needs, not the heights.
    function chipState() {
        if (!root.ready) return "Connecting…"
        if (root.walletOpen) {
            if (root.engineBusy) return "Working…"
            if (status.route === "waiting_for_tor") return "Waiting for Tor"
            if (!root.engineConnected) {
                if (status.route === "catch_up" && status.synchronized) return "Moving to Tor…"
                if (root.connectGrace) return status.route === "tor" ? "Connecting over Tor…" : "Connecting…"
                return "Not connected"
            }
            if (!status.synchronized) return (status.route === "catch_up" ? "Catching up " : "Syncing ") + root.syncPct + "%"
            if (status.route === "tor") return "Over Tor"
            return node.mode === "local" ? "Your node" : "Synced"
        }
        if (root.nodeSetupNeeded) return "Not set up"
        if (node.mode === "local") return node.reachable === true ? "Your node" : "Your node: " + (((node.local || {}).state) || "not running")
        if (root.nodeWaitsForTor) return "Connecting over Tor" + (root.torProgress ? " " + root.torProgress : "…")
        if (node.reachable === false) return "Unreachable"
        if (node.reachable === true) return node.route === "proxied" ? "Over Tor" : "Direct"
        return "Connecting…"
    }
    function chipColor() { return root.chipColorFor(root.chipState()) }
    function chipColorFor(s) {
        if (s === "Not connected" || s === "Unreachable" || s.indexOf("Your node: ") === 0) return Theme.palette.error
        if (s === "Not set up" || s === "Waiting for Tor" || s.indexOf("Connecting") === 0 || s.indexOf("Moving") === 0 || s.indexOf("Catching up") === 0 || s.indexOf("Syncing") === 0)
            return Theme.palette.warning
        return root.displayedNetwork === "mainnet" ? Theme.palette.success : Theme.palette.accentOrange
    }
    // The chip's tooltip: the detail the chip leaves out.
    function chipDetail() {
        var lines = []
        if (root.walletOpen && !root.engineBusy)
            lines.push("Block " + (status.walletHeight || 0) + " of " + root.chainHeight + " (" + root.syncPct + "%)")
        lines.push(root.nodeLine())
        return lines.join("\n")
    }
    // The node line in words (ADR-0010); nodeLine() keeps the heights for the details.
    function plainNodeLine() {
        if (node.mode === "local") return root.nodeLine()
        if (node.reachable === true)
            return "Connected to " + (root.storedSource === "public-picked" ? "a public node" : "your chosen node") + ", "
                   + (node.route === "proxied" ? "over Tor" : "directly") + " · " + (node.rttMs || 0) + " ms"
        if (root.nodeWaitsForTor) return "Starting Tor to reach the node" + (root.torProgress ? " (" + root.torProgress + ")" : "") + "."
        return node.reachable === false ? "Can't reach the node" + (node.error ? ": " + node.error : "") : ""
    }
    // Which own address a string is, for Send (ADR-0008): -1 when it isn't this wallet's.
    function ownAddressIndex(a) {
        var t = String(a || "").trim()
        if (t === "" || !root.receiveRead) return -1
        if (t === receive.address) return 0
        var subs = receive.subaddresses || []
        for (var i = 0; i < subs.length; i++) if (subs[i].address === t) return subs[i].index
        return -1
    }
    // Subaddresses that have received a payment, read from Activity (the engine has no "used" flag).
    readonly property var usedSubaddresses: {
        var used = {}
        root.history.forEach(function (r) { if (r.direction === "in" && r.subaddrIndex !== undefined) used[r.subaddrIndex] = true })
        return used
    }
    // The newest subaddress nothing was paid to yet: what Receive leads with (ADR-0009). -1 if none.
    readonly property int freshSubaddress: {
        var subs = root.receiveRead ? (receive.subaddresses || []) : []
        for (var i = subs.length - 1; i > 0; i--)
            if (!root.usedSubaddresses[subs[i].index] && !root.appLabel(subs[i].label)) return subs[i].index
        return -1
    }
    // A label another app wrote as "app:rest" (Muster writes "muster:share"): the app, and the rest.
    function appLabel(l) { var m = String(l || "").match(/^([a-z][a-z0-9_-]{1,31}):(.*)$/); return m ? m[1] : "" }
    function labelRest(l) { var a = root.appLabel(l); return a ? String(l).slice(a.length + 1) : String(l || "") }
    // The address list as shown: the main address, then the newest first, so a new one is in view.
    readonly property var receiveRows: {
        var subs = root.receiveRead ? (receive.subaddresses || []).slice() : []
        return subs.sort(function (x, y) { return x.index === 0 ? -1 : y.index === 0 ? 1 : y.index - x.index })
    }
    readonly property var selectedSub: {
        var subs = root.receiveRead ? (receive.subaddresses || []) : []
        for (var i = 0; i < subs.length; i++) if (subs[i].index === root.selectedIndex) return subs[i]
        return ({})
    }
    // The main address alone, for a request that asks for no other.
    readonly property var shareMainRow: {
        var main = root.receiveRows.filter(function (r) { return r.index === 0 })
        return main.length ? main : [{ index: 0, address: "" }]
    }
    function addressTitle(sub) {
        if (!sub || sub.index === undefined) return ""
        if (sub.index === 0) return "Main address" + (sub.label && sub.label !== "Primary account" ? " · " + sub.label : "")
        var a = root.appLabel(sub.label)
        return a !== "" ? root.appName(a) + " · " + root.labelRest(sub.label) : (sub.label || "Address " + sub.index)
    }
    // Creating an address and saving a label each take seconds in the engine: the list says so until
    // the change shows in what the backend publishes, or 30 s pass.
    property bool creatingAddress: false
    property int createdFrom: 0
    property int justCreated: -1
    property int savingLabelIndex: -1
    property string savingLabelText: ""
    Timer { id: receiveWaitTimer; interval: 30000; onTriggered: { root.creatingAddress = false; root.savingLabelIndex = -1 } }
    function createAddress(label) {
        root.createdFrom = (receive.subaddresses || []).length
        root.creatingAddress = true
        receiveWaitTimer.restart()
        backend.createSubaddress(label)
    }
    function saveLabel(index, text) {
        root.labelIndex = -1
        root.savingLabelIndex = index
        root.savingLabelText = text
        receiveWaitTimer.restart()
        backend.setSubaddressLabel(index, text)
    }
    onReceiveChanged: {
        var subs = root.receiveRead ? (receive.subaddresses || []) : []
        if (root.creatingAddress && subs.length > root.createdFrom) {
            root.creatingAddress = false
            root.justCreated = subs[subs.length - 1].index
        }
        if (root.savingLabelIndex >= 0)
            for (var i = 0; i < subs.length; i++)
                if (subs[i].index === root.savingLabelIndex && (subs[i].label || "") === root.savingLabelText) root.savingLabelIndex = -1
    }
    function appName(a) { return a ? a.charAt(0).toUpperCase() + a.slice(1) : "" }
    function shortAddress(a) { var t = String(a || ""); return t.length > 24 ? t.slice(0, 10) + "…" + t.slice(-10) : t }
    function elideName(n) { return n.length > 20 ? n.slice(0, 19) + "…" : n }
    // The open wallet's description, as typed at Create: kept in the backend's registry (ADR-0006).
    readonly property string walletLabel: (status.meta && status.meta.label) ? String(status.meta.label) : ""

    // ---- first visit (ADR-0003) ----
    // An install from before "Use Tor for" keeps its routing, not chosen; direct is the one to point out.
    readonly property bool upgradedDirect: torUseUnchosen && torUseInfo.existing === true && torUse === "none"
    // Never weaker than what is stored: Everything stays Everything, otherwise Only what identifies you.
    readonly property string recommendedTorUse: torUse === "all" ? "all" : "identifying"
    function useRecommended() {
        root.resetNodeForm()
        root.saveNodeSetup(root.recommendedTorUse)
    }
    // A choice stored by a click says so (ADR-0011).
    property string torUseSaved: ""
    Timer { id: torUseSavedTimer; interval: 4000; onTriggered: root.torUseSaved = "" }
    // Drop a revealed secret whenever it stops being this wallet's, on this page — not only
    // when the user happens to press Hide or the one Close button. Any holder of either role
    // can close the session out from under this view.
    function closeSheets() {
        // Another wallet is open still, or again after a close that failed: the switch waits on its sheet.
        // (Not unlockSwitching: onWalletOpenChanged runs before that binding does.)
        if (!(root.unlockPending && root.walletOpen)) openWalletSheet.close()
        createSheet.close(); seedSheet.close(); addWalletSheet.close(); manageAddressesSheet.close()
        passwordSheet.close(); secretsSheet.close(); forgetSheet.close()
        keysSheet.close(); nodeSheet.close(); automateSheet.close()
    }
    onWalletOpenChanged: {
        root.hideSecret()
        if (root.walletOpen) { root.closeSheets(); if (root.pendingSend) root.fillPendingSend() }
        else {
            // A fill belongs to the wallet it was shown in: never carry it, unattributed, into the next.
            if (root.showFilledBy) { sendAddr.text = ""; sendAmt.text = "" }
            root.clearFilledBy()
            // Closing the wallet with a handed-over send still undecided declines it: the sheet lives
            // in the tab space, which is gone, and the requester should not wait out the preview.
            if (root.reviewingHandover && (root.send.state === "preparing" || root.send.state === "previewed"))
                backend.cancelSend()
        }
        // A share waiting comes up on the wallet that opened, and waits again when it closes.
        Qt.callLater(root.showShare)
    }
    onPageChanged: if (root.page !== 4) root.hideSecret()

    // The title row spans the window; the content under it is capped and centred at 560, like the
    // Bitcoin, Ethereum, Keycard and Signer apps (ADR-0001).
    readonly property int contentMax: 560
    // The sheets' widths beside a wide page; on a phone each is a sheet across the bottom.
    readonly property int sheetWidth: Theme.size.controlLarge * 12
    readonly property int wideSheetWidth: Theme.size.controlLarge * 15
    readonly property int formSheetWidth: Theme.size.controlLarge * 18
    ColumnLayout {
        anchors.fill: parent; anchors.margins: Theme.pageMargin(root.width)
        spacing: Theme.spacing.medium

        // Top bar, as in the Bitcoin and Ethereum wallets: title, help and one line on the left; view-only,
        // the network chip and the open wallet beside it while they fit, under it on a phone (ADR-0001).
        // The chip says the network and its state once (ADR-0002).
        LogosItemLayout {
            objectName: "headerRow"
            Layout.fillWidth: true
            ColumnLayout {
                spacing: 0
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spacing.small
                    LogosText { objectName: "walletTitle"; text: "Monero Wallet"; color: Theme.palette.text; font.pixelSize: Theme.typography.titleText
                                font.weight: Theme.typography.weightBold }
                    LogosInfoButton {
                        objectName: "walletHelp"
                        title: "Monero Wallet"
                        Accessible.name: "Help: Monero Wallet"
                        text: "Hold, send and receive Monero. Payments are private by default: the chain hides who paid whom and how much. "
                              + "The wallet reads the chain from your own node or from public nodes, set per network under the network chip."
                    }
                    Item { Layout.fillWidth: true }
                }
                LogosText { objectName: "walletSubtitle"; color: Theme.palette.textSecondary
                            font.pixelSize: Theme.typography.secondaryText; Layout.fillWidth: true; wrapMode: Text.Wrap
                            text: "Private payments: hold, send and receive Monero." }
                // Which module may use the open wallet, and until when: one line, so the header keeps its height.
                LogosText { objectName: "walletAccessLine"; visible: root.openSummary !== null; textFormat: Text.PlainText; Layout.fillWidth: true
                            elide: Text.ElideRight; maximumLineCount: 1; font.pixelSize: Theme.typography.secondaryText
                            color: root.openSummary ? root.endColor(root.openSummary.state) : Theme.palette.textSecondary
                            font.weight: root.openSummary && root.endStrong(root.openSummary.state) ? Theme.typography.weightBold : Font.Normal
                            text: root.openSummary ? root.openSummary.line : "" }
            }
            meta: [
                LogosBadge {
                    objectName: "hotBadge"
                    visible: root.openHot
                    text: "HOT"
                    color: Theme.palette.error
                },
                LogosBadge {
                    objectName: "viewOnlyBadge"
                    visible: root.viewOnly
                    text: "VIEW-ONLY"
                    color: Theme.palette.warning
                },
                // Network and state, as one chip: it opens the Network sheet (network, chain source, Tor).
                // Green = real coins, orange = a test network; yellow / red while something waits or fails.
                // The heights its tooltip adds are in the sheet and in Settings too.
                LogosBadge {
                    id: networkChip
                    objectName: "networkChip"
                    visible: root.ready
                    signal clicked()
                    onClicked: nodeSheet.open()
                    text: (root.displayedNetwork || "—") + (root.chipState() !== "" ? " · " + root.chipState() : "")
                    color: root.chipColor()
                    HoverHandler { id: networkChipHover; cursorShape: Qt.PointingHandCursor }
                    TapHandler { onTapped: networkChip.clicked() }
                    // Plain text, as the node's error in it comes from the node; one line, as the
                    // design system's tip is.
                    LogosToolTip { objectName: "networkChipTip"; text: root.chipDetail().replace(/\n/g, " · "); visible: networkChipHover.hovered
                                   delay: 400; placement: LogosToolTip.Bottom }
                    Accessible.name: "Network: " + text
                },
                // The open wallet as a pill: its name and a close icon, the way back to the list (ADR-0005).
                Rectangle {
                    id: walletPill
                    objectName: "walletPill"
                    visible: root.walletOpen || root.status.state === "opening" || root.status.state === "closing"
                    implicitHeight: Theme.size.controlXSmall + Theme.spacing.tiny
                    implicitWidth: pillRow.implicitWidth + Theme.spacing.large
                    radius: height / 2
                    // Hovering the close icon lights the whole pill, so it reads as "close this wallet".
                    color: pillClose.isActive ? Theme.palette.surface : "transparent"
                    border.width: Theme.size.borderWidth
                    border.color: pillClose.isActive ? Theme.palette.textTertiary : Theme.palette.border
                    HoverHandler { id: pillHover }
                    // Plain text: the label is user input.
                    LogosToolTip { objectName: "walletPillTip"; text: root.walletLabel !== "" ? root.walletLabel : "The open wallet"
                                   visible: pillHover.hovered && root.walletOpen; delay: 400; placement: LogosToolTip.Bottom }
                    RowLayout {
                        id: pillRow
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left; anchors.leftMargin: Theme.spacing.medium
                        spacing: Theme.spacing.tiny / 2
                        LogosText { objectName: "walletPillName"; textFormat: Text.PlainText; font.pixelSize: Theme.typography.secondaryText
                                    text: root.status.state === "opening" ? "Opening…" : root.status.state === "closing" ? "Closing…"
                                          : root.elideName(root.status.wallet || "") }
                        LogosIconButton {
                            id: pillClose
                            objectName: "closeWalletButton"
                            visible: root.walletOpen
                            flat: true; size: Theme.size.controlXSmall - Theme.spacing.tiny / 2; iconSize: Theme.size.iconXSmall
                            iconSource: LogosIcons.close
                            iconColor: isActive ? Theme.palette.text : Theme.palette.textTertiary
                            enabled: root.ready && !root.busy
                            Accessible.name: "Close wallet " + (root.status.wallet || "")
                            ToolTip.text: "Close wallet"; ToolTip.visible: hovered; ToolTip.delay: 400
                            onClicked: { root.hideSecret(); backend.closeWallet() }
                        }
                    }
                }
            ]
        }


        // ================= A WALLET IS OPEN =================
        LogosTabBar {
            id: tabs; visible: root.walletOpen; Layout.fillWidth: true
            // NOT `currentIndex: root.page`. TabBar assigns currentIndex itself on a click,
            // which breaks a declarative binding for good — after the first click the pane
            // still followed selectTab while the highlight stayed behind. The strip notifies,
            // selectTab assigns both. No loop: assigning an unchanged index emits nothing.
            onCurrentIndexChanged: root.selectTab(currentIndex)
            LogosTabButton { text: "Balance" }
            LogosTabButton { text: "Send" }
            LogosTabButton { text: "Receive" }
            LogosTabButton { text: "Activity" }
            LogosTabButton { text: "Settings" }
        }

        // Notices and errors sit under the tab bar, so the title and the tabs never move when one
        // comes or goes (ADR-0002).
        // A hot wallet says so on every tab while it is open, with Revoke: it is never easy to miss.
        LogosNotice {
            objectName: "hotNotice"
            Layout.fillWidth: true
            Layout.maximumWidth: root.contentMax; Layout.alignment: Qt.AlignHCenter
            severity: LogosNotice.Error
            shown: root.ready && root.openHot
            title: root.hotLine(root.openGrants)
            message: "While this wallet is open, " + root.openGrants.map(function (g) { return root.hotWords(g) }).join("; ")
                     + ", without anyone confirming. Its funds are at risk if that module, or whoever runs it, misbehaves: keep in it "
                     + "only what those duties need. " + root.revokeLimits + (root.automationNote !== "" ? " " + root.automationNote : "")
            actions: [ LogosButton { objectName: "hotRenewButton"; text: root.hotFirst ? root.renewWords(root.hotFirst) : "Renew"
                                     enabled: !!root.hotFirst && root.canRenew(root.status.wallet || "")
                                     onClicked: root.renewAccess(root.hotFirst) },
                       LogosButton { objectName: "hotRevokeButton"; text: "Revoke"; enabled: root.ready
                                     onClicked: root.revokeAutomation(root.status.wallet, "") } ]
        }
        // A grant that ended: it admits nothing, so the wallet is no longer hot because of it.
        LogosNotice {
            objectName: "endedNotice"
            Layout.fillWidth: true
            Layout.maximumWidth: root.contentMax; Layout.alignment: Qt.AlignHCenter
            severity: LogosNotice.Warning
            shown: root.ready && root.openExpired.length > 0
            title: root.openExpired.length > 0 ? root.shortModule(root.openExpired[0].module) + "'s access ended on " + root.openExpired[0].end.date
                                                 + (root.openExpired.length > 1 ? " (and " + (root.openExpired.length - 1) + " more, in Settings)" : "") : ""
            message: root.openExpired.length > 0 ? "Access ended. " + root.openExpired[0].module + " can no longer sign with this wallet or use it in any way. "
                                                   + "Renew it to let it carry on, or dismiss this." : ""
            actions: [ LogosButton { objectName: "endedRenewButton"; text: "Renew"; enabled: root.openExpired.length > 0 && root.canRenew(root.status.wallet || "")
                                     onClicked: root.renewAccess(root.openExpired[0]) },
                       LogosButton { objectName: "endedDismissButton"; text: "Dismiss"; enabled: root.ready && root.openExpired.length > 0
                                     onClicked: root.revokeAutomation(root.status.wallet, root.openExpired[0].module) } ]
        }
        LogosNotice {
            objectName: "nodeHoldsSendsNotice"
            Layout.fillWidth: true
            Layout.maximumWidth: root.contentMax; Layout.alignment: Qt.AlignHCenter
            shown: root.ready && root.nodeHoldsSends
            title: "Your node is waiting for Tor"
            // The Monero Node module's reason already says payments wait, and for what.
            message: (root.nodeInLogos.txProxyReason || "Payments you send wait in your node until it reaches Tor.")
                     + " In Activity they show as pending, and they don't go out over the ordinary network."
            actions: [ LogosButton { objectName: "nodeHoldsSendsButton"; text: "Open Monero Node"; enabled: root.ready
                                     onClicked: root.manageLocalNode() } ]
        }

        LogosText { objectName: "errorLine"; visible: root.ready && backend.lastError !== "" && !root.anySheetOpen; text: root.ready ? backend.lastError : ""; textFormat: Text.PlainText; wrapMode: Text.Wrap; Layout.fillWidth: true; color: Theme.palette.error
                    Layout.maximumWidth: root.contentMax; Layout.alignment: Qt.AlignHCenter }

        // A send whose outcome is unknown is reported HERE, above the tabs, not inside the Send
        // tab: the tab space is hidden whenever the wallet is not open, and the engine dying is
        // both what makes the outcome unknown AND what closes the wallet. Inside the sheet this
        // banner was invisible in exactly the case it exists for.
        // A LogosFrame with warning-coloured text, not a tinted Rectangle: the family paints no
        // coloured banner fills, and there is no token for one — the weight comes from the words
        // and from `palette.warning`, which stays legible on whatever the frame sits on.
        // The frame's contentItem, NOT a child: LogosFrame overrides none, so a plain child
        // would be laid out on top of the frame's own content item rather than inside it.
        LogosFrame {
            objectName: "sendUnknownBanner"
            visible: root.ready && send.state === "unknown"
            Layout.fillWidth: true
            Layout.maximumWidth: root.contentMax; Layout.alignment: Qt.AlignHCenter
            contentItem: ColumnLayout {
                spacing: Theme.spacing.tiny
                LogosText { text: "A transaction's outcome is unknown"; wrapMode: Text.Wrap; Layout.fillWidth: true; Layout.preferredWidth: 1
                            color: Theme.palette.warning }
                LogosText { objectName: "sendUnknownReason"; textFormat: Text.PlainText; wrapMode: Text.Wrap; Layout.fillWidth: true; Layout.preferredWidth: 1
                            color: Theme.palette.textSecondary; text: root.sendErrorText(send.error, true) }
                LogosText { wrapMode: Text.Wrap; Layout.fillWidth: true; Layout.preferredWidth: 1; color: Theme.palette.textSecondary
                            text: "Check Activity once the wallet re-syncs, before sending again." }
                LogosButton { objectName: "dismissUnknownButton"; text: "Dismiss"; onClicked: backend.dismissSend() }
            }
        }

        // ================= NO WALLET OPEN: the Wallets screen =================
        // Shaped like the keystore's Accounts screen: a heading, one row of actions, and the
        // list. The forms are modal sheets rather than a second tab strip — a six-tab strip
        // above a two-row list made the list look like one option among six, and left four
        // tabs' worth of empty form on screen whenever the user was not filling one in.
        ColumnLayout {
            objectName: "walletsPage"
            visible: root.ready && !root.walletOpen
            Layout.fillWidth: true; Layout.fillHeight: true
            Layout.maximumWidth: root.contentMax; Layout.alignment: Qt.AlignHCenter
            spacing: Theme.spacing.small

            // The list reloads when it is shown: wallet files can change outside this app (ADR-0006).
            onVisibleChanged: if (visible && root.ready) backend.clearAndRefresh()

            // Another app asked for an address or a transaction key, and no wallet is open to share it.
            LogosNotice {
                objectName: "shareWaitsNotice"
                Layout.fillWidth: true
                severity: LogosNotice.Warning
                shown: root.shareRequest !== "" && !root.walletOpen
                title: root.shareIsTxKey ? "A transaction key was asked for" : "An address was asked for"
                message: (root.backendShare.requester || "Another app")
                         + (root.shareIsTxKey ? " asks for the key of a payment you sent" : " asks for an address to be paid to")
                         + (root.backendShare.wallet ? ", from a wallet it named. Open that wallet to decide." : ". Open the wallet to use, then decide.")
                actions: [
                    LogosButton { objectName: "shareWaitsOpen"; visible: !!root.backendShare.wallet; text: "Open"
                                  onClicked: root.openWalletNamed(root.backendShare.wallet) },
                    LogosButton { objectName: "shareWaitsDecline"; text: "Decline"; onClicked: backend.dismissShare(root.shareRequest) }
                ]
            }

            // A module asked to use a wallet that is not open: opening it comes first, then the review.
            LogosNotice {
                objectName: "automateAskWaitsNotice"
                Layout.fillWidth: true
                severity: LogosNotice.Warning
                shown: root.automateAskStage === "open"
                title: "A module asked to use a wallet"
                message: (root.automateAsk.requester || "Another app") + " asks to let " + (root.automateAsk.module || "a module")
                         + " use the wallet “" + (root.automateAsk.wallet || "") + "”. Open it to see what is asked; nothing is allowed until you do."
                actions: [
                    LogosButton { objectName: "automateAskWaitsOpen"; text: "Open"; enabled: root.ready && !root.busy; onClicked: root.openForAutomateAsk() },
                    LogosButton { objectName: "automateAskWaitsDecline"; text: "Decline"; onClicked: backend.declineAutomate(root.automateAskRequest) }
                ]
            }

            // A network's first visit asks one thing (ADR-0003), as the Bitcoin wallet does: the
            // recommended setup in one tap, or the Network sheet to customise it. Wallets wait for it.
            LogosFrame {
                objectName: "quickSetup"
                visible: root.nodeSetupNeeded
                Layout.fillWidth: true
                contentItem: ColumnLayout {
                    spacing: Theme.spacing.small
                    LogosText { objectName: "quickSetupTitle"; text: "Connect to " + (root.torUseNetwork || "this network")
                                font.pixelSize: Theme.typography.subtitleText; font.weight: Theme.typography.weightBold; textFormat: Text.PlainText
                                Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap }
                    // An install from before this setting connected directly; say so before offering Tor.
                    LogosText {
                        objectName: "quickSetupText"
                        Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap
                        color: Theme.palette.textSecondary
                        text: (root.upgradedDirect ? "This wallet connected directly so far. " : "")
                              + (root.recommendedTorUse === "all"
                                 ? "Recommended: keep using Tor for everything, as you set it."
                                 : "Recommended: a public Monero node, with Tor for anything that identifies you. "
                                   + "Nobody learns your IP address with your payments, and there is nothing to set up.")
                    }
                    LogosText { objectName: "quickSetupNote"; visible: text !== "" && !nodeSheet.opened; Layout.fillWidth: true; Layout.preferredWidth: 1
                                wrapMode: Text.Wrap; textFormat: Text.PlainText; color: Theme.palette.error; text: root.nodeSetupNote }
                    // Side by side while they fit, stacked on a phone.
                    LogosButtonRow {
                        objectName: "quickSetupButtons"
                        Layout.fillWidth: true
                        stackOnPhone: false
                        alignment: Qt.AlignLeft
                        rightActions: [
                            LogosButton {
                                objectName: "quickSetupRecommended"
                                variant: LogosButton.Variant.Primary
                                text: root.torUseSending ? "Connecting…" : "Use recommended"
                                enabled: root.ready && !root.torUseSending
                                onClicked: root.useRecommended()
                            },
                            LogosButton {
                                objectName: "quickSetupCustomise"
                                text: "Customise…"
                                enabled: root.ready && !root.torUseSending
                                onClicked: nodeSheet.open()
                            }
                        ]
                    }
                }
            }

            Item { visible: root.nodeSetupNeeded; Layout.fillHeight: true; Layout.fillWidth: true }

            // Once set up: one way to add a wallet (ADR-0006); what can't act yet isn't shown.
            LogosItemLayout {
                objectName: "walletsHeader"
                Layout.fillWidth: true
                visible: !root.nodeSetupNeeded
                LogosText { text: "Wallets"; font.pixelSize: Theme.typography.subtitleText; font.weight: Theme.typography.weightBold }
                trailing: [ LogosButton { objectName: "addWalletButton"; text: "Add wallet"
                                          variant: LogosButton.Variant.Primary
                                          enabled: root.ready && !root.busy; onClicked: addWalletSheet.open() } ]
            }

            // One container for both the empty state and the list, so the empty state is
            // centred in the space the list would have filled rather than pinned to the top.
            Item {
                Layout.fillWidth: true; Layout.fillHeight: true
                visible: !root.nodeSetupNeeded

                LogosText {
                    objectName: "walletsEmpty"
                    anchors.centerIn: parent
                    width: Math.min(implicitWidth, parent.width)
                    wrapMode: Text.Wrap
                    horizontalAlignment: Text.AlignHCenter
                    visible: root.walletsOnNetwork.length === 0
                    color: Theme.palette.textSecondary
                    text: "No wallets on " + (root.activeNetwork || "this network") + " yet. Add one to start."
                }

                ListView {
                    objectName: "walletsList"
                    anchors.fill: parent
                    clip: true
                    spacing: Theme.spacing.small
                    model: root.walletsOnNetwork
                    // A card per wallet, tap to open (ADR-0006).
                    // Its name, then Forget and Open: beside it while they fit, under it on a phone.
                    delegate: LogosFrame {
                        id: walletCard
                        objectName: "walletCard_" + modelData.name
                        width: ListView.view.width
                        contentItem: LogosItemLayout {
                            spacing: Theme.spacing.small
                            ColumnLayout {
                                spacing: Theme.spacing.tiny / 2
                                // A wallet name is user-typed, so PlainText: LogosText is AutoText.
                                LogosText { text: modelData.name; textFormat: Text.PlainText; font.weight: Theme.typography.weightBold
                                            Layout.fillWidth: true; elide: Text.ElideRight }
                                LogosText { visible: !!modelData.label; text: modelData.label || ""; textFormat: Text.PlainText
                                            color: Theme.palette.textSecondary; Layout.fillWidth: true; elide: Text.ElideRight }
                                LogosText { text: (modelData.network || "Network checked when opened") + (modelData.viewOnly ? " · view-only" : "")
                                            textFormat: Text.PlainText; color: Theme.palette.textTertiary; font.pixelSize: Theme.typography.secondaryText }
                                // Hot: a module uses it, while it is open, without anyone confirming.
                                LogosText { objectName: "walletHot_" + modelData.name; visible: root.grantsOn(modelData.name).length > 0
                                            text: root.hotLine(root.grantsOn(modelData.name)) + ". Its funds are at risk while it is open. " + root.revokeLimits
                                            textFormat: Text.PlainText; color: Theme.palette.error; font.weight: Theme.typography.weightBold
                                            Layout.fillWidth: true; wrapMode: Text.Wrap }
                                // Which module may use it and until when, with Renew and Revoke; and what ended, with Renew and Dismiss.
                                Repeater {
                                    model: root.grantsOn(modelData.name)
                                    delegate: AccessRow {
                                        required property var modelData
                                        grant: modelData; tag: modelData.wallet + "_" + modelData.module
                                        canRenew: root.canRenew(modelData.wallet)
                                        revokeName: "revokeWallet_" + modelData.wallet + "_" + modelData.module
                                        onRenew: root.renewAccess(modelData)
                                        onRemove: root.revokeAutomation(modelData.wallet, modelData.module)
                                    }
                                }
                                Repeater {
                                    model: root.expiredOn(modelData.name)
                                    delegate: AccessRow {
                                        required property var modelData
                                        grant: modelData; ended: true; tag: modelData.wallet + "_" + modelData.module
                                        canRenew: root.canRenew(modelData.wallet)
                                        onRenew: root.renewAccess(modelData)
                                        onRemove: root.revokeAutomation(modelData.wallet, modelData.module)
                                    }
                                }
                            }
                            // The filler puts Forget and Open at the end of their line when they are under the name.
                            meta: [ Item { Layout.fillWidth: true }, LogosIconButton {
                                objectName: "forgetWallet_" + modelData.name
                                visible: root.canForget
                                flat: true
                                iconSource: LogosIcons.trash
                                iconColor: isActive ? Theme.palette.error : Theme.palette.textTertiary
                                enabled: root.ready && !root.busy
                                Accessible.name: "Forget wallet " + modelData.name
                                ToolTip.text: "Forget this wallet"; ToolTip.visible: hovered; ToolTip.delay: 400
                                onClicked: { root.forgetTarget = modelData.name; forgetSheet.open() }
                            }, LogosButton {
                                objectName: "openWallet_" + modelData.name
                                text: "Open"
                                enabled: root.ready && !root.busy
                                onClicked: root.openWalletNamed(modelData.name)
                            } ]
                        }
                        TapHandler { enabled: root.ready && !root.busy
                                     onTapped: root.openWalletNamed(modelData.name) }
                    }
                }
            }
        }

        StackLayout {
            visible: root.walletOpen
            Layout.fillWidth: true; Layout.fillHeight: true
            currentIndex: root.page

            // Balance (ADR-0007): one card, trimmed amounts, "Available" for what can be spent now.
            // No Refresh: the backend follows balance events and polls every 3 s behind them.
            Item {
            ColumnLayout {
                anchors.top: parent.top
                anchors.horizontalCenter: parent.horizontalCenter
                width: Math.min(root.contentMax, parent.width)
                spacing: Theme.spacing.medium
                LogosStatCard {
                    objectName: "balanceCard"
                    Layout.fillWidth: true
                    // A big balance shrinks to fit a phone rather than hiding digits behind an ellipsis.
                    valueFontSizeMode: Text.HorizontalFit
                    label: "Balance"
                    value: root.balancesRead ? root.trimXmr(balances.balanceXmr) + " XMR" : "— XMR"
                    caption: !root.balancesRead ? "Read once the wallet has synced"
                             : balances.balance === balances.unlocked ? "All of it is available"
                             : "Available now: " + root.trimXmr(balances.unlockedXmr) + " XMR"
                }
                LogosText { objectName: "balanceText"; visible: false; textFormat: Text.PlainText
                            text: root.balancesRead ? (root.trimXmr(balances.balanceXmr) + " XMR") : "— XMR" }
                LogosText { objectName: "unlockedText"; visible: false; textFormat: Text.PlainText
                            text: root.balancesRead ? ("Available: " + root.trimXmr(balances.unlockedXmr) + " XMR") : "Available: —" }
                // Catching up or waiting for Tor, said under the balance it limits, not above the tabs.
                LogosText { objectName: "torRouteLine"; visible: root.walletOpen && text !== ""; text: root.routeLine(); textFormat: Text.PlainText
                            wrapMode: Text.Wrap; Layout.fillWidth: true; Layout.preferredWidth: 1; color: Theme.palette.textSecondary }
                RowLayout {
                    visible: root.balancesRead && balances.balance !== balances.unlocked
                    Layout.fillWidth: true
                    spacing: Theme.spacing.tiny
                    LogosText { objectName: "lockedNote"; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap; color: Theme.palette.textSecondary
                                text: "Money you just received can be spent after 10 confirmations, about 20 minutes." }
                    LogosInfoButton {
                        objectName: "lockedInfo"
                        title: "Why some money waits"
                        text: "A Monero payment can be spent once 10 more blocks are on top of it, about 20 minutes. "
                              + "It protects the payment against the chain being reorganised underneath it."
                    }
                }
            }
            }

            // Send (ADR-0008): framed Recipient / Amount / Fee blocks as in the Bitcoin and Ethereum wallets,
            // a reason whenever Review is off, then one card for confirming and one for the result.
            ScrollView {
                id: sendScroll
                clip: true
                contentWidth: availableWidth
                ColumnLayout {
                    // The column centred in a full-width scroll area, so the bar sits at the edge (ADR-0001).
                    readonly property real room: sendScroll.availableWidth - sendScroll.effectiveScrollBarWidth
                    width: Math.min(root.contentMax, room)
                    x: (room - width) / 2
                    spacing: Theme.spacing.small
                    LogosNotice { objectName: "viewOnlySendNote"; Layout.fillWidth: true; shown: root.viewOnly
                                  title: "View-only wallet"; message: "It can see payments but not spend: it has no spend key." }
                    // Another app filled these (monero.wallet.send): who asked, above what they asked for,
                    // gone once the person types over either field.
                    LogosNotice { objectName: "sendFilledBy"; Layout.fillWidth: true; severity: LogosNotice.Warning
                                  shown: root.showFilledBy && !root.reviewingHandover
                                  message: "Filled in by " + (root.filledBy || "another app") + ". Check the address and amount: nothing is sent unless you review and confirm here." }
                    LogosFrame {
                        objectName: "sendRecipientCard"
                        // Hidden while a send is on the card below, a handed-over one included: the form
                        // holds what the person typed, not what they are asked to approve.
                        visible: !root.sendOpen
                        Layout.fillWidth: true
                        contentItem: ColumnLayout {
                            spacing: Theme.spacing.small
                            LogosText { text: "Recipient"; font.weight: Theme.typography.weightBold }
                            LogosTextField { id: sendAddr; objectName: "sendAddressField"; placeholderText: "A Monero address"
                                             Layout.fillWidth: true; enabled: !root.viewOnly && !root.sendOpen }
                            LogosText { objectName: "sendOwnAddressNote"; visible: root.ownAddressIndex(sendAddr.text) >= 0
                                        Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap; color: Theme.palette.textSecondary
                                        text: "This is one of your own addresses: the money comes back to this wallet, less the fee." }
                        }
                    }
                    LogosFrame {
                        objectName: "sendAmountCard"
                        visible: !root.sendOpen
                        Layout.fillWidth: true
                        contentItem: ColumnLayout {
                            spacing: Theme.spacing.small
                            LogosText { text: "Amount"; font.weight: Theme.typography.weightBold }
                            LogosTextField { id: sendAmt; objectName: "sendAmountField"; placeholderText: "0.0 XMR"; Layout.fillWidth: true
                                             enabled: !root.viewOnly && !root.sendOpen
                                             validator: RegularExpressionValidator { regularExpression: /^[0-9]*\.?[0-9]{0,12}$/ } }
                            LogosText { objectName: "sendAvailable"; Layout.fillWidth: true; color: Theme.palette.textSecondary
                                        textFormat: Text.PlainText
                                        text: root.balancesRead ? "Available: " + root.trimXmr(balances.unlockedXmr) + " XMR" : "Available: —" }
                            // The fee priority as one row of radio buttons, as in the Ethereum wallet (ADR-0008).
                            // Monero's engine prices the fee only when it builds the payment, so the amount
                            // shows on the confirm card. `prioIndex` 0..3 = Default/Low/Medium/High.
                            // A Flow, so the four options wrap on a phone instead of widening the block.
                            Flow {
                                id: prio
                                objectName: "priorityRow"
                                property int prioIndex: 0
                                Layout.topMargin: Theme.spacing.small
                                Layout.fillWidth: true
                                spacing: Theme.spacing.medium
                                LogosText { text: "Fee"; color: Theme.palette.textSecondary; font.pixelSize: Theme.typography.secondaryText
                                            height: Theme.size.controlSmall; verticalAlignment: Text.AlignVCenter }
                                Repeater {
                                    model: ["Default", "Low", "Medium", "High"]
                                    LogosRadioButton {
                                        required property string modelData
                                        required property int index
                                        objectName: "priority" + modelData
                                        text: modelData
                                        checkable: false
                                        checked: prio.prioIndex === index
                                        enabled: !root.sendOpen
                                        onClicked: prio.prioIndex = index
                                    }
                                }
                            }
                            LogosText { Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap; color: Theme.palette.textTertiary
                                        font.pixelSize: Theme.typography.secondaryText
                                        text: "Low is cheapest and can take longer when the chain is busy. You see the fee before you confirm." }
                        }
                    }
                    LogosText { objectName: "sendError"; visible: root.ready && backend.sendError !== ""; text: root.ready ? root.sendErrorText(backend.sendError, false) : ""; textFormat: Text.PlainText; color: Theme.palette.error; wrapMode: Text.Wrap; Layout.fillWidth: true; Layout.preferredWidth: 1 }
                    LogosText { objectName: "sendWaitNote"; visible: status.waitingForTor === true && !root.sendOpen; wrapMode: Text.Wrap; Layout.fillWidth: true; Layout.preferredWidth: 1
                                color: Theme.palette.textSecondary; text: "You can send once the wallet has moved to Tor." }
                    LogosButton {
                        objectName: "reviewButton"; text: "Review"
                        visible: !root.sendOpen
                        Layout.fillWidth: true
                        variant: LogosButton.Variant.Primary
                        enabled: root.ready && !root.viewOnly && !root.sendOpen && status.waitingForTor !== true
                                 && sendAddr.text !== "" && sendAmt.text !== "" && sendAmt.text !== "."
                        onClicked: backend.prepareSend(JSON.stringify({ address: sendAddr.text.trim(), amountXmr: sendAmt.text, priority: prio.prioIndex }))
                    }
                    // The confirm card, then the result card. What it governs is BROADCAST: the engine signed at build.
                    LogosFrame {
                        objectName: "sendCard"
                        visible: root.sendOpen
                        Layout.fillWidth: true
                        contentItem: ColumnLayout {
                            spacing: Theme.spacing.small
                            LogosText { objectName: "reviewRequester"; visible: root.reviewingHandover; textFormat: Text.PlainText
                                        wrapMode: Text.Wrap; Layout.fillWidth: true; Layout.preferredWidth: 1; color: Theme.palette.warning
                                        text: (send.requester ? "Prepared by " + send.requester
                                                              : "Sent here for review by " + (root.backendReview.requester || "another app"))
                                              + ". It was prepared outside this wallet: check the address and amount. Nothing is sent unless you confirm here." }
                            // monero.wallet.review_send with exactAmount: the backend shows only a preview that is.
                            LogosText { objectName: "reviewExactLine"; visible: root.reviewingHandover && !!root.backendReview.exactAmount
                                        textFormat: Text.PlainText; wrapMode: Text.Wrap; Layout.fillWidth: true; Layout.preferredWidth: 1
                                        color: Theme.palette.textSecondary
                                        text: "One transaction for exactly " + (root.backendReview.exactAmount || "") + " XMR, as "
                                              + (root.backendReview.requester || "the app") + " asks. The fee comes on top." }
                            LogosText { objectName: "sendState"; textFormat: Text.PlainText; font.pixelSize: Theme.typography.subtitleText; font.weight: Theme.typography.weightBold
                                        text: send.state === "preparing" ? "Preparing your payment…"
                                              : send.state === "previewed" ? "Confirm payment"
                                              : send.state === "committing" ? "Sending…"
                                              : send.state === "sent" ? (root.nodeHoldsSends ? "Waiting in your node" : "Sent")
                                              : send.state === "failed" ? "Not sent" : (send.state || "") }
                            LogosText { visible: send.state === "preparing"; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap
                                        color: Theme.palette.textTertiary; font.pixelSize: Theme.typography.secondaryText
                                        text: "Monero mixes your coins with decoys from the chain, so nobody can tell which ones you spent. This takes a few seconds." }
                            GridLayout {
                                visible: !!root.sendPreview
                                columns: 2; columnSpacing: Theme.spacing.medium; rowSpacing: Theme.spacing.tiny
                                Layout.fillWidth: true
                                LogosText { text: "To"; color: Theme.palette.textSecondary }
                                LogosText { objectName: "previewTo"; textFormat: Text.PlainText; wrapMode: Text.WrapAnywhere; Layout.fillWidth: true; Layout.preferredWidth: 1
                                            text: root.sendPreview ? (root.sendToSelf ? "Your own address · " : "") + root.sendPreview.destination : "" }
                                LogosText { text: "Amount"; color: Theme.palette.textSecondary }
                                LogosText { objectName: "previewAmount"; textFormat: Text.PlainText
                                            text: root.sendPreview ? root.trimXmr(root.sendPreview.amountXmr) + " XMR" : "" }
                                LogosText { text: "Fee"; color: Theme.palette.textSecondary }
                                LogosText { objectName: "previewFee"; textFormat: Text.PlainText
                                            text: root.sendPreview ? root.trimXmr(root.sendPreview.feeXmr) + " XMR" : "" }
                                LogosText { text: "Total"; color: Theme.palette.textSecondary; font.weight: Theme.typography.weightBold }
                                LogosText { objectName: "previewTotal"; textFormat: Text.PlainText; font.weight: Theme.typography.weightBold
                                            text: root.sendPreview ? root.trimXmr(root.sendPreview.totalXmr) + " XMR" : "" }
                            }
                            // The wallet had to split it: each part pays a share of the amount, with its own fee.
                            LogosText { objectName: "previewTxCount"; visible: !!root.sendPreview && Number(root.sendPreview.txCount || 1) > 1
                                        wrapMode: Text.Wrap; Layout.fillWidth: true; Layout.preferredWidth: 1; color: Theme.palette.textSecondary
                                        text: root.sendPreview ? "It goes out as " + Number(root.sendPreview.txCount || 1) + " transactions." : "" }
                            // The privacy the Network sheet promised, said where it matters.
                            LogosText { objectName: "sendRouteLine"; visible: send.state === "previewed" && text !== ""; Layout.fillWidth: true; Layout.preferredWidth: 1
                                        wrapMode: Text.Wrap; color: Theme.palette.textSecondary
                                        text: root.nodeHoldsSends || root.localSends === "node" ? "It goes out through your node."
                                              : status.route === "tor" ? "It goes out over Tor: the node never sees your IP address."
                                              : status.route === "direct" ? "It goes out directly: the node can see your IP address." : "" }
                            LogosText { objectName: "sendSentLine"; visible: send.state === "sent"; textFormat: Text.PlainText
                                        wrapMode: Text.Wrap; Layout.fillWidth: true; Layout.preferredWidth: 1; color: Theme.palette.textSecondary
                                        text: (root.nodeHoldsSends ? "Handed to your node, which holds it until it reaches Tor."
                                                                   : "It is on its way; it shows in Activity.")
                                              + (send.txids ? "" : " Its transaction ID appears in Activity once the wallet re-syncs.") }
                            RowLayout {
                                visible: send.state === "sent" && !!send.txids
                                Layout.fillWidth: true
                                LogosText { objectName: "sentTxid"; textFormat: Text.PlainText; Layout.fillWidth: true; elide: Text.ElideMiddle
                                            color: Theme.palette.textTertiary; text: send.txids ? "Transaction " + send.txids : "" }
                                LogosCopyButton { objectName: "copySentTxid"; value: send.txids || ""; Accessible.name: "Copy transaction ID" }
                            }
                            // Side by side while they fit, stacked where they don't.
                            LogosButtonRow {
                                objectName: "sendButtons"
                                Layout.fillWidth: true
                                stackOnPhone: false
                                alignment: Qt.AlignLeft
                                rightActions: [
                                    LogosButton { objectName: "confirmSendButton"; text: "Send"; variant: LogosButton.Variant.Primary
                                                  visible: send.state === "previewed"; onClicked: backend.confirmSend() },
                                    LogosButton {
                                        objectName: "viewInActivityButton"
                                        text: "View in Activity"
                                        visible: send.state === "sent"
                                        onClicked: { backend.dismissSend(); root.selectTab(3) }
                                    },
                                    LogosButton {
                                        objectName: "sendDismissButton"
                                        text: root.sendLive ? "Cancel" : "Done"
                                        visible: send.state !== "committing"
                                        onClicked: { if (root.sendLive) backend.cancelSend(); else backend.dismissSend() }
                                    }
                                ]
                            }
                        }
                    }
                    // A payment that went out clears the form, so it can't be sent twice by accident (ADR-0008).
                    Connections {
                        target: root
                        function onSendChanged() {
                            // A handed-over send never came from the form, so the form keeps its text.
                            if (!root.reviewingHandover && (root.send.state === "sent" || root.send.state === "unknown")) { sendAddr.text = ""; sendAmt.text = "" }
                        }
                    }
                }
            }

            // Receive (ADR-0009): two blocks, the address and a request for an amount, then the list of
            // addresses, newest first. The QR, the request and every copy follow the selected address.
            ScrollView {
                id: receiveScroll
                clip: true
                contentWidth: availableWidth
                ColumnLayout {
                    id: receivePane
                    readonly property real room: receiveScroll.availableWidth - receiveScroll.effectiveScrollBarWidth
                    width: Math.min(root.contentMax, room)
                    x: (room - width) / 2
                    spacing: Theme.spacing.small

                    // Receive leads with a fresh subaddress, once per open wallet; the person's own pick stays.
                    property bool picked: false
                    Connections {
                        target: root
                        function onWalletOpenChanged() { receivePane.picked = false }
                        function onFreshSubaddressChanged() { receivePane.pickFresh() }
                    }
                    function pickFresh() {
                        if (receivePane.picked || !root.walletOpen || !root.receiveRead) return
                        if (root.freshSubaddress > 0 && root.selectedIndex === 0) backend.selectSubaddress(root.freshSubaddress)
                        receivePane.picked = true
                    }
                    onVisibleChanged: if (visible) pickFresh()

                    // Which address, as a dropdown, and Manage addresses beside it while they fit, under it on a
                    // phone (ADR-0009): the list, New address and labels live in their own sheet.
                    LogosItemLayout {
                        objectName: "addressPickerRow"
                        Layout.fillWidth: true
                        spacing: Theme.spacing.small
                        // Two lines per address, the label and the address shortened (ADR-0009): a picker of its
                        // own, styled as a LogosComboBox, since that one draws a single line.
                        Rectangle {
                            id: addressPicker
                            objectName: "addressPicker"
                            // As wide as the column: the whole line once Manage addresses goes under it.
                            implicitWidth: root.contentMax
                            implicitHeight: Theme.size.controlXLarge + Theme.spacing.small
                            radius: Theme.spacing.small
                            color: Theme.palette.surface
                            border.width: Theme.size.borderWidth
                            border.color: pickerHover.hovered || addressMenu.opened ? Theme.palette.textTertiary : Theme.palette.border
                            HoverHandler { id: pickerHover; cursorShape: Qt.PointingHandCursor }
                            TapHandler { onTapped: addressMenu.opened ? addressMenu.close() : addressMenu.popupUnder(addressPicker) }
                            Accessible.role: Accessible.ComboBox
                            Accessible.name: "Address: " + root.addressTitle(root.selectedSub)
                            RowLayout {
                                id: pickerRow
                                anchors.fill: parent; anchors.leftMargin: Theme.spacing.medium; anchors.rightMargin: Theme.spacing.medium
                                spacing: Theme.spacing.small
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 0
                                    LogosText { objectName: "addressPickerTitle"; Layout.fillWidth: true; elide: Text.ElideRight; textFormat: Text.PlainText
                                                text: root.addressTitle(root.selectedSub) + (root.usedSubaddresses[root.selectedIndex] ? " · received" : "") }
                                    LogosText { Layout.fillWidth: true; elide: Text.ElideRight; textFormat: Text.PlainText
                                                color: Theme.palette.textTertiary; font.pixelSize: Theme.typography.secondaryText
                                                text: root.shortAddress(root.selectedAddress) }
                                }
                                LogosText { text: "▾"; color: Theme.palette.textSecondary }
                            }
                            // The addresses, two lines each: under the picker, or a sheet across the bottom on a phone.
                            LogosMenu {
                                id: addressMenu
                                objectName: "addressMenu"
                                onAboutToShow: if (!sheet) width = addressPicker.width
                                ColumnLayout {
                                    spacing: 0
                                    // Many addresses scroll rather than growing the menu past the window.
                                    LogosScrollView {
                                        id: addressScroll
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: Math.min(addressColumn.implicitHeight, root.contentMax * 2 / 3)
                                        ColumnLayout {
                                            id: addressColumn
                                            width: addressScroll.availableWidth
                                            spacing: 0
                                            Repeater {
                                                model: root.receiveRows
                                                delegate: Rectangle {
                                                    id: pickRow
                                                    required property var modelData
                                                    objectName: "addressMenuRow_" + modelData.index
                                                    Layout.fillWidth: true
                                                    implicitHeight: pickCol.implicitHeight + Theme.spacing.small * 2
                                                    radius: Theme.spacing.radiusSmall
                                                    color: modelData.index === root.selectedIndex || rowHover.hovered ? Theme.palette.background : "transparent"
                                                    HoverHandler { id: rowHover }
                                                    TapHandler { onTapped: { backend.selectSubaddress(pickRow.modelData.index); addressMenu.close() } }
                                                    ColumnLayout {
                                                        id: pickCol
                                                        anchors.verticalCenter: parent.verticalCenter
                                                        anchors.left: parent.left; anchors.right: parent.right
                                                        anchors.leftMargin: Theme.spacing.medium; anchors.rightMargin: Theme.spacing.medium
                                                        spacing: 0
                                                        LogosText { Layout.fillWidth: true; elide: Text.ElideRight; textFormat: Text.PlainText
                                                                    font.weight: pickRow.modelData.index === root.selectedIndex ? Theme.typography.weightBold : Theme.typography.weightRegular
                                                                    text: root.addressTitle(pickRow.modelData) + (root.usedSubaddresses[pickRow.modelData.index] ? " · received" : "") }
                                                        LogosText { Layout.fillWidth: true; elide: Text.ElideRight; textFormat: Text.PlainText
                                                                    color: Theme.palette.textTertiary; font.pixelSize: Theme.typography.secondaryText
                                                                    text: root.shortAddress(pickRow.modelData.address) }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        meta: [ LogosButton { objectName: "manageAddressesButton"; text: "Manage addresses"; onClicked: manageAddressesSheet.open() } ]
                    }

                    // ---- the address ----
                    LogosFrame {
                        objectName: "receiveAddressCard"
                        Layout.fillWidth: true
                        contentItem: ColumnLayout {
                            spacing: Theme.spacing.small
                            LogosText { objectName: "receiveAddressTitle"; font.weight: Theme.typography.weightBold; textFormat: Text.PlainText
                                        Layout.fillWidth: true; elide: Text.ElideRight
                                        text: root.selectedIndex === 0 ? "Main address" : root.addressTitle(root.selectedSub) }
                            LogosText { objectName: "receiveIntro"; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap; color: Theme.palette.textSecondary
                                        font.pixelSize: Theme.typography.secondaryText
                                        text: root.selectedIndex === 0
                                              ? "Anyone you give it to can link your payments together. For more privacy, give each payer a new address (Manage addresses): they all arrive in this wallet."
                                              : "Give it to one payer. Each payer gets their own; they all arrive in this wallet, and nobody can tell they belong together." }
                            // As in the Ethereum wallet's Receive: the QR centred, the whole address under it,
                            // and Copy as an icon right after it (ADR-0009).
                            QrView { objectName: "qrBox"; Layout.alignment: Qt.AlignHCenter; Layout.topMargin: Theme.spacing.small
                                     visible: !!qr && wantAmt.text === ""; Layout.bottomMargin: Theme.spacing.medium }
                            RowLayout {
                                Layout.alignment: Qt.AlignHCenter
                                Layout.maximumWidth: parent.width
                                spacing: Theme.spacing.tiny
                                LogosSelectableText { objectName: "receiveAddress"; Layout.fillWidth: true; Layout.maximumWidth: root.addressMax
                                                      horizontalAlignment: Text.AlignHCenter; wrapMode: TextEdit.WrapAnywhere
                                                      font.family: Theme.typography.mono; font.pixelSize: Theme.typography.secondaryText
                                                      text: root.receiveRead ? (root.selectedAddress || "—") : "—" }
                                LogosCopyButton { objectName: "copyAddressButton"; value: root.selectedAddress; enabled: !!root.selectedAddress
                                                  Layout.alignment: Qt.AlignVCenter
                                                  Accessible.name: "Copy address"; ToolTip.text: "Copy address"; ToolTip.visible: hovered; ToolTip.delay: 400 }
                            }
                        }
                    }

                    // ---- a request for an amount ----
                    LogosFrame {
                        objectName: "paymentRequestCard"
                        Layout.fillWidth: true
                        contentItem: ColumnLayout {
                            spacing: Theme.spacing.small
                            LogosText { text: "Request an amount"; font.weight: Theme.typography.weightBold }
                            LogosText { Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap; color: Theme.palette.textSecondary
                                        font.pixelSize: Theme.typography.secondaryText
                                        text: "Optional. A wallet that scans the request fills in the amount for this address." }
                            // Clear is an icon inside the field, not a button beside it.
                            LogosTextField {
                                id: wantAmt; objectName: "receiveAmountField"; placeholderText: "0.0 XMR"
                                Layout.fillWidth: true
                                rightPadding: text !== "" ? Theme.size.controlMedium : leftPadding
                                validator: RegularExpressionValidator { regularExpression: /^[0-9]*\.?[0-9]{0,12}$/ }
                                onTextChanged: backend.setReceiveAmount(text)
                                LogosIconButton {
                                    objectName: "receiveAmountClear"
                                    visible: wantAmt.text !== ""
                                    anchors.right: parent.right; anchors.rightMargin: Theme.spacing.small
                                    anchors.verticalCenter: parent.verticalCenter
                                    flat: true; size: Theme.size.controlXSmall; iconSize: Theme.size.iconXSmall
                                    iconSource: LogosIcons.close
                                    Accessible.name: "Clear the amount"
                                    onClicked: wantAmt.text = ""
                                }
                            }
                            QrView { objectName: "qrBoxRequest"; Layout.alignment: Qt.AlignHCenter; Layout.topMargin: Theme.spacing.small
                                     visible: !!qr && wantAmt.text !== ""; Layout.bottomMargin: Theme.spacing.medium }
                            RowLayout {
                                visible: wantAmt.text !== ""
                                Layout.alignment: Qt.AlignHCenter
                                Layout.maximumWidth: parent.width
                                spacing: Theme.spacing.tiny
                                LogosSelectableText { objectName: "receiveUriText"; Layout.fillWidth: true; Layout.maximumWidth: root.addressMax
                                                      horizontalAlignment: Text.AlignHCenter; wrapMode: TextEdit.WrapAnywhere
                                                      font.family: Theme.typography.mono; font.pixelSize: Theme.typography.secondaryText
                                                      text: root.ready ? (backend.receiveUri || "—") : "—" }
                                LogosCopyButton { objectName: "copyUriButton"; value: root.ready ? backend.receiveUri : ""
                                                  enabled: root.ready && backend.receiveUri !== ""; Layout.alignment: Qt.AlignVCenter
                                                  Accessible.name: "Copy payment request"; ToolTip.text: "Copy request"; ToolTip.visible: hovered; ToolTip.delay: 400 }
                            }
                        }
                    }

                }
            }

            // Activity — a row expands into the detail monero-wallet-gui shows on a transaction:
            // date, amount, fee, confirmations, blockheight, payment ID, destinations, txid.
            ColumnLayout {
                LogosText { objectName: "historyEmpty"; visible: root.historyRead && root.history.length === 0; text: "No transactions yet."
                            Layout.fillWidth: true; Layout.maximumWidth: root.contentMax; Layout.alignment: Qt.AlignHCenter }
                LogosText { visible: !root.historyRead; text: "—"; Layout.fillWidth: true; Layout.maximumWidth: root.contentMax; Layout.alignment: Qt.AlignHCenter }
                LogosText { objectName: "copiedNoteActivity"; visible: root.copied !== ""; color: Theme.palette.textSecondary
                            textFormat: Text.PlainText; text: root.copied + " copied to the clipboard"
                            Layout.fillWidth: true; Layout.maximumWidth: root.contentMax; Layout.alignment: Qt.AlignHCenter }
                ListView {
                    objectName: "historyList"
                    Layout.fillWidth: true; Layout.fillHeight: true; clip: true
                    spacing: Theme.spacing.small
                    model: root.history
                    ScrollBar.vertical: LogosScrollBar {}
                    // A card per payment, tap for its details (ADR-0012), as in the Bitcoin wallet's Activity.
                    // The list spans the width (its bar at the edge); each card sits in the centred 560 column.
                    delegate: Item {
                        id: txSlot
                        required property var modelData
                        width: ListView.view.width
                        implicitHeight: txRow.implicitHeight
                    LogosFrame {
                        id: txRow
                        readonly property var modelData: txSlot.modelData
                        width: Math.min(root.contentMax, txSlot.width - Theme.spacing.large)
                        anchors.horizontalCenter: parent.horizontalCenter
                        readonly property bool open: root.openTx === modelData.txid
                        readonly property bool self: root.isSelfSend(modelData)
                        readonly property bool incoming: modelData.direction === "in"
                        TapHandler { onTapped: root.openTx = (root.openTx === modelData.txid ? "" : modelData.txid) }
                        contentItem: ColumnLayout {
                            id: txCol
                            spacing: Theme.spacing.tiny
                            // The kind and the amount on one line; the date beside the kind, or under it on a phone.
                            LogosItemLayout {
                                Layout.fillWidth: true
                                spacing: Theme.spacing.small
                                LogosText { objectName: "txKind"; textFormat: Text.PlainText; font.weight: Theme.typography.weightBold
                                            elide: Text.ElideRight
                                            text: txRow.self ? "To yourself" : txRow.incoming ? "Received" : "Sent" }
                                meta: [ LogosText { textFormat: Text.PlainText; color: Theme.palette.textTertiary; font.pixelSize: Theme.typography.secondaryText
                                                    text: root.whenOf(modelData.timestamp) } ]
                                // The amount that moved; to yourself, only the fee left the wallet.
                                trailing: [ LogosText { objectName: "txAmount"; textFormat: Text.PlainText
                                                        color: txRow.incoming ? Theme.palette.success : Theme.palette.text
                                                        text: txRow.self ? "−" + root.trimXmr(modelData.feeXmr) + " XMR fee"
                                                              : (txRow.incoming ? "+" : "−") + root.trimXmr(modelData.amountXmr) + " XMR" } ]
                            }
                            LogosText { objectName: "txState"; textFormat: Text.PlainText; font.pixelSize: Theme.typography.secondaryText
                                        color: modelData.failed ? Theme.palette.error
                                               : (modelData.pending || modelData.confirmations < 10) ? Theme.palette.warning : Theme.palette.textTertiary
                                        text: modelData.failed ? "Failed"
                                              : modelData.pending ? "Pending, not in a block yet"
                                              : modelData.confirmations < 10 ? "Confirming · " + modelData.confirmations + " of 10"
                                              : "Confirmed" }
                            GridLayout {
                                visible: txRow.open
                                columns: 2; columnSpacing: Theme.spacing.medium; rowSpacing: Theme.spacing.tiny
                                Layout.fillWidth: true
                                LogosText { text: "Date"; color: Theme.palette.textTertiary; font.pixelSize: Theme.typography.secondaryText }
                                LogosText { textFormat: Text.PlainText; font.pixelSize: Theme.typography.secondaryText; text: root.whenOf(modelData.timestamp) }
                                LogosText { text: "Amount"; color: Theme.palette.textTertiary; font.pixelSize: Theme.typography.secondaryText }
                                LogosText { textFormat: Text.PlainText; font.pixelSize: Theme.typography.secondaryText; wrapMode: Text.Wrap
                                            Layout.fillWidth: true; Layout.preferredWidth: 1
                                            text: root.isSelfSend(modelData)
                                                  ? "— (every output came back to this account; only the fee left)"
                                                  : (root.trimXmr(modelData.amountXmr) + " XMR") }
                                LogosText { text: "Fee"; color: Theme.palette.textTertiary; font.pixelSize: Theme.typography.secondaryText }
                                LogosText { textFormat: Text.PlainText; font.pixelSize: Theme.typography.secondaryText
                                            text: modelData.direction === "in" ? "—  (paid by the sender)" : root.trimXmr(modelData.feeXmr) + " XMR" }
                                LogosText { text: "Confirmations"; color: Theme.palette.textTertiary; font.pixelSize: Theme.typography.secondaryText }
                                LogosText { textFormat: Text.PlainText; font.pixelSize: Theme.typography.secondaryText
                                            text: modelData.failed ? "— (failed)"
                                                  : (modelData.pending ? "0 (unconfirmed)" : String(modelData.confirmations)) }
                                LogosText { text: "Blockheight"; color: Theme.palette.textTertiary; font.pixelSize: Theme.typography.secondaryText }
                                LogosText { textFormat: Text.PlainText; font.pixelSize: Theme.typography.secondaryText
                                            text: modelData.height ? String(modelData.height) : "—" }
                                LogosText { text: "Payment ID"; color: Theme.palette.textTertiary; font.pixelSize: Theme.typography.secondaryText }
                                LogosText { textFormat: Text.PlainText; font.pixelSize: Theme.typography.secondaryText; text: modelData.paymentId || "—" }
                                LogosText { text: "Description"; color: Theme.palette.textTertiary; font.pixelSize: Theme.typography.secondaryText }
                                LogosText { textFormat: Text.PlainText; font.pixelSize: Theme.typography.secondaryText; text: modelData.description || "—" }
                                LogosText { text: "Sent to"; color: Theme.palette.textTertiary; font.pixelSize: Theme.typography.secondaryText
                                            visible: modelData.direction !== "in" }
                                LogosText { textFormat: Text.PlainText; font.pixelSize: Theme.typography.secondaryText; wrapMode: Text.WrapAnywhere
                                            Layout.fillWidth: true; Layout.preferredWidth: 1
                                            visible: modelData.direction !== "in"
                                            // wallet2 records destinations only for transfers this wallet made.
                                            text: (modelData.destinations && modelData.destinations.length)
                                                  ? modelData.destinations.map(function (d) { return d.address }).join("\n")
                                                  : "not recorded by the wallet" }
                                LogosText { text: "Received on"; color: Theme.palette.textTertiary; font.pixelSize: Theme.typography.secondaryText
                                            visible: modelData.direction === "in" }
                                LogosText { textFormat: Text.PlainText; font.pixelSize: Theme.typography.secondaryText
                                            visible: modelData.direction === "in"
                                            text: modelData.subaddrIndex ? ("subaddress #" + modelData.subaddrIndex) : "—" }
                                LogosText { text: "Transaction ID"; color: Theme.palette.textTertiary; font.pixelSize: Theme.typography.secondaryText }
                                RowLayout {
                                    Layout.fillWidth: true
                                    LogosText { objectName: "txidText"; textFormat: Text.PlainText; font.pixelSize: Theme.typography.secondaryText
                                                wrapMode: Text.WrapAnywhere; Layout.fillWidth: true; Layout.preferredWidth: 1; text: modelData.txid }
                                    LogosCopyButton { objectName: "copyTxidButton"; value: modelData.txid; Accessible.name: "Copy transaction ID"
                                                      ToolTip.text: "Copy"; ToolTip.visible: hovered; ToolTip.delay: 400 }
                                }
                            }
                        }
                    }
                    }
                }
                // No Refresh: history follows the sync height on the backend's 3 s poll (ADR-0006).
            }

            // Settings — wallet management and the remote node, where monero-wallet-gui keeps them.
            ScrollView {
                id: settingsScroll
                objectName: "settingsScroll"
                clip: true
                contentWidth: availableWidth
                ColumnLayout {
                    readonly property real room: settingsScroll.availableWidth - settingsScroll.effectiveScrollBarWidth
                    width: Math.min(root.contentMax, room)
                    x: (room - width) / 2
                    spacing: Theme.spacing.small
                    // The wallet's own actions as rows that open their sheets (ADR-0014): a password or a
                    // secret is typed and shown in a sheet that forgets it on close, not left on the page.
                    LogosText { text: "Wallet"; font.pixelSize: Theme.typography.subtitleText }
                    // The open wallet and its description, which the header's pill shows only on hover.
                    LogosText { objectName: "settingsWalletName"; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap
                                textFormat: Text.PlainText; color: Theme.palette.textSecondary
                                text: (root.status.wallet || "") + (root.walletLabel !== "" ? " · " + root.walletLabel : "") }
                    // Its name and what it does, then Open: beside them while it fits, under them on a phone.
                    component SettingsRow: LogosFrame {
                        id: settingsRow
                        property string name: ""
                        property string title: ""
                        property string detail: ""
                        signal chosen()
                        Layout.fillWidth: true
                        contentItem: LogosItemLayout {
                            spacing: Theme.spacing.small
                            ColumnLayout {
                                spacing: Theme.spacing.tiny / 2
                                LogosText { text: settingsRow.title; font.weight: Theme.typography.weightBold; Layout.fillWidth: true; wrapMode: Text.Wrap }
                                LogosText { text: settingsRow.detail; Layout.fillWidth: true; wrapMode: Text.Wrap
                                            color: Theme.palette.textSecondary; font.pixelSize: Theme.typography.secondaryText }
                            }
                            // The filler puts Open at the end of its line when it is under the text.
                            meta: [ Item { Layout.fillWidth: true },
                                    LogosButton { objectName: settingsRow.name; text: "Open"; enabled: settingsRow.enabled; onClicked: settingsRow.chosen() } ]
                        }
                    }
                    SettingsRow { name: "changePasswordOpen"; title: "Change password"; enabled: !root.busy
                                  detail: "The password that opens this wallet on this computer."
                                  onChosen: passwordSheet.open() }
                    SettingsRow { name: "secretsOpen"; title: "Recovery phrase and keys"; enabled: !root.busy
                                  detail: root.viewOnly ? "Show the view key. A view-only wallet has no recovery phrase."
                                                        : "Show the 25-word recovery phrase or the view key, behind your password."
                                  onChosen: secretsSheet.open() }

                    // ---- Automation (testnet only): who uses this wallet without a person ----
                    LogosText { text: "Automation"; font.pixelSize: Theme.typography.subtitleText; Layout.topMargin: Theme.spacing.large
                                visible: root.automationSupported }
                    Repeater {
                        model: root.openGrants
                        delegate: LogosFrame {
                            id: grantRow
                            required property var modelData
                            Layout.fillWidth: true
                            contentItem: LogosItemLayout {
                                spacing: Theme.spacing.small
                                ColumnLayout {
                                    spacing: Theme.spacing.tiny / 2
                                    LogosText { textFormat: Text.PlainText; font.weight: Theme.typography.weightBold; Layout.fillWidth: true; wrapMode: Text.WrapAtWordBoundaryOrAnywhere
                                                color: Theme.palette.error; text: "Hot · automated by " + grantRow.modelData.module }
                                    LogosText { textFormat: Text.PlainText; Layout.fillWidth: true; wrapMode: Text.Wrap
                                                color: Theme.palette.textSecondary; font.pixelSize: Theme.typography.secondaryText
                                                text: (grantRow.modelData.unsaved ? "Revoked for now, but that could not be saved: it comes back when the wallet backend restarts. Revoke again to save it. Was for "
                                                                                  : "For ") + root.scopeWords(grantRow.modelData.scope)
                                                      + (grantRow.modelData.grantedAt ? ", since " + root.whenOf(grantRow.modelData.grantedAt) : "") + "." }
                                    AccessRow {
                                        objectName: "accessRow_" + grantRow.modelData.module
                                        grant: grantRow.modelData; showWho: false; tag: "settings_" + grantRow.modelData.wallet + "_" + grantRow.modelData.module
                                        canRenew: root.canRenew(grantRow.modelData.wallet)
                                        revokeName: "revokeGrant_" + grantRow.modelData.module
                                        onRenew: root.renewAccess(grantRow.modelData)
                                        onRemove: root.revokeAutomation(grantRow.modelData.wallet, grantRow.modelData.module)
                                    }
                                    LogosText { objectName: "revokeLimits_" + grantRow.modelData.module; textFormat: Text.PlainText; Layout.fillWidth: true; wrapMode: Text.Wrap
                                                color: Theme.palette.textSecondary; font.pixelSize: Theme.typography.secondaryText; text: root.revokeLimits }
                                }
                            }
                        }
                    }
                    // What ended: not hot, and it can no longer sign with this wallet; renew it, or dismiss this.
                    Repeater {
                        model: root.automationSupported && root.walletOpen ? root.openExpired : []
                        delegate: LogosFrame {
                            id: endedRow
                            required property var modelData
                            Layout.fillWidth: true
                            contentItem: ColumnLayout {
                                spacing: Theme.spacing.tiny / 2
                                LogosText { textFormat: Text.PlainText; font.weight: Theme.typography.weightBold; Layout.fillWidth: true; elide: Text.ElideRight
                                            maximumLineCount: 1; text: endedRow.modelData.module + " · access ended" }
                                LogosText { textFormat: Text.PlainText; Layout.fillWidth: true; wrapMode: Text.Wrap
                                            color: Theme.palette.textSecondary; font.pixelSize: Theme.typography.secondaryText
                                            text: "It had " + root.scopeWords(endedRow.modelData.scope)
                                                  + (endedRow.modelData.grantedAt ? ", since " + root.whenOf(endedRow.modelData.grantedAt) : "") + "." }
                                AccessRow {
                                    objectName: "endedRow_" + endedRow.modelData.module
                                    grant: endedRow.modelData; ended: true; showWho: false; tag: "settings_" + endedRow.modelData.wallet + "_" + endedRow.modelData.module
                                    canRenew: root.canRenew(endedRow.modelData.wallet)
                                    revokeName: "dismissEnded_" + endedRow.modelData.module
                                    onRenew: root.renewAccess(endedRow.modelData)
                                    onRemove: root.revokeAutomation(endedRow.modelData.wallet, endedRow.modelData.module)
                                }
                            }
                        }
                    }
                    Repeater {
                        model: root.automationSupported ? root.droppedShown : []
                        delegate: LogosFrame {
                            id: droppedRow
                            required property var modelData
                            Layout.fillWidth: true
                            contentItem: LogosItemLayout {
                                spacing: Theme.spacing.small
                                LogosText { objectName: "automationDropped_" + droppedRow.modelData.wallet + "_" + droppedRow.modelData.module
                                            textFormat: Text.PlainText; Layout.fillWidth: true; wrapMode: Text.Wrap; color: Theme.palette.error
                                            text: droppedRow.modelData.module + " no longer has automation of " + droppedRow.modelData.wallet + ": "
                                                  + droppedRow.modelData.why + ". Grant it again if you still want it." }
                                meta: [ Item { Layout.fillWidth: true },
                                        LogosButton { objectName: "automationDroppedDismiss_" + droppedRow.modelData.module; text: "Dismiss"
                                                      onClicked: { var m = Object.assign({}, root.droppedSeen); m[root.droppedKey(droppedRow.modelData)] = true; root.droppedSeen = m } } ]
                            }
                        }
                    }
                    SettingsRow { name: "automateOpen"; title: "Let a module use this wallet"; visible: root.automationSupported; enabled: !root.busy
                                  detail: "For a node's duties on a test network. The wallet becomes hot: the module uses it without anyone confirming."
                                  onChosen: automateSheet.open() }
                    LogosText { objectName: "automationNote"; visible: root.automationSupported && root.automationNote !== ""; textFormat: Text.PlainText
                                Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap; color: Theme.palette.error; text: root.automationNote }

                    // ---- Node: the Node sheet's shape, read-only ----
                    // wallet2 binds its node at the open and saves are refused while one is open, so this
                    // shows the stored choice; the sheet on the Wallets screen changes it.
                    LogosText { text: "Network and node"; font.pixelSize: Theme.typography.subtitleText; Layout.topMargin: Theme.spacing.large }
                    ColumnLayout {
                        id: settingsNode
                        objectName: "settingsNodePane"
                        Layout.fillWidth: true
                        spacing: Theme.spacing.small
                        readonly property int indent: Theme.spacing.xlarge + Theme.spacing.small
                        readonly property string src: root.storedSource
                        readonly property bool own: src.indexOf("own") === 0
                        readonly property string kind: root.addressKind(root.nodeCfg.url || "")
                        readonly property bool ownTor: !!root.nodeCfg.proxy && root.nodeCfg.proxy !== "tor"
                        readonly property bool viaTor: own
                            ? src === "own-address" && (kind === "onion" || (kind === "internet" && root.nodeCfg.reachThroughTor !== false))
                            : root.torUse !== "none"

                        LogosNotice { objectName: "settingsNodeLocked"; Layout.fillWidth: true; shown: true
                                      message: "These settings apply when a wallet opens. To change them, close the wallet, then tap the network chip at the top." }
                        LogosText { text: "Where the wallet gets Monero's chain"; font.weight: Theme.typography.weightBold }

                        // The choice, and why, beside it while it fits.
                        Flow {
                            Layout.fillWidth: true
                            spacing: Theme.spacing.small
                            LogosRadioButton { id: settingsOwnRadio; width: Math.min(implicitWidth, parent.width)
                                               objectName: "settingsSourceOwn"; enabled: false; checkable: false; checked: settingsNode.own; text: "Your own node" }
                            Centred { line: settingsOwnRadio.height; LogosText { text: "· the most private"; color: Theme.palette.textTertiary } }
                        }
                        ColumnLayout {
                            visible: settingsNode.own
                            Layout.fillWidth: true
                            Layout.leftMargin: settingsNode.indent
                            spacing: Theme.spacing.small
                            LogosRadioButton { objectName: "settingsOwnInLogos"; enabled: false; checkable: false
                                               checked: settingsNode.src === "own-logos"; text: "In Logos" }
                            LogosText { objectName: "settingsLocalNode"; visible: settingsNode.src === "own-logos"; Layout.leftMargin: settingsNode.indent
                                        Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap; textFormat: Text.PlainText; color: Theme.palette.textSecondary
                                        text: root.localNodeLine() + ((node.local || {}).rpcUrl ? " · " + node.local.rpcUrl : "") }
                            LogosRadioButton { objectName: "settingsOwnAtAddress"; enabled: false; checkable: false
                                               checked: settingsNode.src === "own-address"; text: "At an address" }
                            ColumnLayout {
                                visible: settingsNode.src === "own-address"
                                Layout.fillWidth: true
                                Layout.leftMargin: settingsNode.indent
                                spacing: Theme.spacing.tiny
                                LogosText { objectName: "settingsOwnAddress"; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.WrapAnywhere; textFormat: Text.PlainText
                                            color: Theme.palette.textSecondary; text: root.nodeCfg.url || "" }
                                LogosText { objectName: "settingsOwnRoute"; visible: text !== ""; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap
                                            color: Theme.palette.textSecondary
                                            text: settingsNode.kind === "lan" ? "Reached directly. Tor can't reach your network."
                                                  : settingsNode.kind === "onion" ? "Always reached through Tor." : "" }
                                LogosSwitch { objectName: "settingsOwnTorSwitch"; visible: settingsNode.kind === "internet"; enabled: false; checkable: false
                                              checked: root.nodeCfg.reachThroughTor !== false; text: "Reach it through Tor" }
                                WhichTor { prefix: "settingsOwn"; visible: settingsNode.viaTor; readOnly: true
                                           choice: settingsNode.ownTor ? "own" : "tor"; proxy: settingsNode.ownTor ? root.nodeCfg.proxy : "" }
                            }
                        }

                        RowLayout {
                            spacing: Theme.spacing.small
                            LogosRadioButton { objectName: "settingsSourcePublic"; enabled: false; checkable: false; checked: !settingsNode.own; text: "Public sources" }
                            Item { Layout.fillWidth: true }
                        }
                        ColumnLayout {
                            visible: !settingsNode.own
                            Layout.fillWidth: true
                            Layout.leftMargin: settingsNode.indent
                            spacing: Theme.spacing.small
                            LogosRadioButton { objectName: "settingsPublicPicked"; enabled: false; checkable: false
                                               checked: settingsNode.src === "public-picked"; text: "A node picked for you" }
                            StoredAddresses { prefix: "settingsPicked"; visible: settingsNode.src === "public-picked"; Layout.leftMargin: settingsNode.indent }
                            LogosRadioButton { objectName: "settingsPublicChosen"; enabled: false; checkable: false
                                               checked: settingsNode.src === "public-chosen"; text: "A node you choose" }
                            StoredAddresses { prefix: "settingsChosen"; visible: settingsNode.src === "public-chosen"; Layout.leftMargin: settingsNode.indent }
                            ColumnLayout {
                                objectName: "settingsTorUsePane"
                                visible: root.torUse !== ""
                                Layout.fillWidth: true
                                Layout.topMargin: Theme.spacing.small
                                spacing: Theme.spacing.tiny
                                LogosText { text: "Use Tor for"; font.weight: Theme.typography.weightBold }
                                Repeater {
                                    model: root.torUseModes
                                    TorUseOption {
                                        required property string modelData
                                        prefix: "settingsTorUse_"
                                        mode: modelData
                                        chosen: settingsNode.src === "public-chosen"
                                        checked: root.torUse === modelData
                                        explained: false
                                        choosable: false
                                    }
                                }
                                LogosText { objectName: "settingsTorUseNetwork"; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap
                                            color: Theme.palette.textTertiary; text: root.torUseNetworkLine() }
                            }
                            WhichTor { prefix: "settings"; visible: settingsNode.viaTor; readOnly: true
                                       choice: settingsNode.ownTor ? "own" : "tor"; proxy: settingsNode.ownTor ? root.nodeCfg.proxy : "" }
                        }

                        LogosText { objectName: "settingsNodeStatus"; Layout.topMargin: Theme.spacing.small; Layout.fillWidth: true; Layout.preferredWidth: 1
                                    wrapMode: Text.Wrap; textFormat: Text.PlainText; color: Theme.palette.textSecondary; text: root.plainNodeLine() }
                        // The heights the network chip's tooltip gives, on screen: no hover on a phone.
                        LogosText { objectName: "settingsNodeDetail"; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap
                                    textFormat: Text.PlainText; color: Theme.palette.textTertiary; font.pixelSize: Theme.typography.secondaryText
                                    text: root.chipDetail() }
                        LogosText { textFormat: Text.PlainText; color: Theme.palette.textSecondary; text: "Network: " + root.displayedNetwork }
                    }

                    LogosText { textFormat: Text.PlainText; color: Theme.palette.textTertiary
                                Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap
                                text: "Engine: monero_c " + (status.libraryVersion || "") + " (LGPL-3.0, dynamically linked)" }
                    Item { Layout.fillHeight: true }
                }
            }
        }
    }

    // ── the wallet forms, as modal sheets ──────────────────────────────────────────────────
    // Declared outside the layout: a Dialog inside a ColumnLayout is laid out like any other
    // item and reserves space even while closed. Every title is a literal — LogosDialog renders
    // `title` as AutoText and a wallet name is user input.
    LogosDialog {
        id: openWalletSheet
        objectName: "openWalletSheet"
        closePolicy: root.sheetClosePolicy(root.sheetJob === "open")
        // A literal title: LogosDialog renders it as AutoText and a wallet name is user input (ADR-0006).
        title: root.unlockSwitching ? "Switch wallet?" : "Open wallet"
        preferredWidth: root.sheetWidth
        onOpened: { root.sheetError = ""; openPw.forceActiveFocus() }
        onClosed: {
            openPw.text = ""; root.openTarget = ""; root.sheetError = ""; if (root.sheetJob === "open") root.sheetJob = ""
            // Through intents_module the backend waits on the person: closed without an open is a no.
            if (root.backendUnlockRequest !== "") backend.dismissUnlock(root.backendUnlockRequest)
            // The same for a module's request to use this wallet: closed with no open sent is a no, and the
            // backend leaves it waiting if the wallet opened (the sheet closes then too).
            var asked = root.automateAskOpenFor
            root.automateAskOpenFor = ""
            if (asked !== "" && asked === root.automateAskRequest) backend.dismissAutomateOpen(asked)
        }
        body: ColumnLayout {
            spacing: Theme.spacing.small
            LogosText { objectName: "automateAskedLine"; visible: root.automateAskOpenFor !== "" && root.automateAskOpenFor === root.automateAskRequest
                        textFormat: Text.PlainText; wrapMode: Text.Wrap; Layout.fillWidth: true; Layout.preferredWidth: 1
                        text: (root.automateAsk.requester || "Another app") + " asked to let a module use this wallet. Open it to see what is asked; nothing is allowed yet." }
            LogosText { objectName: "unlockAskedLine"; visible: root.unlockPending; wrapMode: Text.Wrap; Layout.fillWidth: true; Layout.preferredWidth: 1
                        textFormat: Text.PlainText
                        text: (root.ready && root.backend.unlockRequester || "Another app") + " asked to open "
                              + (root.openTarget === root.backendUnlock ? "this wallet." : "“" + root.backendUnlock + "”. If you open this one instead, it is told no.") }
            LogosText { objectName: "openWalletName"; visible: root.openTarget !== ""; textFormat: Text.PlainText
                        font.pixelSize: Theme.typography.subtitleText; font.weight: Theme.typography.weightBold; Layout.fillWidth: true; elide: Text.ElideRight
                        text: root.openTarget }
            LogosText { objectName: "unlockSwitchLine"; visible: root.unlockSwitching; textFormat: Text.PlainText; wrapMode: Text.Wrap
                        Layout.fillWidth: true; Layout.preferredWidth: 1; color: Theme.palette.warning
                        text: "“" + (root.status.wallet || "") + "” is open. Switching closes it, then asks for this wallet's password. "
                              + "Apps that use “" + (root.status.wallet || "") + "” wait until you open it again."
                              + (root.sendOpen && (root.send.state === "preparing" || root.send.state === "previewed") ? " The payment waiting for your review is cancelled." : "") }
            // Only when no wallet was picked: a driver, or opening by name.
            LogosTextField { id: openNameField; objectName: "openNameField"; visible: root.openTarget === ""
                             placeholderText: "Wallet name"; Layout.fillWidth: true }
            LogosTextField {
                id: openPw; visible: !root.unlockSwitching; enabled: root.sheetJob === ""; objectName: "openPasswordField"; placeholderText: "Password (empty if it has none)"
                echoMode: TextInput.Password; Layout.fillWidth: true
                // `accepted` belongs to the inner TextInput: LogosTextField is a Control
                // wrapping one, not a TextField, and assigning onAccepted on the control
                // is a COMPILE error — which takes the whole view down, not just this
                // field. Same reason passwordMaskDelay is set through `textInput`.
                Component.onCompleted: textInput.passwordMaskDelay = 0
                Connections {
                    target: openPw.textInput
                    function onAccepted() { if (openButton.enabled) openButton.clicked() }
                }
            }
            LogosText { objectName: "openSheetError"; visible: text !== ""; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap
                        textFormat: Text.PlainText; color: Theme.palette.error
                        text: root.sheetError !== "" ? root.sheetError : root.unlockSwitching && /^close\s*:/i.test(root.backend.lastError) ? root.friendlyError(root.backend.lastError) : "" }
            // The app asked for one wallet; which one opens is the person's to choose.
            LogosText { objectName: "unlockOthersLabel"; visible: unlockOthers.count > 0; text: "Use another wallet"
                        color: Theme.palette.textSecondary; font.pixelSize: Theme.typography.secondaryText; Layout.topMargin: Theme.spacing.small }
            Flow {
                visible: unlockOthers.count > 0
                Layout.fillWidth: true; spacing: Theme.spacing.tiny
                Repeater {
                    id: unlockOthers
                    model: root.unlockPending ? root.walletsOnNetwork.filter(function (w) { return w.name !== root.openTarget && !(root.walletOpen && w.name === root.status.wallet) }) : []
                    LogosButton {
                        required property var modelData
                        objectName: "unlockUse_" + modelData.name
                        text: root.elideName(modelData.name); enabled: root.sheetJob === "" && !root.busy
                        // The pick last, in one call: it remakes this list, and the button with it.
                        onClicked: { openPw.text = ""; root.sheetError = ""; root.openWalletNamed(modelData.name) }
                    }
                }
            }
        }
        rightActions: [
            LogosButton { objectName: "openCancelButton"; text: "Cancel"; enabled: root.sheetJob === ""; onClicked: openWalletSheet.close() },
            LogosButton { objectName: "unlockSwitchButton"; visible: root.unlockSwitching; text: root.busy ? "Closing…" : "Switch wallet"
                          variant: LogosButton.Variant.Primary; enabled: root.ready && !root.busy
                          onClicked: { root.hideSecret(); backend.closeWallet() } },
            LogosButton {
                id: openButton
                visible: !root.unlockSwitching
                objectName: "openButton"; text: root.sheetJob === "open" ? "Opening…" : "Open"
                variant: LogosButton.Variant.Primary
                enabled: root.ready && !root.busy && root.sheetJob === "" && openNameField.text !== ""
                onClicked: {
                    var n = openNameField.text, pw = openPw.text
                    root.startSheetJob("open", function () { backend.openWallet(n, pw) })
                }
            }
        ]
    }

    // Automate this wallet (testnet only): a module uses the OPEN wallet, which the person unlocked, for
    // its duties, or its duties and payouts, without anyone confirming. Said plainly, and acknowledged.
    LogosDialog {
        id: automateSheet
        objectName: "automateSheet"
        closePolicy: root.sheetClosePolicy(root.automateSending)
        title: root.automateRenewModule !== "" ? "Renew access" : "Automate this wallet"
        preferredWidth: root.wideSheetWidth
        // Renewing starts from what the module holds: its name and its scope, and 90 days from now.
        onOpened: {
            automateModule.text = root.automateRenewModule; automateUnderstood.checked = false
            root.automateEnd = "days"; root.automateError = ""
            root.automateScope = root.automateRenewScope !== "" ? root.automateRenewScope : "duties"
        }
        onClosed: { automateModule.text = ""; automateUnderstood.checked = false; root.automateError = ""; root.automateRenewModule = ""; root.automateRenewScope = "" }
        body: ColumnLayout {
            spacing: Theme.spacing.small
            LogosText { objectName: "automateWalletLine"; textFormat: Text.PlainText; font.weight: Theme.typography.weightBold
                        Layout.fillWidth: true; elide: Text.ElideRight; text: (root.status.wallet || "") + " · " + root.displayedNetwork }
            LogosText { Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap; color: Theme.palette.textSecondary
                        font.pixelSize: Theme.typography.secondaryText
                        text: "Only the open wallet can be automated: you unlocked it. For another wallet, close this one and open that one." }
            LogosNotice { objectName: "automateMainnet"; Layout.fillWidth: true; severity: LogosNotice.Error
                          shown: root.displayedNetwork === "mainnet"
                          title: "Test networks only"; message: "Automation isn't offered on mainnet." }
            LogosTextField { id: automateModule; objectName: "automateModuleField"; placeholderText: "Module, such as zxmr_module"
                             Layout.fillWidth: true; enabled: !root.automateSending
                             onTextChanged: root.automateEnd = "days" }
            // Granting a module that already holds this wallet replaces its grant: say what it holds, and until when.
            LogosText { objectName: "automateHeldLine"; visible: !!root.automateHeld; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.WrapAtWordBoundaryOrAnywhere
                        textFormat: Text.PlainText; color: Theme.palette.textSecondary; font.pixelSize: Theme.typography.secondaryText
                        text: root.automateHeld ? root.automateHeld.module + " already has " + root.scopeWords(root.automateHeld.scope) + " on this wallet ("
                                                  + (root.automateHeld.end ? root.automateHeld.end.text : "") + "). Granting again replaces that." : "" }
            LogosText { objectName: "automateEndedLine"; visible: !root.automateHeld && !!root.automateEnded; Layout.fillWidth: true; Layout.preferredWidth: 1
                        wrapMode: Text.WrapAtWordBoundaryOrAnywhere; textFormat: Text.PlainText; color: Theme.palette.warning; font.pixelSize: Theme.typography.secondaryText
                        text: root.automateEnded ? root.automateEnded.module + "'s access to this wallet ended on " + root.automateEnded.end.date + "." : "" }
            // How long: 90 days (with the date it ends on), no end date, or the end it has now. 90 days is the default.
            LogosText { text: "How long"; font.weight: Theme.typography.weightBold; Layout.topMargin: Theme.spacing.tiny }
            LogosRadioButton { objectName: "automateEnd_days"; checkable: false; autoExclusive: false; checked: root.automateEnd === "days"; enabled: !root.automateSending
                               Layout.fillWidth: true; text: "90 days, until " + (root.automateNewEnd.date || ""); onClicked: root.automateEnd = "days" }
            LogosText { objectName: "automateEndDays"; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap; textFormat: Text.PlainText
                        color: Theme.palette.textSecondary; font.pixelSize: Theme.typography.secondaryText
                        text: "After that it can no longer use this wallet, unless you renew it." }
            LogosRadioButton { objectName: "automateEnd_none"; checkable: false; autoExclusive: false; checked: root.automateEnd === "none"; enabled: !root.automateSending
                               Layout.fillWidth: true; text: "No end date"; onClicked: root.automateEnd = "none" }
            LogosText { objectName: "automateEndNone"; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap
                        color: Theme.palette.textSecondary; font.pixelSize: Theme.typography.secondaryText
                        text: "Access lasts until you remove it." }
            LogosRadioButton { objectName: "automateEnd_keep"; visible: root.automateHasEnd; checkable: false; autoExclusive: false; checked: root.automateEnd === "keep"
                               enabled: !root.automateSending; Layout.fillWidth: true
                               text: root.automateHasEnd ? "Keep its end, " + root.automateHeld.end.text : ""; onClicked: root.automateEnd = "keep" }
            LogosRadioButton { objectName: "automateScope_duties"; checkable: false; autoExclusive: false; checked: root.automateScope === "duties"
                               Layout.fillWidth: true; text: "Its duties"; onClicked: root.automateScope = "duties" }
            LogosText { Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap; color: Theme.palette.textSecondary
                        font.pixelSize: Theme.typography.secondaryText; text: root.dutiesWords }
            LogosRadioButton { objectName: "automateScope_payouts"; checkable: false; autoExclusive: false; checked: root.automateScope === "duties+payouts"
                               Layout.fillWidth: true; text: "Its duties and payouts"; onClicked: root.automateScope = "duties+payouts" }
            LogosText { Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap; color: Theme.palette.textSecondary
                        font.pixelSize: Theme.typography.secondaryText; text: root.payoutsWords }
            LogosNotice {
                objectName: "automateWarning"; Layout.fillWidth: true; severity: LogosNotice.Error
                title: "This wallet's funds are at risk"
                message: "While it is open, the module uses this wallet without asking you"
                         + (root.automateScope === "duties+payouts" ? ", and sends payments out of it." : "; only its payouts still wait for you to confirm them.")
                         + " If the module, or whoever runs it, misbehaves, what it does can't be undone. Keep in this wallet only what"
                         + " the duties need. It shows as hot until it ends or you revoke it. " + root.revokeLimits
            }
            LogosCheckbox { id: automateUnderstood; objectName: "automateUnderstood"; enabled: !root.automateSending
                            Layout.fillWidth: true; text: "I understand the risk" }
            LogosText { objectName: "automateError"; visible: text !== ""; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap
                        textFormat: Text.PlainText; color: Theme.palette.error; text: root.automateError }
        }
        rightActions: [
            LogosButton { objectName: "automateCancel"; text: "Cancel"; enabled: !root.automateSending; onClicked: automateSheet.close() },
            LogosButton {
                objectName: "automateGrant"; variant: LogosButton.Variant.Primary
                text: root.automateSending ? "Granting…" : "Make it hot"
                enabled: root.ready && !root.automateSending && root.walletOpen && root.automateModuleValid && automateUnderstood.checked
                         && root.displayedNetwork !== "mainnet"
                onClicked: root.grantAutomation()
            }
        ]
    }

    // A module asks to use this wallet (monero.wallet.automate), testnet only. Read-only and filled in by the
    // request: who asks (as Logos reports it), which module would get access (as the asking app named it), the
    // wallet and network, and what it could do. Approving beneath the warning is the whole consent.
    LogosDialog {
        id: automateAskSheet
        objectName: "automateAskSheet"
        closePolicy: root.sheetClosePolicy(root.automateAskSending)
        title: root.automateAskStage === "other" ? "Switch wallet?" : "Let a module use this wallet?"
        preferredWidth: root.wideSheetWidth
        onOpened: { root.automateAskError = ""; root.automateAskEnd = "days" }
        onClosed: {
            root.automateAskError = ""
            // Declined, by Decline, Escape or a press outside, with its wallet open. Answered, given up on, or the
            // wallet closed to open the other one: nothing to decline.
            if (root.automateAskRequest !== "" && root.walletOpen) backend.declineAutomate(root.automateAskRequest)
        }
        component Fact: ColumnLayout {
            id: fact
            property string name: ""
            property string label: ""
            property string value: ""
            property string hint: ""
            property bool strong: true
            Layout.fillWidth: true
            Layout.topMargin: Theme.spacing.tiny
            spacing: 0
            LogosText { objectName: "automateAskLabel_" + fact.name; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap
                        color: Theme.palette.textSecondary; font.pixelSize: Theme.typography.secondaryText; text: fact.label }
            LogosText { objectName: "automateAskValue_" + fact.name; textFormat: Text.PlainText; Layout.fillWidth: true; Layout.preferredWidth: 1
                        wrapMode: Text.WrapAtWordBoundaryOrAnywhere; font.weight: fact.strong ? Theme.typography.weightBold : Font.Normal
                        text: fact.value }
            LogosText { objectName: "automateAskHint_" + fact.name; visible: fact.hint !== ""; Layout.fillWidth: true; Layout.preferredWidth: 1
                        wrapMode: Text.Wrap; color: Theme.palette.textTertiary; font.pixelSize: Theme.typography.secondaryText; text: fact.hint }
        }
        body: ColumnLayout {
            spacing: Theme.spacing.small
            Fact { name: "requester"; label: "Asked by"; value: root.automateAsk.requester || "Another app"
                   hint: "As Logos reports it: the asking app can't choose this name." }
            // Another wallet is open: one step to switch, then the password prompt, then this review.
            LogosText { objectName: "automateAskOtherLine"; visible: root.automateAskStage === "other"; textFormat: Text.PlainText
                        wrapMode: Text.Wrap; Layout.fillWidth: true; Layout.preferredWidth: 1; color: Theme.palette.warning
                        text: "It asks about the wallet “" + (root.automateAsk.wallet || "") + "”, and “" + (root.status.wallet || "")
                              + "” is open. Switching closes “" + (root.status.wallet || "") + "”, asks for the password of “"
                              + (root.automateAsk.wallet || "") + "”, then shows you what is asked. Nothing is allowed yet." }
            // The review of the wallet it names, which is open.
            ColumnLayout {
                visible: root.automateAskStage === "review"
                Layout.fillWidth: true
                spacing: Theme.spacing.small
                Fact { name: "module"; label: "Module that would get access"; value: root.automateAsk.module || ""
                       hint: "The asking app chose this name. Logos doesn't check that the module belongs to it." }
                LogosText {
                    objectName: "automateAskNamesDiffer"; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap; textFormat: Text.PlainText
                    visible: !!root.automateAsk.module && root.automateAsk.module !== root.automateAsk.requester; color: Theme.palette.warning
                    text: "Two different names: the app asking is “" + (root.automateAsk.requester || "") + "” and the access would go to “"
                          + (root.automateAsk.module || "") + "”. Allow it only if you expect the first to set up the second."
                }
                Fact { name: "wallet"; label: "Wallet and network"; value: (root.automateAsk.wallet || "") + " · " + root.displayedNetwork }
                Fact { name: "purpose"; visible: !!root.automateAsk.purpose; label: "Why, in the asking app's words (not checked)"
                       value: root.automateAsk.purpose || ""; strong: false }
                Fact { name: "scope"; label: "What the module could do"; value: root.automateAskScopeTitle
                       hint: root.automateAsk.scope === "duties+payouts" ? root.payoutsWords : root.dutiesWords }
                // It holds this wallet already: a renewal, always on this sheet, never answered by itself.
                LogosText {
                    objectName: "automateAskHeldLine"; visible: root.automateAskHeld !== ""; textFormat: Text.PlainText
                    Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.WrapAtWordBoundaryOrAnywhere; color: Theme.palette.warning
                    text: root.automateAskHeld === root.automateAsk.scope
                          ? "“" + (root.automateAsk.module || "") + "” already has exactly this on this wallet. Allowing this renews it."
                          : "“" + (root.automateAsk.module || "") + "” already uses this wallet for " + root.scopeWords(root.automateAskHeld)
                            + ". Allowing this changes it to " + root.scopeWords(root.automateAsk.scope || "")
                            + (root.automateAskHeld === "duties+payouts" ? ", and it can no longer send payments without you." : ".")
                }
                // It held this wallet once, and its access ended.
                LogosText {
                    objectName: "automateAskEndedLine"; visible: root.automateAskHeld === "" && !!root.automateAskEnded; textFormat: Text.PlainText
                    Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.WrapAtWordBoundaryOrAnywhere; color: Theme.palette.warning
                    text: root.automateAskEnded ? "“" + (root.automateAsk.module || "") + "” had access to this wallet until it ended on "
                                                  + root.automateAskEnded.date + ". Allowing this gives it access again." : ""
                }
                // How long: 90 days, with the date it ends on, or no end date. Nothing else to fill in.
                LogosText { text: "How long"; font.weight: Theme.typography.weightBold; Layout.topMargin: Theme.spacing.tiny }
                LogosRadioButton { objectName: "automateAskEnd_days"; checkable: false; autoExclusive: false; checked: root.automateAskEnd === "days"; enabled: !root.automateAskSending
                                   Layout.fillWidth: true; text: "90 days, until " + (root.automateAskNewEnd.date || ""); onClicked: root.automateAskEnd = "days" }
                LogosText { objectName: "automateAskEndDays"; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap; textFormat: Text.PlainText
                            color: Theme.palette.textSecondary; font.pixelSize: Theme.typography.secondaryText
                            text: "After that it can no longer use this wallet, unless you renew it." }
                LogosRadioButton { objectName: "automateAskEnd_none"; checkable: false; autoExclusive: false; checked: root.automateAskEnd === "none"; enabled: !root.automateAskSending
                                   Layout.fillWidth: true; text: "No end date"; onClicked: root.automateAskEnd = "none" }
                LogosText { objectName: "automateAskEndNone"; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap
                            color: Theme.palette.textSecondary; font.pixelSize: Theme.typography.secondaryText
                            text: "Access lasts until you remove it." }
                // A renewal says its end now and the end it would have.
                LogosText {
                    objectName: "automateAskEndChange"; visible: root.automateAskHeld !== "" && !!root.automateAskHeldEnd; textFormat: Text.PlainText
                    Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap; font.weight: Theme.typography.weightBold
                    text: "Its access now: " + (root.automateAskHeldEnd ? root.automateAskHeldEnd.text : "") + ". After you allow this: "
                          + (root.automateAskEnd === "days" ? "until " + (root.automateAskNewEnd.date || "") : "no end date") + "."
                }
                LogosNotice { objectName: "automateAskMainnet"; Layout.fillWidth: true; severity: LogosNotice.Error
                              shown: root.displayedNetwork === "mainnet"
                              title: "Test networks only"; message: "Automation isn't offered on mainnet." }
                LogosNotice {
                    objectName: "automateAskWarning"; Layout.fillWidth: true; severity: LogosNotice.Error
                    title: "This wallet's funds are at risk"
                    message: "Allowing this makes the wallet hot. While it is open, " + (root.automateAsk.module || "the module")
                             + " uses it without asking you"
                             + (root.automateAsk.scope === "duties+payouts" ? ", and sends payments out of it." : "; only its payouts still wait for you to confirm them.")
                             + " If the module, or whoever runs it, misbehaves, that can't be undone. Keep in this wallet only what the duties need."
                             + " It stays hot until it ends or you revoke it in Settings. " + root.revokeLimits
                }
            }
            LogosText { objectName: "automateAskError"; visible: text !== ""; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap
                        textFormat: Text.PlainText; color: Theme.palette.error; text: root.automateAskError }
        }
        rightActions: [
            LogosButton { objectName: "automateAskDecline"; text: "Decline"; enabled: !root.automateAskSending; onClicked: automateAskSheet.close() },
            LogosButton { objectName: "automateAskSwitch"; visible: root.automateAskStage === "other"; text: root.busy ? "Closing…" : "Switch wallet"
                          variant: LogosButton.Variant.Primary; enabled: root.ready && !root.busy; onClicked: backend.closeWallet() },
            LogosButton {
                objectName: "automateAskApprove"; visible: root.automateAskStage !== "other"
                variant: LogosButton.Variant.Primary
                text: root.automateAskSending ? "Granting…" : root.automateAskHeld === root.automateAsk.scope ? "Renew"
                      : root.automateAskHeld !== "" ? "Allow this change" : "Allow, and make it hot"
                enabled: root.ready && !root.automateAskSending && root.automateAskStage === "review"
                         && root.displayedNetwork !== "mainnet" && root.displayedNetwork !== ""
                onClicked: root.approveAutomateAsk()
            }
        ]
    }

    // Share an address or a transaction key another app asked for (monero.wallet.receive_address,
    // monero.wallet.tx_key). The backend answers; closing the sheet while the wallet is open declines.
    LogosDialog {
        id: shareSheet
        objectName: "shareSheet"
        closePolicy: root.sheetClosePolicy(root.shareSending)
        title: root.shareIsTxKey ? "Share a transaction key" : "Share an address"
        preferredWidth: root.wideSheetWidth
        onOpened: { root.shareError = ""; sharePw.text = ""; if (root.shareIsTxKey && !root.shareOtherWallet) sharePw.forceActiveFocus() }
        onClosed: {
            sharePw.text = ""; root.shareError = ""
            // Answered, given up on, or the wallet closed under it: nothing to decline.
            if (root.shareRequest !== "" && root.walletOpen) backend.dismissShare(root.shareRequest)
        }
        body: ColumnLayout {
            spacing: Theme.spacing.small
            LogosText { objectName: "shareAskedLine"; textFormat: Text.PlainText; wrapMode: Text.Wrap; Layout.fillWidth: true; Layout.preferredWidth: 1
                        text: (root.backendShare.requester || "Another app")
                              + (root.shareIsTxKey ? " asks for the key of a payment this wallet sent." : " asks for an address to be paid to.") }
            LogosText { objectName: "shareWalletLine"; textFormat: Text.PlainText; Layout.fillWidth: true; elide: Text.ElideRight
                        color: Theme.palette.textSecondary; text: "From " + (root.status.wallet || "") + " · " + root.displayedNetwork }
            LogosText { objectName: "shareOtherWalletLine"; visible: root.shareOtherWallet; textFormat: Text.PlainText; wrapMode: Text.Wrap
                        Layout.fillWidth: true; Layout.preferredWidth: 1; color: Theme.palette.warning
                        text: "It asks for the wallet “" + (root.backendShare.wallet || "") + "”. Close this one to open that one, or decline." }
            // An address: a new one, or one this wallet has unless a new one was asked for.
            ColumnLayout {
                visible: !root.shareIsTxKey && !root.shareOtherWallet
                Layout.fillWidth: true
                spacing: Theme.spacing.small
                LogosText { objectName: "shareLabelLine"; visible: !!root.backendShare.label; textFormat: Text.PlainText; wrapMode: Text.Wrap
                            Layout.fillWidth: true; Layout.preferredWidth: 1; text: "For: " + (root.backendShare.label || "") }
                Repeater {
                    objectName: "shareChoices"
                    model: root.backendShare.primary ? root.shareMainRow : [{ index: -1 }].concat(root.backendShare.fresh ? [] : root.receiveRows)
                    delegate: RowLayout {
                        id: choice
                        required property var modelData
                        Layout.fillWidth: true
                        spacing: Theme.spacing.small
                        LogosRadioButton { objectName: "sharePick_" + choice.modelData.index; checkable: false
                                           checked: root.sharePick === choice.modelData.index; onClicked: root.sharePick = choice.modelData.index
                                           Accessible.name: choice.modelData.index < 0 ? "A new address" : "Address " + choice.modelData.index }
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 0
                            TapHandler { onTapped: root.sharePick = choice.modelData.index }
                            LogosText { textFormat: Text.PlainText; Layout.fillWidth: true; elide: Text.ElideRight
                                        text: choice.modelData.index < 0 ? (root.backendShare.fresh ? "A new address, made for this" : "A new address (recommended)")
                                                                         : root.addressTitle(choice.modelData) }
                            LogosText { visible: choice.modelData.index >= 0; textFormat: Text.PlainText; Layout.fillWidth: true; elide: Text.ElideMiddle
                                        font.pixelSize: Theme.typography.secondaryText; color: Theme.palette.textTertiary; text: choice.modelData.address || "" }
                        }
                    }
                }
                LogosText { Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap; color: Theme.palette.textSecondary
                            font.pixelSize: Theme.typography.secondaryText
                            text: "With an address, anyone can pay you; it doesn't let them spend or see your balance. "
                                  + (root.backendShare.primary ? "It asked for the main address, the one this wallet's keys sign for: there is no other choice."
                                                               : "A new address keeps this payment apart from your others.") }
            }
            // A transaction key: which payment, what the key gives away, and the password that unlocks it.
            ColumnLayout {
                visible: root.shareIsTxKey && !root.shareOtherWallet
                Layout.fillWidth: true
                spacing: Theme.spacing.small
                LogosText { objectName: "shareTxid"; textFormat: Text.PlainText; Layout.fillWidth: true; elide: Text.ElideMiddle
                            font.pixelSize: Theme.typography.secondaryText; text: "Transaction " + (root.backendShare.txid || "") }
                LogosText { objectName: "shareTxSummary"; visible: text !== ""; textFormat: Text.PlainText; Layout.fillWidth: true
                            wrapMode: Text.Wrap; Layout.preferredWidth: 1; color: Theme.palette.textSecondary; text: root.shareTxSummary }
                LogosText { objectName: "shareTxKeyWarning"; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap; color: Theme.palette.warning
                            text: "The key proves this payment: with it, anyone can check what it paid to an address. It can't spend anything, "
                                  + "but whoever has it can tell whom you paid and how much. Share it only for this payment." }
                LogosTextField {
                    id: sharePw; objectName: "sharePasswordField"; enabled: !root.shareSending
                    placeholderText: "Wallet password (empty if it has none)"; echoMode: TextInput.Password; Layout.fillWidth: true
                    Component.onCompleted: textInput.passwordMaskDelay = 0
                    Connections {
                        target: sharePw.textInput
                        function onAccepted() { if (shareButton.enabled && shareButton.visible) shareButton.clicked() }
                    }
                }
            }
            LogosText { objectName: "shareError"; visible: text !== ""; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap
                        textFormat: Text.PlainText; color: Theme.palette.error; text: root.shareError }
        }
        rightActions: [
            LogosButton { objectName: "shareDeclineButton"; text: "Decline"; enabled: !root.shareSending; onClicked: shareSheet.close() },
            LogosButton { objectName: "shareCloseWalletButton"; visible: root.shareOtherWallet; text: root.busy ? "Closing…" : "Close this wallet"
                          enabled: !root.busy; onClicked: backend.closeWallet() },
            LogosButton {
                id: shareButton
                objectName: "shareButton"; visible: !root.shareOtherWallet
                variant: LogosButton.Variant.Primary
                text: root.shareSending ? "Sharing…" : root.shareIsTxKey ? "Share key" : "Share address"
                enabled: root.ready && !root.shareSending && root.shareRequest !== ""
                onClicked: root.share()
            }
        ]
    }

    // Your addresses (ADR-0009): newest first, New address, labels edited in their row, picking one selects it.
    LogosDialog {
        id: manageAddressesSheet
        objectName: "manageAddressesSheet"
        title: "Your addresses"
        preferredWidth: root.wideSheetWidth
        onClosed: { root.labelIndex = -1; newAddressRow.visible = false }
        body: ColumnLayout {
                id: addressesCol
                // Clear of the sheet's scroll bar, which is drawn over the body and would take clicks
                // meant for the copy buttons and Label at its right edge.
                Layout.rightMargin: manageAddressesSheet.scrollViewItem.effectiveScrollBarWidth
                spacing: Theme.spacing.small
                    // ---- your addresses ----
            // What the list is for, and New address beside it while it fits, under it on a phone.
            LogosItemLayout {
                Layout.fillWidth: true
                Layout.topMargin: Theme.spacing.small
                LogosText { wrapMode: Text.Wrap; color: Theme.palette.textSecondary
                            font.pixelSize: Theme.typography.secondaryText
                            text: "Tap one to receive on it. Give each payer their own; they all arrive in this wallet." }
                meta: [ LogosButton { objectName: "newAddressButton"; text: "New address"; enabled: !root.creatingAddress
                                      onClicked: { root.labelIndex = -1; subLabel.text = ""; newAddressRow.visible = !newAddressRow.visible; if (newAddressRow.visible) subLabel.forceActiveFocus() } } ]
            }
            // Who the address is for. Creating takes a few seconds: it says so, then the new address
            // shows at the top of the list, selected.
            RowLayout {
                id: newAddressRow
                objectName: "newAddressRow"
                visible: false
                Layout.fillWidth: true
                LogosTextField { id: subLabel; objectName: "newAddressLabelField"; placeholderText: "Who is it for? (optional)"
                                 Layout.fillWidth: true; enabled: !root.creatingAddress }
                LogosButton { objectName: "createAddressButton"; text: root.creatingAddress ? "Creating…" : "Create"
                              variant: LogosButton.Variant.Primary; enabled: !root.creatingAddress
                              onClicked: root.createAddress(subLabel.text) }
            }
            RowLayout {
                objectName: "creatingAddressLine"
                visible: root.creatingAddress
                Layout.fillWidth: true
                spacing: Theme.spacing.small
                LogosSpinner { implicitWidth: Theme.size.iconSmall; implicitHeight: Theme.size.iconSmall; running: visible }
                LogosText { Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap
                            color: Theme.palette.textSecondary; text: "Creating a new address. It takes a few seconds." }
            }
            Repeater {
                objectName: "subaddressList"
                model: root.receiveRows
                delegate: Rectangle {
                    id: subItem
                    required property var modelData
                    required property int index
                    Layout.fillWidth: true
                    implicitHeight: subCol.implicitHeight + Theme.spacing.medium
                    color: modelData.index === root.selectedIndex ? Theme.palette.surface : "transparent"
                    radius: Theme.spacing.radiusSmall
                    readonly property string app: root.appLabel(modelData.label)
                    readonly property bool editing: root.labelIndex === modelData.index
                    readonly property bool saving: root.savingLabelIndex === modelData.index
                    TapHandler { enabled: !subItem.editing; onTapped: { backend.selectSubaddress(subItem.modelData.index); manageAddressesSheet.close() } }
                    ColumnLayout {
                        id: subCol
                        anchors.left: parent.left; anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.leftMargin: Theme.spacing.small; anchors.rightMargin: Theme.spacing.tiny / 2
                        spacing: Theme.spacing.tiny
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spacing.small
                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 0
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.spacing.small
                                    // Another app's label shows that app by name, then what it wrote.
                                    LogosBadge { visible: subItem.app !== ""; text: root.appName(subItem.app); color: Theme.palette.textSecondary }
                                    LogosText { textFormat: Text.PlainText; Layout.fillWidth: true; elide: Text.ElideRight
                                                font.weight: subItem.modelData.index === root.selectedIndex ? Theme.typography.weightBold : Theme.typography.weightRegular
                                                // Beside the app's badge, only what the app wrote.
                                                text: (subItem.app !== "" ? root.labelRest(subItem.modelData.label) : root.addressTitle(subItem.modelData))
                                                      + (root.usedSubaddresses[subItem.modelData.index] ? " · received" : "")
                                                      + (subItem.modelData.index === root.justCreated ? " · new" : "") }
                                    LogosSpinner { visible: subItem.saving; implicitWidth: Theme.size.iconXSmall; implicitHeight: Theme.size.iconXSmall; running: visible }
                                }
                                LogosText { textFormat: Text.PlainText; font.pixelSize: Theme.typography.secondaryText; Layout.fillWidth: true; color: Theme.palette.textTertiary
                                            elide: Text.ElideMiddle; text: subItem.modelData.address }
                            }
                            LogosCopyButton { value: subItem.modelData.address; Accessible.name: "Copy address " + subItem.modelData.index }
                            LogosLink { visible: !subItem.editing && !subItem.saving; text: "Label"; underline: false
                                        Accessible.name: "Edit label of address " + subItem.modelData.index
                                        onActivated: { newAddressRow.visible = false; root.labelIndex = subItem.modelData.index; root.labelDraft = subItem.modelData.label || "" } }
                        }
                        // Editing a label happens in its row, where the person is looking (ADR-0009).
                        // The field, then Save and Cancel: beside it while they fit, under it on a phone.
                        LogosItemLayout {
                            objectName: "labelEditor"
                            visible: subItem.editing
                            Layout.fillWidth: true
                            spacing: Theme.spacing.small
                            LogosTextField { objectName: "labelField"; text: root.labelDraft
                                             onTextChanged: root.labelDraft = text }
                            meta: [
                                LogosButton { objectName: "saveLabelButton"; text: "Save"; variant: LogosButton.Variant.Primary
                                              onClicked: root.saveLabel(subItem.modelData.index, root.labelDraft) },
                                LogosButton { text: "Cancel"; onClicked: root.labelIndex = -1 }
                            ]
                        }
                    }
                }
            }
        }
        rightActions: [ LogosButton { objectName: "manageAddressesDone"; text: "Done"; onClicked: manageAddressesSheet.close() } ]
    }

    // Change password (ADR-0014): a sheet, waits for its job, shows a failure in itself (ADR-0013).
    LogosDialog {
        id: passwordSheet
        objectName: "passwordSheet"
        closePolicy: root.sheetClosePolicy(root.sheetJob === "change password")
        title: "Change password"
        preferredWidth: root.sheetWidth
        onOpened: { oldPw.text = ""; newPw.text = ""; newPw2.text = ""; root.sheetError = ""; oldPw.forceActiveFocus() }
        onClosed: { oldPw.text = ""; newPw.text = ""; newPw2.text = ""; root.sheetError = ""; if (root.sheetJob === "change password") root.sheetJob = "" }
        body: ColumnLayout {
            spacing: Theme.spacing.small
            LogosTextField { id: oldPw; enabled: root.sheetJob === ""; objectName: "oldPasswordField"; placeholderText: "Current password"; echoMode: TextInput.Password; Layout.fillWidth: true; Component.onCompleted: textInput.passwordMaskDelay = 0 }
            LogosTextField { id: newPw; enabled: root.sheetJob === ""; objectName: "newPasswordField"; placeholderText: "New password"; echoMode: TextInput.Password; Layout.fillWidth: true; Component.onCompleted: textInput.passwordMaskDelay = 0 }
            LogosTextField { id: newPw2; enabled: root.sheetJob === ""; objectName: "newPasswordRepeatField"; placeholderText: "Repeat the new password"; echoMode: TextInput.Password; Layout.fillWidth: true; Component.onCompleted: textInput.passwordMaskDelay = 0 }
            LogosText { visible: newPw2.text !== "" && newPw.text !== newPw2.text; text: "The new passwords don't match."; color: Theme.palette.error }
            LogosText { objectName: "passwordSheetError"; visible: text !== ""; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap
                        textFormat: Text.PlainText; color: Theme.palette.error; text: root.sheetError }
        }
        rightActions: [
            LogosButton { text: "Cancel"; enabled: root.sheetJob === ""; onClicked: passwordSheet.close() },
            LogosButton {
                objectName: "changePasswordButton"
                text: root.sheetJob === "change password" ? "Changing…" : "Change"
                variant: LogosButton.Variant.Primary
                enabled: !root.busy && root.sheetJob === "" && oldPw.text !== "" && newPw.text !== "" && newPw.text === newPw2.text
                onClicked: {
                    var o = oldPw.text, n = newPw.text
                    root.startSheetJob("change password", function () { backend.changePassword(o, n) })
                }
            }
        ]
    }

    // Recovery phrase and keys (ADR-0014): typed and shown here only; closing the sheet forgets both.
    LogosDialog {
        id: secretsSheet
        objectName: "secretsSheet"
        title: "Recovery phrase and keys"
        preferredWidth: root.contentMax
        onOpened: { revealPw.text = ""; root.secretsError = ""; root.hideSecret(); revealPw.forceActiveFocus() }
        onClosed: { revealPw.text = ""; root.secretsError = ""; root.hideSecret() }
        body: ColumnLayout {
            spacing: Theme.spacing.small
            LogosText { Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap; color: Theme.palette.textSecondary
                        text: "Anyone with the recovery phrase can spend this wallet's money; anyone with the view key can see its payments. Show them only where nobody can see your screen." }
            LogosTextField { id: revealPw; objectName: "revealPasswordField"; visible: root.shownSecret === ""
                             placeholderText: "Wallet password"; echoMode: TextInput.Password; Layout.fillWidth: true; Component.onCompleted: textInput.passwordMaskDelay = 0 }
            LogosText { objectName: "secretsError"; visible: text !== ""; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap
                        textFormat: Text.PlainText; color: Theme.palette.error; text: root.secretsError }
            ColumnLayout {
                visible: root.shownSecret !== ""
                Layout.fillWidth: true
                spacing: Theme.spacing.small
                LogosText { font.weight: Theme.typography.weightBold
                            text: root.secretKind === "mnemonic seed" ? "Your recovery phrase" : "Your view key" }
                TextEdit { objectName: "secretText"; text: root.shownSecret; readOnly: true; selectByMouse: true; wrapMode: TextEdit.Wrap
                           Layout.fillWidth: true; color: Theme.palette.text; font.family: Theme.typography.mono }
                LogosText { Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap; color: Theme.palette.warning; font.pixelSize: Theme.typography.secondaryText
                            text: "Write it down and keep it safe. It isn't kept on screen: closing this hides it." }
            }
        }
        rightActions: [
            LogosButton { objectName: "copySecretButton"; visible: root.shownSecret !== ""; text: "Copy"
                          onClicked: root.copyText(root.secretKind === "mnemonic seed" ? "Recovery phrase" : "View key", root.shownSecret) },
            LogosButton { objectName: "revealViewKeyButton"; visible: root.shownSecret === ""; text: "Show view key"
                          variant: root.viewOnly ? LogosButton.Variant.Primary : LogosButton.Variant.Secondary
                          enabled: revealPw.text !== ""; onClicked: root.reveal("secret view key") },
            LogosButton { objectName: "revealSeedButton"; visible: root.shownSecret === "" && !root.viewOnly; text: "Show recovery phrase"
                          variant: LogosButton.Variant.Primary
                          enabled: revealPw.text !== ""; onClicked: root.reveal("mnemonic seed") },
            LogosButton { objectName: "secretsDone"; visible: root.shownSecret !== ""; text: "Done"; variant: LogosButton.Variant.Primary
                          onClicked: secretsSheet.close() }
        ]
    }

    // Forget a wallet (ADR-0015): deleted for good, so the warning says what is lost and asks for the
    // wallet's name typed back before the button wakes up.
    LogosWarningDialog {
        id: forgetSheet
        objectName: "forgetSheet"
        closePolicy: root.sheetClosePolicy(root.sheetJob === "forget")
        title: "Forget this wallet?"
        preferredWidth: root.sheetWidth
        accentColor: Theme.palette.error
        onOpened: { forgetConfirm.text = ""; root.sheetError = "" }
        onClosed: { forgetConfirm.text = ""; root.sheetError = ""; root.forgetTarget = ""; if (root.sheetJob === "forget") root.sheetJob = "" }
        body: ColumnLayout {
            spacing: Theme.spacing.small
            LogosText { Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap; textFormat: Text.PlainText
                        text: "“" + root.forgetTarget + "” and its keys are deleted from this computer, for good. This can't be undone." }
            LogosText { Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap; color: Theme.palette.textSecondary
                        text: "Its money stays on the chain. Without the recovery phrase nobody can reach it again, you included: "
                              + "make sure you have the 25 words before you go on." }
            LogosText { Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap; color: Theme.palette.textSecondary
                        textFormat: Text.PlainText; text: "Type “" + root.forgetTarget + "” to confirm." }
            LogosTextField { id: forgetConfirm; objectName: "forgetConfirmField"; Layout.fillWidth: true; placeholderText: "Wallet name" }
            LogosText { objectName: "forgetSheetError"; visible: text !== ""; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap
                        textFormat: Text.PlainText; color: Theme.palette.error; text: root.sheetError }
        }
        rightActions: [
            LogosButton { text: "Cancel"; enabled: root.sheetJob === ""; onClicked: forgetSheet.close() },
            LogosButton {
                objectName: "forgetWalletButton"
                text: root.sheetJob === "forget" ? "Forgetting…" : "Forget wallet"
                variant: LogosButton.Variant.Primary
                enabled: root.canForget && root.sheetJob === "" && root.forgetTarget !== "" && forgetConfirm.text === root.forgetTarget
                onClicked: { var n = root.forgetTarget; root.startSheetJob("forget", function () { backend.forgetWallet(n) }) }
            }
        ]
    }

    // One way in to a new wallet (ADR-0006): create, or restore from a phrase or from keys.
    LogosDialog {
        id: addWalletSheet
        objectName: "addWalletSheet"
        title: "Add a wallet"
        preferredWidth: root.sheetWidth
        component AddOption: LogosFrame {
            id: addOption
            property string name: ""
            property string label: ""
            property string detail: ""
            signal chosen()
            Layout.fillWidth: true
            enabled: root.ready && !root.busy && !root.nodeSetupNeeded
            // What it does, then Choose: beside it while it fits, under it on a phone.
            contentItem: LogosItemLayout {
                spacing: Theme.spacing.small
                ColumnLayout {
                    spacing: Theme.spacing.tiny / 2
                    LogosText { text: addOption.label; font.weight: Theme.typography.weightBold; Layout.fillWidth: true; wrapMode: Text.Wrap }
                    LogosText { text: addOption.detail; Layout.fillWidth: true; wrapMode: Text.Wrap; color: Theme.palette.textSecondary
                                font.pixelSize: Theme.typography.secondaryText }
                }
                meta: [ Item { Layout.fillWidth: true },
                        LogosButton { objectName: addOption.name; text: "Choose"; enabled: addOption.enabled
                                      onClicked: addOption.chosen() } ]
            }
        }
        body: ColumnLayout {
            spacing: Theme.spacing.small
            AddOption { name: "newWalletButton"; label: "Create a new wallet"; detail: "A new recovery phrase, shown once for you to write down."
                        onChosen: { addWalletSheet.close(); createSheet.open() } }
            AddOption { name: "restoreSeedOpen"; label: "Restore from a recovery phrase"; detail: "The 25 words of a Monero wallet you have."
                        onChosen: { addWalletSheet.close(); seedSheet.open() } }
            AddOption { name: "restoreKeysOpen"; label: "Restore from keys"; detail: "Its address and view key; add the spend key to send, leave it out for view-only."
                        onChosen: { addWalletSheet.close(); keysSheet.open() } }
        }
    }

    LogosDialog {
        id: createSheet
        objectName: "createWalletSheet"
        closePolicy: root.sheetClosePolicy(root.sheetJob === "create")
        title: "Create a wallet"
        preferredWidth: root.wideSheetWidth
        onOpened: { cName.text = ""; cLabel.text = ""; cPw.text = ""; cPw2.text = ""; root.sheetError = "" }
        onClosed: { cPw.text = ""; cPw2.text = ""; root.sheetError = ""; if (root.sheetJob === "create") root.sheetJob = "" }
        body: ColumnLayout {
            spacing: Theme.spacing.small
            LogosTextField { id: cName; objectName: "createNameField"; placeholderText: "Wallet name"; Layout.fillWidth: true }
            LogosTextField { id: cLabel; objectName: "createLabelField"; placeholderText: "Description (optional)"; Layout.fillWidth: true }
            LogosText { Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap; color: Theme.palette.textTertiary; font.pixelSize: Theme.typography.secondaryText
                        text: "Shown under the wallet's name in your list, e.g. “Savings” or “Shop till”. Only on this computer." }
            LogosTextField { id: cPw; enabled: root.sheetJob === ""; objectName: "createPasswordField"; placeholderText: "Add a strong password"; echoMode: TextInput.Password; Layout.fillWidth: true; Component.onCompleted: textInput.passwordMaskDelay = 0 }
            LogosTextField { id: cPw2; enabled: root.sheetJob === ""; placeholderText: "Repeat password"; echoMode: TextInput.Password; Layout.fillWidth: true; Component.onCompleted: textInput.passwordMaskDelay = 0 }
            LogosText { visible: cPw.text !== cPw2.text && cPw2.text !== ""; text: "Passwords do not match" }
            LogosButton {
                objectName: "createButton"; text: root.sheetJob === "create" ? "Creating…" : "Create wallet"
                variant: LogosButton.Variant.Primary
                enabled: root.ready && !root.busy && root.sheetJob === "" && cName.text !== "" && cPw.text !== "" && cPw.text === cPw2.text
                onClicked: {
                    var n = cName.text, pw = cPw.text, l = cLabel.text
                    root.startSheetJob("create", function () { backend.createWallet(n, pw, l) })
                }
            }
            LogosText { objectName: "createSheetError"; visible: text !== ""; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap
                        textFormat: Text.PlainText; color: Theme.palette.error; text: root.sheetError }
            LogosText { wrapMode: Text.Wrap; Layout.fillWidth: true; Layout.preferredWidth: 1; color: Theme.palette.textSecondary
                        text: "The wallet opens once it is created. Write down your mnemonic seed and keep it safe — "
                              + "Settings › Show seed & keys, behind your password." }
        }
    }

    LogosDialog {
        id: seedSheet
        objectName: "restoreSeedSheet"
        closePolicy: root.sheetClosePolicy(root.sheetJob === "restore")
        title: "Restore from a recovery phrase"
        preferredWidth: root.wideSheetWidth
        onOpened: root.sheetError = ""
        onClosed: { rSeed.text = ""; rPw.text = ""; root.sheetError = ""; if (root.sheetJob === "restore") root.sheetJob = "" }
        body: ColumnLayout {
            spacing: Theme.spacing.small
            LogosTextField { id: rName; placeholderText: "Wallet name"; Layout.fillWidth: true }
            // LogosTextArea sets placeholderTextColor from the theme; the raw TextArea
            // left the 25-word prompt unreadable on the dark background.
            LogosTextArea { id: rSeed; objectName: "seedField"; placeholderText: "25-word mnemonic seed"; Layout.fillWidth: true; Layout.preferredHeight: Theme.size.controlLarge * 2 + Theme.spacing.small }
            LogosTextField { id: rHeight; objectName: "seedHeightField"; placeholderText: "Restore height"; Layout.fillWidth: true; validator: IntValidator { bottom: 0 } }
            // On screen, not in the placeholder, which a phone's width cuts short.
            LogosText { objectName: "seedHeightHint"; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap
                        color: Theme.palette.textTertiary; font.pixelSize: Theme.typography.secondaryText
                        text: "The block to scan from. 0 scans from the start of the chain, which takes hours." }
            LogosTextField { id: rPw; enabled: root.sheetJob === ""; placeholderText: "New wallet password"; echoMode: TextInput.Password; Layout.fillWidth: true; Component.onCompleted: textInput.passwordMaskDelay = 0 }
            LogosButton {
                objectName: "restoreSeedButton"
                text: root.sheetJob === "restore" ? "Restoring…" : "Restore"
                variant: LogosButton.Variant.Primary
                enabled: root.ready && !root.busy && root.sheetJob === "" && rName.text !== "" && rSeed.text.trim().split(/\s+/).length === 25 && rPw.text !== ""
                onClicked: {
                    var n = rName.text, pw = rPw.text, sd = rSeed.text.trim(), h = parseInt(rHeight.text || "0")
                    root.startSheetJob("restore", function () { backend.restoreFromSeed(n, pw, sd, h, "") })
                }
            }
            LogosText { objectName: "seedSheetError"; visible: text !== ""; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap
                        textFormat: Text.PlainText; color: Theme.palette.error; text: root.sheetError }
        }
    }

    LogosDialog {
        id: keysSheet
        objectName: "restoreKeysSheet"
        closePolicy: root.sheetClosePolicy(root.sheetJob === "restore")
        title: "Restore from keys"
        preferredWidth: root.wideSheetWidth
        onOpened: root.sheetError = ""
        onClosed: { kView.text = ""; kSpend.text = ""; kPw.text = ""; root.sheetError = ""; if (root.sheetJob === "restore") root.sheetJob = "" }
        body: ColumnLayout {
            spacing: Theme.spacing.small
            LogosTextField { id: kName; placeholderText: "Wallet name"; Layout.fillWidth: true }
            LogosTextField { id: kAddr; placeholderText: "Primary address"; Layout.fillWidth: true }
            LogosTextField { id: kView; placeholderText: "Private view key"; Layout.fillWidth: true }
            LogosTextField { id: kSpend; objectName: "spendKeyField"; placeholderText: "Private spend key"; Layout.fillWidth: true }
            LogosText { objectName: "spendKeyHint"; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap
                        color: Theme.palette.textTertiary; font.pixelSize: Theme.typography.secondaryText
                        text: "Leave the spend key empty for a view-only wallet." }
            LogosTextField { id: kHeight; placeholderText: "Restore height"; Layout.fillWidth: true; validator: IntValidator { bottom: 0 } }
            LogosTextField { id: kPw; enabled: root.sheetJob === ""; placeholderText: "New wallet password"; echoMode: TextInput.Password; Layout.fillWidth: true; Component.onCompleted: textInput.passwordMaskDelay = 0 }
            LogosButton {
                objectName: "restoreKeysButton"
                text: root.sheetJob === "restore" ? "Restoring…" : (kSpend.text === "" ? "Restore view-only wallet" : "Restore wallet")
                variant: LogosButton.Variant.Primary
                enabled: root.ready && !root.busy && root.sheetJob === "" && kName.text !== "" && kAddr.text !== "" && kView.text !== "" && kPw.text !== ""
                onClicked: {
                    var n = kName.text, pw = kPw.text, a = kAddr.text, vk = kView.text, sk = kSpend.text, h = parseInt(kHeight.text || "0")
                    root.startSheetJob("restore", function () { backend.restoreFromKeys(n, pw, a, vk, sk, h, "") })
                }
            }
            LogosText { objectName: "keysSheetError"; visible: text !== ""; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap
                        textFormat: Text.PlainText; color: Theme.palette.error; text: root.sheetError }
        }
    }

    // Which Tor, wherever the choice above it uses Tor: the one that comes with Logos, or your own.
    // The stored record's two addresses, for Settings.
    component StoredAddresses: GridLayout {
        property string prefix: ""
        columns: 2; columnSpacing: Theme.spacing.medium; rowSpacing: Theme.spacing.small
        Layout.fillWidth: true
        LogosText { text: "Direct address"; color: Theme.palette.textSecondary }
        LogosText { objectName: parent.prefix + "Url"; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.WrapAnywhere; textFormat: Text.PlainText
                    color: Theme.palette.textSecondary; text: root.nodeCfg.url || "—" }
        LogosText { text: "Address over Tor"; color: Theme.palette.textSecondary }
        LogosText { objectName: parent.prefix + "Onion"; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.WrapAnywhere; textFormat: Text.PlainText
                    color: Theme.palette.textSecondary; text: root.nodeCfg.onionUrl || "—" }
    }

    component WhichTor: ColumnLayout {
        id: which
        property string prefix: ""
        // The sheet edits the draft; Settings passes the stored choice, read-only.
        property bool readOnly: false
        property string choice: root.ndWhichTor
        property string proxy: root.ndProxyText
        // Your own Tor is for people who run one: shown once asked for, or when it is the choice (ADR-0011).
        property bool advanced: false
        Layout.fillWidth: true
        spacing: Theme.spacing.tiny
        LogosText { text: "Which Tor"; font.weight: Theme.typography.weightBold }
        // The radio, then its state chip and Manage Tor: beside its label while they fit, under it on a phone.
        Flow {
            id: whichTorFlow
            Layout.fillWidth: true
            spacing: Theme.spacing.small
            // Its label wraps where the line is short: Basecamp 0.4.0's radio (b632215) neither wraps nor elides.
            LogosRadioButton { id: builtInTorRadio; width: Math.min(implicitWidth, whichTorFlow.width); labelItem.wrapMode: Text.Wrap
                               objectName: which.prefix + "BuiltInTor"; checkable: false; checked: which.choice === "tor"; enabled: !which.readOnly
                               text: "The Tor that comes with Logos"; onClicked: root.ndWhichTor = "tor" }
            Centred { line: builtInTorRadio.height; visible: which.choice === "tor" && root.torView !== null
                      LogosBadge { objectName: which.prefix + "TorChip"; text: root.torChipText(); color: root.torChipColor() } }
            Centred { line: builtInTorRadio.height; visible: which.choice === "tor"
                      LogosLink { objectName: which.prefix + "ManageTor"; text: "Manage Tor…"; underline: false; onActivated: root.manageTor() } }
        }
        LogosLink { objectName: which.prefix + "AdvancedTor"; visible: !which.readOnly && which.choice === "tor" && !which.advanced
                    text: "Use your own Tor instead…"; underline: false; onActivated: which.advanced = true }
        LogosRadioButton { objectName: which.prefix + "OwnTor"; checkable: false; checked: which.choice === "own"; enabled: !which.readOnly
                           visible: which.readOnly ? which.choice === "own" : (which.advanced || which.choice === "own")
                           text: "Your own Tor"; onClicked: root.ndWhichTor = "own" }
        LogosTextField { objectName: which.prefix + "ProxyField"; visible: which.choice === "own" && !which.readOnly; Layout.fillWidth: true
                         Layout.leftMargin: Theme.spacing.xlarge + Theme.spacing.small
                         placeholderText: "Its SOCKS address, e.g. socks5h://127.0.0.1:9050"
                         text: which.proxy; onTextChanged: if (!which.readOnly) root.ndProxyText = text }
        LogosText { objectName: which.prefix + "ProxyText"; visible: which.choice === "own" && which.readOnly; Layout.fillWidth: true; Layout.preferredWidth: 1
                    Layout.leftMargin: Theme.spacing.xlarge + Theme.spacing.small; textFormat: Text.PlainText
                    wrapMode: Text.WrapAnywhere; color: Theme.palette.textSecondary; text: which.proxy }
        LogosText { objectName: which.prefix + "TorNote"; visible: text !== ""; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap
                    textFormat: Text.PlainText; color: Theme.palette.error; text: root.torNote }
    }

    LogosDialog {
        id: nodeSheet
        objectName: "nodeSheet"
        closePolicy: root.sheetClosePolicy(root.torUseSending)
        title: "Network"
        preferredWidth: root.formSheetWidth
        onOpened: {
            root.resetNodeForm()
            backend.refreshLocalNode()
        }
        // One decision, top to bottom: your own node or public sources, and under each only what it uses.
        // The sheet's body scrolls; Done stays in view below it.
        body: ColumnLayout {
            spacing: Theme.spacing.small
                ColumnLayout {
                    id: nodeForm
                    // Named so a test can assert REACHABILITY: findByProperty ignores visibility, so the
                    // fields alone would pass even with this sheet hidden behind an open wallet.
                    objectName: "walletsNodePage"
                    Layout.fillWidth: true
                    // Clear of the sheet's scroll bar, which is drawn over the body and would take clicks
                    // meant for its right edge.
                    Layout.rightMargin: nodeSheet.scrollViewItem.effectiveScrollBarWidth
                    spacing: Theme.spacing.small
                    readonly property int indent: Theme.spacing.xlarge + Theme.spacing.small

                    // The network is picked here now, behind the chip (ADR-0002): only while no wallet is open.
                    LogosItemLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacing.small
                        LogosText { text: "Network"; font.pixelSize: Theme.typography.subtitleText; font.weight: Theme.typography.weightBold }
                        trailing: [ LogosComboBox {
                            id: networkPicker
                            objectName: "networkPicker"
                            readonly property int shownIndex: Math.max(0, (root.networks.networks || []).indexOf(root.displayedNetwork))
                            enabled: root.canPickNetwork
                            model: root.networks.networks || []
                            placeholderText: root.displayedNetwork || "—"
                            textColor: root.displayedNetwork === "mainnet" ? Theme.palette.success : Theme.palette.accentOrange
                            // Set, not bound: a new model and a pick both reset currentIndex. A refused switch shows the network in use.
                            function showNetwork() { currentIndex = shownIndex }
                            onModelChanged: Qt.callLater(showNetwork)
                            onShownIndexChanged: Qt.callLater(showNetwork)
                            Component.onCompleted: showNetwork()
                            onActivated: function (index) {
                                root.selectNetwork(textAt(index))
                                Qt.callLater(showNetwork)
                            }
                        } ]
                    }
                    LogosText { objectName: "networkHint"; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap; color: Theme.palette.textTertiary
                                font.pixelSize: Theme.typography.secondaryText
                                text: root.walletOpen ? "Close the wallet to change the network or where it gets the chain."
                                      : root.displayedNetwork === "mainnet" ? "Mainnet: real money." : "A test network: its coins have no value." }
                    // An install from before Use Tor for connected directly; say it once, with the way out (ADR-0003).
                    LogosNotice {
                        objectName: "upgradedDirectNotice"
                        Layout.fillWidth: true
                        shown: root.upgradedDirect && !root.torUseLocked
                        title: "This wallet connected directly so far"
                        message: "Public nodes could see your IP address with your payments. Recommended: Tor for anything that identifies you."
                        actions: [ LogosButton { objectName: "upgradedUseRecommended"; text: "Use Tor for what identifies you"
                                                 variant: LogosButton.Variant.Primary; enabled: root.ready && !root.torUseSending
                                                 onClicked: root.useRecommended() } ]
                    }
                    LogosText { text: "Where the wallet gets Monero's chain"; font.pixelSize: Theme.typography.subtitleText; font.weight: Theme.typography.weightBold
                                Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap
                                Layout.topMargin: Theme.spacing.small }
                    LogosText { objectName: "nodeNetworkLine"; textFormat: Text.PlainText; wrapMode: Text.Wrap; Layout.fillWidth: true; Layout.preferredWidth: 1
                                color: Theme.palette.textSecondary; text: root.torUseNetworkLine() }
                    LogosText { objectName: "torUseIntro"; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap
                                color: Theme.palette.textSecondary; text: root.torUseIntro }
                    LogosNotice {
                        objectName: "nodeSetupSheetNotice"
                        Layout.fillWidth: true
                        shown: root.nodeSetupNeeded
                        title: "Not saved for " + (root.torUseNetwork || "this network") + " yet"
                        message: "Wallets open on " + (root.torUseNetwork || "this network") + " once you save. Check where the "
                                 + "wallet gets the chain and what to use Tor for, then press Save."
                    }
                    LogosText { objectName: "torUseLocked"; visible: root.torUseLocked; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap
                                color: Theme.palette.textSecondary; text: "Close the wallet to change this." }

                    ColumnLayout {
                        Layout.fillWidth: true
                        enabled: root.ready && !root.torUseLocked
                        spacing: Theme.spacing.small

                        Flow {
                            Layout.fillWidth: true
                            spacing: Theme.spacing.small
                            LogosRadioButton { id: ownRadio; width: Math.min(implicitWidth, parent.width)
                                               objectName: "sourceOwn"; checkable: false; checked: root.ndSource === "own"; text: "Your own node"
                                               onClicked: root.chooseNodeSource("own") }
                            Centred { line: ownRadio.height; LogosText { text: "· the most private"; color: Theme.palette.textTertiary } }
                            Centred { line: ownRadio.height
                                      ChoiceInfo { objectName: "ownNodeInfo"; title: "Your own node"; lines: [{ name: "ownNodeNote", text: root.ownNodeNote }] } }
                        }
                        LogosText { Layout.fillWidth: true; Layout.preferredWidth: 1; Layout.leftMargin: nodeForm.indent; wrapMode: Text.Wrap
                                    color: Theme.palette.textSecondary; text: root.ownNodeSummary }
                        ColumnLayout {
                            objectName: "ownNodeOption"
                            visible: root.ndSource === "own"
                            Layout.fillWidth: true
                            Layout.leftMargin: nodeForm.indent
                            spacing: Theme.spacing.small
                            Flow {
                                Layout.fillWidth: true
                                spacing: Theme.spacing.small
                                LogosRadioButton { id: inLogosRadio; width: Math.min(implicitWidth, parent.width)
                                                   objectName: "ownInLogos"; checkable: false; checked: root.ndOwnKind === "logos"; text: "In Logos"
                                                   enabled: root.localOffered; onClicked: root.chooseNodeSource("own", "logos") }
                                Centred { line: inLogosRadio.height; visible: root.localNode.available === true
                                          LogosBadge { objectName: "ownInLogosState"; text: ((root.localNode.status || {}).state || "unknown")
                                                       color: ((root.localNode.status || {}).state === "running") ? Theme.palette.success : Theme.palette.warning } }
                            }
                            ColumnLayout {
                                objectName: "localNodePane"
                                // Shown without a node too: Open Monero Node is how to get one.
                                visible: root.ndOwnKind === "logos" || !root.localOffered
                                Layout.fillWidth: true
                                Layout.leftMargin: nodeForm.indent
                                spacing: Theme.spacing.tiny
                                LogosText { objectName: "localNodeState"; textFormat: Text.PlainText; wrapMode: Text.Wrap; Layout.fillWidth: true; Layout.preferredWidth: 1
                                            color: Theme.palette.textSecondary; text: root.localNodeLine() }
                                LogosText { objectName: "localNodeAddress"; visible: !!root.localNode.rpcUrl; textFormat: Text.PlainText
                                            wrapMode: Text.WrapAnywhere; Layout.fillWidth: true; Layout.preferredWidth: 1; color: Theme.palette.textSecondary
                                            text: "Address: " + (root.localNode.rpcUrl || "") }
                                RowLayout {
                                    LogosButton { objectName: "manageLocalNodeButton"; text: "Open Monero Node…"; onClicked: root.manageLocalNode() }
                                    Item { Layout.fillWidth: true }
                                }
                                LogosText { objectName: "nodeIntentNote"; visible: text !== ""; textFormat: Text.PlainText; wrapMode: Text.Wrap
                                            Layout.fillWidth: true; Layout.preferredWidth: 1; color: Theme.palette.error; text: root.nodeIntentNote }
                                LogosText { objectName: "ownNodePeers"; visible: root.ndOwnKind === "logos"; Layout.fillWidth: true; Layout.preferredWidth: 1
                                            wrapMode: Text.Wrap; color: Theme.palette.textTertiary
                                            text: "The wallet's connection never leaves this computer. The node's own connections to its peers "
                                                  + "are set in the Monero Node app, which can send them through a proxy." }
                                // Follows the node while the user starts it elsewhere. Only while it is there to ask:
                                // an absent module costs 1.5 s per read.
                                Timer { interval: 3000; repeat: true
                                        running: nodeSheet.opened && root.ndMode === "local" && root.localNode.available === true
                                        onTriggered: backend.refreshLocalNode() }
                            }

                            LogosRadioButton { objectName: "ownAtAddress"; checkable: false; checked: root.ndOwnKind === "address"; text: "At an address"
                                               onClicked: root.chooseNodeSource("own", "address") }
                            ColumnLayout {
                                objectName: "ownAddressPane"
                                visible: root.ndOwnKind === "address"
                                Layout.fillWidth: true
                                Layout.leftMargin: nodeForm.indent
                                spacing: Theme.spacing.tiny
                                LogosText { text: "A node you run elsewhere."; color: Theme.palette.textSecondary }
                                LogosTextField { id: ndOwnAddr; objectName: "ownAddressField"; Layout.fillWidth: true
                                                 placeholderText: "http(s)://host:port, e.g. http://192.168.1.10:18081" }
                                LogosText { objectName: "ownRouteLine"; visible: text !== ""; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap
                                            color: Theme.palette.textSecondary
                                            text: root.ndOwnAddressKind === "lan" ? "Reached directly. Tor can't reach your network."
                                                  : root.ndOwnAddressKind === "onion" ? "Always reached through Tor." : "" }
                                LogosSwitch { objectName: "ownTorSwitch"; visible: root.ndOwnAddressKind === "internet"; text: "Reach it through Tor"
                                              checkable: false; checked: root.ndOwnTor; onClicked: root.ndOwnTor = !root.ndOwnTor }
                                LogosText { objectName: "ownTorSwitchNote"; visible: root.ndOwnAddressKind === "internet"; Layout.fillWidth: true; Layout.preferredWidth: 1
                                            wrapMode: Text.Wrap; color: Theme.palette.textTertiary
                                            text: "Otherwise its network sees this computer reaching your node." }
                                WhichTor { prefix: "own"; visible: root.ndUsesTor }
                                GridLayout {
                                    columns: 2; columnSpacing: Theme.spacing.medium; rowSpacing: Theme.spacing.small
                                    Layout.fillWidth: true
                                    LogosText { text: "Login"; color: Theme.palette.textSecondary }
                                    LogosTextField { id: ndUser; objectName: "nodeUserField"; Layout.fillWidth: true; placeholderText: "Username (optional)" }
                                    LogosText { text: "Password"; color: Theme.palette.textSecondary }
                                    RowLayout {
                                        Layout.fillWidth: true
                                        LogosTextField { id: ndPass; objectName: "nodePasswordField"; Layout.fillWidth: true
                                                    echoMode: TextInput.Password
                                                    Component.onCompleted: textInput.passwordMaskDelay = 0
                                                    // The armed Clear has to be VISIBLE.
                                                    placeholderText: root.clearNodePassword ? "will be CLEARED when you save"
                                                                     : (root.nodeCfg.hasPassword && root.nodeCfg.own === true ? "unchanged — type to replace" : "optional") }
                                        LogosButton { visible: !!root.nodeCfg.hasPassword && root.nodeCfg.own === true; text: "Clear stored"
                                                      onClicked: { ndPass.text = ""; root.clearNodePassword = true } }
                                    }
                                }
                                // LogosCheckbox, not CheckBox: the raw control colours its own label, and
                                // under the dark theme that is near-black on near-black.
                                LogosCheckbox { id: ndTrusted; objectName: "nodeTrustedBox"; text: "Trusted daemon"
                                                visible: root.isLoopback(ndOwnAddr.text) }
                            }
                            // Where payments go out, with your node stored. Stored at once, like Use Tor for.
                            ColumnLayout {
                                objectName: "localSendsPane"
                                visible: root.sendsShown
                                Layout.fillWidth: true
                                Layout.topMargin: Theme.spacing.small
                                spacing: Theme.spacing.tiny
                                LogosText { text: "Sending payments"; font.weight: Theme.typography.weightBold }
                                SendsOption { via: "servers"; label: "Through a public node, over Tor"; note: root.sendsServersNote }
                                LogosText { objectName: "localSendsServersLine"; visible: root.localSends === "servers"
                                            Layout.fillWidth: true; Layout.preferredWidth: 1; Layout.leftMargin: nodeForm.indent; wrapMode: Text.Wrap
                                            textFormat: Text.PlainText; color: Theme.palette.textTertiary
                                            text: root.sendNode.operator ? "Through " + root.sendNode.operator + "'s node, at its onion address."
                                                                         : "Through a public node, at its onion address." }
                                SendsOption { via: "node"; label: "Through your node"; note: root.sendsNodeNote }
                                LogosText { objectName: "localSendsNote"; visible: text !== ""; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap
                                            textFormat: Text.PlainText; color: Theme.palette.error; text: root.sendsNote }
                            }
                        }

                        RowLayout {
                            Layout.topMargin: Theme.spacing.small
                            spacing: Theme.spacing.small
                            LogosRadioButton { objectName: "sourcePublic"; checkable: false; checked: root.ndSource === "public"; text: "Public sources"
                                               onClicked: root.chooseNodeSource("public") }
                            Item { Layout.fillWidth: true }
                        }
                        LogosText { Layout.fillWidth: true; Layout.preferredWidth: 1; Layout.leftMargin: nodeForm.indent; wrapMode: Text.Wrap
                                    color: Theme.palette.textSecondary; text: root.publicSummary }
                        ColumnLayout {
                            objectName: "publicSourcesOption"
                            visible: root.ndSource === "public"
                            Layout.fillWidth: true
                            Layout.leftMargin: nodeForm.indent
                            spacing: Theme.spacing.small

                            Flow {
                                Layout.fillWidth: true
                                spacing: Theme.spacing.small
                                LogosRadioButton { id: pickedRadio; width: Math.min(implicitWidth, parent.width)
                                                   objectName: "publicPicked"; checkable: false; checked: root.ndPublicKind === "picked"
                                                   text: "A node picked for you"; onClicked: root.chooseNodeSource("public", "picked") }
                                Centred { line: pickedRadio.height
                                          ChoiceInfo { objectName: "publicPickedInfo"; title: "A node picked for you"
                                                       lines: [{ name: "publicPickedNote", text: "The wallet's default for this network. On mainnet it moves to "
                                                                 + "another of three operators' nodes when the one in use stops answering well." }] } }
                            }
                            LogosRadioButton { objectName: "publicChosen"; checkable: false; checked: root.ndPublicKind === "chosen"
                                               text: "A node you choose"; onClicked: root.chooseNodeSource("public", "chosen") }
                            GridLayout {
                                objectName: "publicChosenPane"
                                visible: root.ndPublicKind === "chosen"
                                columns: 2; columnSpacing: Theme.spacing.medium; rowSpacing: Theme.spacing.small
                                Layout.fillWidth: true
                                Layout.leftMargin: nodeForm.indent
                                LogosText { text: "Direct address"; color: Theme.palette.textSecondary }
                                LogosTextField { id: ndHost; objectName: "nodeHostField"; Layout.fillWidth: true
                                                 placeholderText: "http(s)://host:port, e.g. https://node2.monerodevs.org:38089" }
                                LogosText { text: "Address over Tor"; color: Theme.palette.textSecondary }
                                LogosTextField { id: ndOnion; objectName: "nodeOnionField"; Layout.fillWidth: true
                                                 placeholderText: "http://….onion:port (optional)" }
                                // With an address over Tor the pair is kept as a node you choose.
                                LogosText { objectName: "chosenLanNote"; visible: root.addressKind(ndHost.text) === "lan" && ndOnion.text.trim() === ""
                                            Layout.columnSpan: 2
                                            Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap; color: Theme.palette.textTertiary
                                            text: "This address is on your network, so it is saved as your own node and reached directly." }
                            }

                            // Changed only while no wallet is open. Absent from an older node module.
                            ColumnLayout {
                                id: torUseSettings
                                objectName: "torUseSettings"
                                visible: root.torUse !== ""
                                Layout.fillWidth: true
                                Layout.topMargin: Theme.spacing.small
                                spacing: Theme.spacing.small
                                LogosText { text: "Use Tor for"; font.weight: Theme.typography.weightBold }
                                LogosText { Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap; color: Theme.palette.textSecondary; text: root.torUseTorIntro }
                                // Above the choices: below them it is off screen on a small window.
                                LogosText { objectName: "torUseNote"; visible: text !== ""; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap
                                            textFormat: Text.PlainText; color: Theme.palette.error; text: root.torUseNote }
                                Repeater {
                                    model: root.torUseModes
                                    TorUseOption {
                                        required property string modelData
                                        prefix: "torUse_"
                                        mode: modelData
                                        chosen: root.ndPublicKind === "chosen"
                                        checked: root.torUse === modelData
                                        choosable: root.ready && !root.torUseLocked && !root.torUseSending
                                        onPicked: {
                                            if (modelData === root.torUse) return
                                            root.torUseNote = ""
                                            root.setTorUse(modelData, function (e) {
                                                root.torUseNote = e
                                                if (e !== "") return
                                                root.torUseAnswered = true
                                                root.torUseSaved = "Saved for " + (root.torUseNetwork || "this network") + ". It applies when a wallet opens."
                                                torUseSavedTimer.restart()
                                            })
                                        }
                                    }
                                }
                                LogosText { objectName: "torUseEveryMode"; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap; font.pixelSize: Theme.typography.secondaryText
                                            color: Theme.palette.textTertiary; text: root.torUseEveryMode }
                                LogosText { objectName: "torUseSavedLine"; visible: text !== ""; Layout.fillWidth: true; Layout.preferredWidth: 1; wrapMode: Text.Wrap
                                            textFormat: Text.PlainText; color: Theme.palette.success; text: root.torUseSaved }
                            }
                            WhichTor { prefix: "public"; visible: root.ndUsesTor }
                        }
                    }
                }
            LogosText { objectName: "nodeSheetStatus"; textFormat: Text.PlainText; wrapMode: Text.Wrap
                        Layout.fillWidth: true; Layout.preferredWidth: 1; color: Theme.palette.textSecondary; text: root.plainNodeLine()
                        HoverHandler { id: nodeStatusHover }
                        LogosToolTip { objectName: "nodeSheetStatusTip"; text: root.nodeLine(); visible: nodeStatusHover.hovered; delay: 400 } }
            // The heights its tooltip gives, on screen: no hover on a phone.
            LogosText { objectName: "nodeSheetDetail"; textFormat: Text.PlainText; wrapMode: Text.Wrap
                        Layout.fillWidth: true; Layout.preferredWidth: 1; color: Theme.palette.textTertiary
                        font.pixelSize: Theme.typography.secondaryText; text: root.chipDetail() }
            // A refused Save: the body scrolls to it, so it shows just above the button pressed.
            LogosText { id: nodeSetupNoteText; objectName: "nodeSetupNote"; visible: text !== ""; Layout.fillWidth: true; Layout.preferredWidth: 1
                        wrapMode: Text.Wrap; textFormat: Text.PlainText; color: Theme.palette.error; text: root.nodeSetupNote
                        property bool reveal: false
                        onTextChanged: { reveal = text !== ""; if (reveal) Qt.callLater(root.revealNodeSetupNote) }
                        onYChanged: if (reveal) Qt.callLater(root.revealNodeSetupNote) }
        }
        // Done stores a changed choice, then closes, like the Bitcoin and Zcash sheets. On a
        // network's first visit, Save stores the checked choice; wallets open after it.
        rightActions: [ LogosButton {
            objectName: "saveNodeButton"
            text: !root.nodeSetupNeeded ? "Done" : root.torUseSending ? "Saving…" : "Save"
            variant: root.nodeSetupNeeded ? LogosButton.Variant.Primary : LogosButton.Variant.Secondary
            enabled: !root.torUseSending && (root.nodeSetupNeeded || root.nodeDraftChanged() ? root.nodeDraftReady() : true)
            onClicked: {
                if (root.nodeSetupNeeded) { root.saveNodeSetup(); return }
                if (root.nodeDraftChanged()) {
                    // A refused save shows on the Wallets screen's error line.
                    backend.saveNodeConfig(JSON.stringify(root.nodeDraft()))
                    root.nodeSavePending = true
                }
                nodeSheet.close()
            }
        } ]
    }

}
