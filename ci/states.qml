import QtQuick
import QtQuick.Controls

// Drives the view through its node and Tor states against a fake backend: the first-run choice, the
// node sheet's own node or public sources, what Save stores for each, and an open wallet's route.
// Also the intents other apps raise at it (monero.wallet.unlock, monero.accounts.manage,
// monero.wallet.send, monero.wallet.review_send), as the backend hands them over from
// intents_module, and the two it asks for itself. Then a phone's width:
// every screen and sheet fits, the sheets and the address menu are bottom sheets, and on a desktop not.
// Prints STATES-OK, or STATES-FAIL with the cases that disagree.
Item {
    id: scene
    width: 1280; height: 900

    // The host injects `logos`; the view finds this one by name up its context chain. It has no
    // request() or respond(): the backend asks and answers intents, and a call from the view is a
    // TypeError.
    property QtObject logos: QtObject {
        signal viewModuleReadyChanged(string moduleName, bool isReady)
        function module(name) { return fake }
        function isViewModuleReady(name) { return true }
        // A reply arrives at once, or, while scene.holdWatch, when releaseWatch() lets it.
        function watch(reply, ok, err) { if (scene.holdWatch) scene.held.push(function () { ok(reply) }); else ok(reply) }
    }
    property bool holdWatch: false
    property string hadWallets: ""
    property var held: []
    function releaseWatch() { var h = held; held = []; holdWatch = false; h.forEach(function (f) { f() }) }

    QtObject {
        id: fake
        property string lastError: ""
        property bool dataLoading: false
        property bool busy: false
        property string statusJson: JSON.stringify({ state: "no_wallet", activeNetwork: "stagenet" })
        property string networksJson: JSON.stringify({ networks: ["mainnet", "stagenet"], active: "stagenet" })
        property string walletsJson: "[]"
        property string nodeHealthJson: "{}"
        property string balancesJson: ""
        property string receiveJson: ""
        property string qrModulesJson: ""
        property int selectedSubaddress: 0
        property string receiveUri: ""
        property string nodeConfigJson: "{}"
        property string localNodeJson: "{}"
        property string historyJson: ""
        property string pendingJobId: ""
        property string lastJobJson: ""
        property string sendRequestId: ""
        property string sendStatusJson: "{}"
        property string sendError: ""
        property string torUseJson: ""
        // What setTorUse answers: "" stores the mode, as the node does.
        property string torUseReply: ""
        property var calls: []
        function note(name, args) { calls = calls.concat([[name].concat(args)]) }
        function last(name) {
            for (var i = calls.length - 1; i >= 0; i--) if (calls[i][0] === name) return calls[i]
            return null
        }
        function setTorUse(m) {
            note("setTorUse", [m])
            if (torUseReply !== "") return torUseReply
            var o = JSON.parse(torUseJson || "{}")
            o.torUse = m
            o.torUseChosen = true
            torUseJson = JSON.stringify(o)
            return ""
        }
        // What setLocalSends answers: "" stores the route, as the node does.
        property string sendsReply: ""
        function setLocalSends(v) {
            note("setLocalSends", [v])
            if (sendsReply !== "") return sendsReply
            var h = JSON.parse(nodeHealthJson || "{}")
            if (h.sends) { h.sends.localSends = v; h.sends.localSendsChosen = true }
            nodeHealthJson = JSON.stringify(h)
            return ""
        }
        function saveNodeConfig(c) { note("saveNodeConfig", [JSON.parse(c)]) }
        function prepareSend(s) { note("prepareSend", [s]) }
        function refresh() {}
        function refreshHistory() {}
        function clearAndRefresh() {}
        function refreshLocalNode() {}
        function setActiveNetwork(n) { note("setActiveNetwork", [n]) }
        function openWallet(n, p) {}
        function createWallet(n, p, l) {}
        function restoreFromSeed(n, p, s, h, l) {}
        function restoreFromKeys(n, p, a, v, s, h, l) {}
        function changePassword(o, n) {}
        // What a reveal answers: "" is a refusal.
        property string secret: ""
        function revealSeed(p) { return secret }
        function revealViewKey(p) { return "" }
        function closeWallet() { note("closeWallet", []) }
        function createSubaddress(l) {}
        function selectSubaddress(i) {}
        function setReceiveAmount(a) {}
        function setSubaddressLabel(i, l) {}
        function confirmSend() {}
        function cancelSend() { note("cancelSend", []); dismissSend() }
        function dismissSend() { sendRequestId = ""; sendStatusJson = "{}"; sendError = "" }
        // reviewSend adopts a send another module prepared, as the backend does: the id first, then
        // the verdict ("" adopted). `reviewAdopts` false is a request the backend does not know;
        // `recordedRequester` is who the backend says called prepare_send ("" on an older backend).
        property bool reviewAdopts: true
        property string recordedRequester: "muster"
        function reviewSend(id, by) {
            note("reviewSend", [id, by])
            if (!reviewAdopts) return "unknown request"
            if (recordedRequester !== "" && by !== recordedRequester) return "not your request"
            sendRequestId = id
            var st = { state: "previewed", preview: { destination: "5BBB", amountXmr: "0.25", feeXmr: "0.0001", totalXmr: "0.2501" } }
            if (recordedRequester !== "") st.requester = recordedRequester
            sendStatusJson = JSON.stringify(st)
            return ""
        }
        function addressValid(a) { return true }
        function formatXmr(a) { return a }
        // What the backend holds of the intents intents_module delivered to it.
        property string unlockWallet: ""
        property string unlockRequest: ""
        property string unlockRequester: ""
        property string sendFillJson: ""
        property string reviewJson: ""
        signal unlockRequested(string wallet, string request)
        signal unlockExpired(string request)
        signal accountsManageRequested()
        signal reviewRequested()
        // Answers the request named, as the backend does; one it no longer holds stays as it is.
        function dismissUnlock(request) {
            note("dismissUnlock", [request])
            if (request === unlockRequest) { unlockWallet = ""; unlockRequest = "" }
        }
        function takeSendFill() { note("takeSendFill", []); sendFillJson = "" }
        // A request to share (monero.wallet.receive_address, monero.wallet.tx_key), as the backend holds
        // it. Sharing answers it, and it goes, unless `shareReply` says why not.
        property string shareJson: ""
        signal shareRequested(string request)
        signal shareExpired(string request)
        property string shareReply: ""
        function shareAddress(request, index) {
            note("shareAddress", [request, index])
            if (shareReply === "") shareJson = ""
            return shareReply
        }
        function shareTxKey(request, password) {
            note("shareTxKey", [request, password])
            if (shareReply === "") shareJson = ""
            return shareReply
        }
        function dismissShare(request) {
            note("dismissShare", [request])
            if (request === JSON.parse(shareJson || "{}").request) shareJson = ""
        }
        // A module's request to use a wallet (monero.wallet.automate), as the backend holds it. Approving
        // answers it and it goes, unless `automateReply` says why not; declining, or a prompt closing with
        // the wallet not open, answers it too.
        property string automateJson: ""
        property string automateReply: ""
        signal automateRequested(string request)
        signal automateExpired(string request)
        function approveAutomate(request, wallet, module, scope, network, held, heldEnd, end, newEnd) {
            note("approveAutomate", [request, wallet, module, scope, network, held, heldEnd, end, newEnd])
            if (automateReply === "") automateJson = ""
            return automateReply
        }
        function declineAutomate(request) {
            note("declineAutomate", [request])
            if (request === JSON.parse(automateJson || "{}").request) automateJson = ""
        }
        function dismissAutomateOpen(request) {
            note("dismissAutomateOpen", [request])
            var held = JSON.parse(automateJson || "{}"), st = JSON.parse(statusJson || "{}")
            var opened = (st.state === "ready" || st.state === "syncing") && st.wallet === held.wallet
            if (request === held.request && !opened) automateJson = ""
        }
        // Automation grants, as automation_status() lists them; granting and revoking answer
        // `automationReply` ("" done).
        property string automationJson: ""
        property string automationReply: ""
        function grantAutomation(module, scope, end, shownEnd) { note("grantAutomation", [module, scope, end, shownEnd]); return automationReply }
        function revokeAutomation(wallet, module) { note("revokeAutomation", [wallet, module]); return automationReply }
        // The backend's asks to other apps, as the tests answer them.
        property string nodeAskJson: "{}"
        property string torAskJson: "{}"
        function askNodeConfigure(n) { note("askNodeConfigure", [n]) }
        function askTorManage() { note("askTorManage", []) }
        function settle(prop, n, state, error) {
            var o = { n: n, state: state }
            if (error) o.error = error
            fake[prop] = JSON.stringify(o)
        }
        function count(name) { return calls.filter(function (c) { return c[0] === name }).length }
    }

    property var bad: []
    function expect(name, got, want) {
        if (JSON.stringify(got) !== JSON.stringify(want)) bad.push(name + ": got " + JSON.stringify(got) + ", want " + JSON.stringify(want))
    }
    // Finds an object by objectName through items, popups and loaders.
    function find(obj, name, depth) {
        if (!obj || (depth || 0) > 80) return null
        if (obj.objectName === name) return obj
        var kids = []
        if (obj.data) for (var i = 0; i < obj.data.length; i++) kids.push(obj.data[i])
        // A dialog's footer buttons live in its action lists.
        ;[obj.leftActions, obj.rightActions].forEach(function (l) { if (l) for (var a = 0; a < l.length; a++) kids.push(l[a]) })
        if (obj.contentItem && kids.indexOf(obj.contentItem) < 0) kids.push(obj.contentItem)
        if (obj.item && kids.indexOf(obj.item) < 0) kids.push(obj.item)
        for (var k = 0; k < kids.length; k++) {
            var r = find(kids[k], name, (depth || 0) + 1)
            if (r) return r
        }
        return null
    }
    function prop(name, p) {
        var o = find(view.item, name, 0)
        return o ? o[p] : "<no " + name + ">"
    }
    function shown(name) { return prop(name, "visible") }
    function findAll(obj, pred, out, depth) {
        out = out || []
        if (!obj || (depth || 0) > 80) return out
        if (pred(obj) && out.indexOf(obj) < 0) out.push(obj)
        var kids = []
        if (obj.data) for (var i = 0; i < obj.data.length; i++) kids.push(obj.data[i])
        // A dialog's footer buttons live in its action lists.
        ;[obj.leftActions, obj.rightActions].forEach(function (l) { if (l) for (var a = 0; a < l.length; a++) kids.push(l[a]) })
        if (obj.contentItem && kids.indexOf(obj.contentItem) < 0) kids.push(obj.contentItem)
        for (var k = 0; k < kids.length; k++) findAll(kids[k], pred, out, (depth || 0) + 1)
        return out
    }
    function click(name) { find(view.item, name, 0).clicked() }
    function setText(name, t) { find(view.item, name, 0).text = t }
    function saved() { return (fake.last("saveNodeConfig") || [])[1] || {} }
    // Visible items in this order, top to bottom.
    function inOrder(names) {
        var ys = names.map(function (n) { var o = find(view.item, n, 0); return o && o.visible ? Math.round(o.mapToItem(null, 0, 0).y) : -1 })
        return ys.every(function (y, i) { return y >= 0 && (i === 0 || y > ys[i - 1]) }) ? "in order" : JSON.stringify(ys)
    }
    function checks(prefix) { return ["identifying", "all", "none"].map(function (m) { return prop(prefix + m, "checked") }) }
    function tor(o) { fake.torUseJson = JSON.stringify(o) }
    // A send another app asked to fill in, as the backend holds it once it took it.
    function fill(address, amount, by, network) {
        fake.sendFillJson = JSON.stringify({ address: address, amount: amount, by: by || "muster_backend", at: Date.now(),
                                             network: network || "stagenet" })
    }
    function walletOpen(extra) {
        var o = { state: "ready", wallet: "w", network: "stagenet", route: "direct", torUse: "none", connected: true }
        for (var k in (extra || {})) o[k] = extra[k]
        fake.statusJson = JSON.stringify(o)
    }
    function sendState(st, extra) {
        var o = JSON.parse(fake.sendStatusJson || "{}")
        o.state = st
        for (var k in (extra || {})) o[k] = extra[k]
        fake.sendStatusJson = JSON.stringify(o)
    }
    readonly property string payTo: "5" + "A".repeat(94)
    property string walletsBefore: "[]"
    function shareAsk(o) {
        var r = { request: "r1", kind: "address", requester: "zxmr_backend", wallet: "", label: "", fresh: false, txid: "" }
        for (var k in o) r[k] = o[k]
        fake.shareJson = JSON.stringify(r)
        fake.shareRequested(r.request)
    }

    // What the backend says of a grant's end (access_end.h decides it; the view only lays it out).
    readonly property var ends: ({
        none: { state: "none", text: "no end date", date: "" },
        later: { state: "later", text: "until 20 Mar 2027", date: "20 Mar 2027" },
        soon: { state: "soon", text: "ends in 9 days", date: "29 Dec 2026" },
        urgent: { state: "urgent", text: "ends in 2 days", date: "22 Dec 2026" },
        ended: { state: "ended", text: "ended on 17 Dec 2026", date: "17 Dec 2026" } })
    readonly property var newEnd: ({ date: "20 Mar 2027", text: "until 20 Mar 2027" })
    // A grant as automation_status() lists it, with the label the app puts on its end.
    function grant(o) {
        var g = { wallet: "w", module: "zxmr_module", scope: "duties", grantedAt: 1765500000, hot: true, open: true }
        for (var k in o) g[k] = o[k]
        g.end = ends[g.endState || "none"]
        if (g.endState && g.endState !== "none") g.expiresAt = 1800000000
        delete g.endState
        return g
    }
    // automation_status() as the app publishes it: grants in force, grants that ended, and one line a wallet.
    function auto(grants, ended) {
        var expired = (ended || []).map(function (e) { var g = grant(e); g.hot = false; g.end = ends.ended; g.expiresAt = 1797000000; return g })
        var rank = { none: 0, later: 1, soon: 2, urgent: 3 }, by = {}, summaries = {}
        grants.forEach(function (g) {
            var b = by[g.wallet] || (by[g.wallet] = { first: g, n: 0 })
            b.n += 1
            if (rank[g.end.state] > rank[b.first.end.state]) b.first = g
        })
        for (var w in by) summaries[w] = { line: by[w].first.module + (by[w].n > 1 ? " and " + (by[w].n - 1) + " more" : "") + " may use it · " + by[w].first.end.text,
                                           state: by[w].first.end.state, module: by[w].first.module }
        expired.forEach(function (g) {
            if (!summaries[g.wallet]) summaries[g.wallet] = { line: g.module + "'s access ended on " + g.end.date, state: "ended", module: g.module }
        })
        return JSON.stringify({ supported: true, grants: grants, expired: expired, dropped: [], newEnd: newEnd, summaries: summaries })
    }
    // A module's request to use a wallet, as the backend holds it once it took it.
    function automateAsk(o) {
        var r = { request: "m1", requester: "zxmr_backend", wallet: "w", module: "zxmr_module", scope: "duties", purpose: "", held: "", newEnd: newEnd }
        for (var k in o) r[k] = o[k]
        fake.automateJson = JSON.stringify(r)
        fake.automateRequested(r.request)
    }
    // The boxes (notices) showing in a sheet, by name.
    function notices(name) {
        var d = find(view.item, name, 0)
        return findAll(d.contentItem, function (o) { return /^LogosNotice(_QMLTYPE|\()/.test(String(o)) && o.visible })
            .map(function (o) { return o.objectName })
    }
    // Every control for input in a sheet, by what it is.
    function controls(name) {
        var d = find(view.item, name, 0)
        return findAll(d.contentItem, function (o) { return /^(LogosTextField|LogosCheckbox|LogosRadioButton|LogosTextArea|LogosSwitch|LogosComboBox)(_QMLTYPE|\()/.test(String(o)) }).length
    }

    // What the sheets and notices say revoking cannot undo.
    readonly property string limits: "Revoking stops it from then on, but it may keep this wallet's view key, so it still sees what the wallet receives, and it keeps anything it already signed or sent."
    readonly property string onion: "http://abcdefghijklmnopqrstuvwxyz234567abcdefghijklmnopqrstuv.onion:18081"
    readonly property var steps: [
        function (v) {
            tor({ torUse: "identifying", torUseChosen: false, existing: false })
        },
        function (v) {
            expect("a fresh install: the Wallets screen asks one thing", shown("walletsPage") + " " + shown("quickSetup"), "true true")
            expect("...naming the network", prop("quickSetupTitle", "text"), "Connect to stagenet")
            expect("...recommended in one tap, or customise", [shown("quickSetupRecommended"), prop("quickSetupRecommended", "text"),
                   shown("quickSetupCustomise")], [true, "Use recommended", true])
            expect("...nothing else to press yet", shown("addWalletButton"), false)
            expect("...no first-run screen", shown("torUsePage"), "<no torUsePage>")
            expect("the network, picked in the Network sheet", prop("networkPicker", "displayText") + " " + prop("networkPicker", "enabled"), "stagenet true")
            expect("...the chip says network and state", prop("networkChip", "text"), "stagenet · Not set up")
            expect("...not on the Wallets screen", shown("networkBox"), "<no networkBox>")
            expect("create and restore wait for it", ["newWalletButton", "restoreSeedOpen", "restoreKeysOpen"].map(function (n) { return prop(n, "enabled") }),
                   [false, false, false])
            click("quickSetupCustomise")
        },
        function (v) {
            expect("Customise opens the Network sheet", shown("nodeSheet") + " " + prop("nodeSheet", "title"), "true Network")
            expect("...saying it isn't saved", shown("nodeSetupSheetNotice") + " " + prop("nodeSetupSheetNotice", "title"), "true Not saved for stagenet yet")
            expect("...for this network", prop("nodeNetworkLine", "text"), "For stagenet. Each network has its own setting.")
            expect("...in the shared words", prop("torUseIntro", "text"), v.torUseIntro)
            expect("public sources picked for you, preselected", prop("sourcePublic", "checked") + " " + prop("publicPicked", "checked"), "true true")
            expect("three options", ["identifying", "all", "none"].map(function (m) { return prop("torUse_" + m, "text") }),
                   ["Only what identifies you", "Everything", "Nothing"])
            expect("...each with what happens, pros and cons", ["identifying", "all", "none"].every(function (m) {
                return shown("torUse_info_" + m) === true && ["happens_", "pros_", "cons_"].every(function (k) {
                    return find(view.item, "torUse_" + k + m, 0) !== null && shown("torUse_" + k + m) === false }) }), true)
            var idInfo = find(view.item, "torUse_info_identifying", 0)
            idInfo.clicked()
            expect("its i opens them", [idInfo.opened, idInfo.title, shown("torUse_cons_identifying")], [true, "Only what identifies you", true])
            idInfo.close()
            expect("...in the plan's words", prop("torUse_cons_identifying", "text").indexOf("You can send only once the wallet has moved to Tor.") > 0, true)
            expect("fresh: identifying checked", checks("torUse_"), [true, false, false])
            expect("...and Recommended", shown("torUse_recommended_identifying"), true)
            expect("the button saves", prop("saveNodeButton", "text"), "Save")
            scene.holdWatch = true
            click("saveNodeButton")
        },
        function (v) {
            expect("while Save stores the mode, the sheet stays open", [shown("nodeSheet"), prop("nodeSheet", "closePolicy")], [true, Popup.NoAutoClose])
            scene.releaseWatch()
        },
        function (v) {
            expect("Save stores the checked mode", fake.last("setTorUse"), ["setTorUse", "identifying"])
            expect("...then the node on screen", saved(), { mode: "remote", source: "default", proxy: "" })
            expect("...and closes the sheet; the question goes", shown("nodeSheet") + " " + shown("quickSetup"), "false false")
            expect("create is offered, through Add wallet", prop("newWalletButton", "enabled") + " " + shown("addWalletButton"), "true true")
            v.torUseAnswered = false
            tor({ torUse: "all", torUseChosen: false, existing: true })
        },
        function (v) {
            expect("existing: the question once more", shown("quickSetup"), true)
            expect("...recommending Everything, never weaker than stored", [v.recommendedTorUse, prop("quickSetupText", "text").indexOf("keep using Tor for everything") >= 0], ["all", true])
            click("networkChip")
        },
        function (v) {
            expect("...its routing checked", checks("torUse_"), [false, true, false])
            fake.torUseReply = "Close your open accounts to change this."
            click("saveNodeButton")
        },
        function (v) {
            expect("Save unchanged keeps all-Tor", fake.last("setTorUse"), ["setTorUse", "all"])
            expect("a refusal shows in the sheet", prop("nodeSetupNote", "text"), "Close your open accounts to change this.")
            expect("...which stays open", shown("nodeSheet"), true)
        },
        function (v) {
            // In view where Save was pressed: the body, taller than the sheet, scrolled to the note.
            var sheet = find(view.item, "nodeSheet", 0), note = find(view.item, "nodeSetupNote", 0)
            var scroller = sheet.scrollViewItem, at = note.mapToItem(scroller, 0, 0).y
            expect("...in view above Save, the body scrolled to it", [scroller.contentHeight > scroller.height + 1,
                   at >= 0 && at + note.height <= scroller.height + 1], [true, true])
            fake.torUseReply = ""
            click("torUse_none")
        },
        function (v) {
            expect("picking an option saves it", fake.last("setTorUse"), ["setTorUse", "none"])
            expect("...so the button is Done", [prop("saveNodeButton", "text"), v.nodeSetupNeeded], ["Done", false])
            v.closeSheets()
            v.torUseAnswered = false
        },
        function (v) {
            expect("...and the question never shows again", shown("quickSetup"), false)
            v.torUseAnswered = true
            fake.networksJson = JSON.stringify({ networks: ["mainnet", "stagenet"], active: "mainnet" })
            tor({ torUse: "identifying", torUseChosen: false, network: "mainnet" })
        },
        function (v) {
            expect("another network asks for itself", shown("quickSetup") + " " + prop("quickSetupTitle", "text"), "true Connect to mainnet")
            expect("...the header shows it", prop("networkPicker", "displayText"), "mainnet")
            fake.networksJson = JSON.stringify({ networks: ["mainnet", "stagenet"], active: "stagenet" })
            tor({ torUse: "none", torUseChosen: true, network: "stagenet" })
        },
        function (v) {
            expect("back on stagenet: chosen there", shown("quickSetup") + " " + prop("networkPicker", "displayText"), "false stagenet")
            fake.torUseJson = ""
        },
        function (v) {
            expect("an older backend: no question", shown("quickSetup") + " " + shown("walletsPage"), "false true")
            expect("the title's line says what the app is", prop("walletSubtitle", "text"), "Private payments: hold, send and receive Monero.")
            expect("...no wallet pill with nothing open", shown("walletPill"), false)
            expect("...and no choice in the node sheet", v.torUse, "")
            tor({ torUse: "identifying", torUseChosen: false })
            fake.statusJson = JSON.stringify({ state: "opening" })
        },
        function (v) {
            expect("opening: no notice", v.nodeSetupNeeded, false)
            fake.statusJson = JSON.stringify({ state: "no_wallet" })
            tor({ torUse: "identifying", torUseChosen: false, existing: false })
        },
        function (v) {
            click("quickSetupCustomise")
        },
        function (v) {
            click("sourceOwn")
        },
        function (v) {
            expect("your own node: its one note, behind its i", shown("ownNodeInfo") && !shown("ownNodeNote")
                   && prop("ownNodeNote", "text").indexOf("<b>Costs:</b>") > 0, true)
            expect("...with no node in Logos, at an address", prop("ownInLogos", "enabled") + " " + prop("ownAtAddress", "checked"), "false true")
            expect("...public sources folded away", shown("publicSourcesOption") + " " + shown("torUseSettings"), "false false")
            expect("...Save waits for an address", prop("saveNodeButton", "enabled"), false)
            find(view.item, "ownAddressField", 0).text = "http://192.168.1.20:18081"
        },
        function (v) {
            click("saveNodeButton")
        },
        function (v) {
            expect("your own node still stores the checked mode", fake.last("setTorUse"), ["setTorUse", "identifying"])
            expect("...and the node at that address", saved().own + " " + saved().url, "true http://192.168.1.20:18081")
            expect("...then the sheet closes", shown("nodeSheet"), false)
            expect("an older node module: no Sending payments", shown("localSendsPane"), false)
            v.closeSheets()
            tor({ torUse: "identifying", torUseChosen: true })
            fake.nodeConfigJson = JSON.stringify({ url: "http://192.168.1.20:18081", own: true, mode: "remote", network: "stagenet" })
            fake.nodeHealthJson = JSON.stringify({ reachable: true, height: 10, route: "direct", mode: "remote",
                sends: { localSends: "servers", localSendsChosen: false, localSendsRecommended: "servers",
                         sendNode: { url: "http://plowsof.onion:38089", operator: null } } })
            v.openSheet("node")
        },
        function (v) {
            expect("your node stored: Sending payments under it, a public node over Tor, recommended",
                   [shown("localSendsPane"), prop("localSends_servers", "checked"), shown("localSendsRecommended_servers"), shown("localSendsRecommended_node")],
                   [true, true, true, false])
            expect("...through the network's onion node", prop("localSendsServersLine", "text"), "Through a public node, at its onion address.")
            expect("...the note names both routes", prop("ownNodeNote", "text").indexOf("as Sending payments says") > 0, true)
            expect("...your node's note: its own IP", prop("localSendsNote_node", "text").indexOf("from its own IP address") > 0, true)
            click("localSends_node")
        },
        function (v) {
            expect("your node, stored at once", [fake.last("setLocalSends"), prop("localSends_node", "checked"), shown("localSendsServersLine")],
                   [["setLocalSends", "node"], true, false])
            fake.sendsReply = "Close your open accounts to change this."
            click("localSends_servers")
        },
        function (v) {
            expect("a refusal shows under the choice", [prop("localSendsNote", "text"), prop("localSends_node", "checked")],
                   ["Close your open accounts to change this.", true])
            fake.sendsReply = ""
            fake.localNodeJson = JSON.stringify({ available: true, rpcUrl: "http://127.0.0.1:38081" })
            click("ownInLogos")
        },
        function (v) {
            expect("another node in the form: no Sending payments until it is saved", [prop("ownInLogos", "checked"), shown("localSendsPane")], [true, false])
            fake.localNodeJson = "{}"
            v.closeSheets()
            fake.nodeConfigJson = JSON.stringify({ url: "https://node2.monerodevs.org:38089", onionUrl: "http://plowsof.onion:38089",
                                                   trusted: false, mode: "remote", source: "default", network: "stagenet" })
            fake.nodeHealthJson = JSON.stringify({ reachable: false, mode: "remote", tor: { state: "connecting", progress: 40, answered: true } })
            v.openSheet("node")
        },
        function (v) {
            expect("a failed dial with no Tor reason is Unreachable", v.chipState(), "Unreachable")
            fake.nodeHealthJson = JSON.stringify({ reachable: false, mode: "remote", route: "proxied", error: "waiting for Tor (bootstrapping, 40%)" })
        },
        function (v) {
            expect("Tor still starting: connecting, not unreachable", [v.chipState(), v.plainNodeLine()],
                   ["Connecting over Tor 40%", "Starting Tor to reach the node (40%)."])
            fake.nodeHealthJson = JSON.stringify({ reachable: false, mode: "remote", route: "proxied", error: "waiting for Tor (connecting, 0%)" })
        },
        function (v) {
            expect("...no 0% while Tor has nothing to report", v.chipState(), "Connecting over Tor…")
            fake.statusJson = JSON.stringify({ state: "syncing", wallet: "w", network: "stagenet", route: "catch_up", connected: false,
                                               synchronized: true, waitingForTor: true })
        },
        function (v) {
            expect("caught up directly, switching to Tor: moving, not disconnected", v.chipState(), "Moving to Tor…")
            fake.statusJson = JSON.stringify({ state: "ready", wallet: "w", network: "stagenet", route: "tor", connected: false, synchronized: true })
        },
        function (v) {
            expect("...reconnecting over Tor: connecting, coloured like a wait, not a failure", [v.chipState(), String(v.chipColor()) === String(v.chipColorFor("Waiting for Tor"))],
                   ["Connecting over Tor…", true])
            v.connectGrace = false
        },
        function (v) {
            expect("...still gone after the grace period: Not connected", v.chipState(), "Not connected")
            fake.statusJson = JSON.stringify({ state: "ready", wallet: "w", network: "stagenet", route: "tor", connected: true, synchronized: true })
        },
        function (v) {
            expect("...and back: Over Tor", v.chipState(), "Over Tor")
            fake.statusJson = JSON.stringify({ state: "no_wallet" })
            v.openSheet("node")   // opening a wallet above closed it
            fake.nodeHealthJson = JSON.stringify({ reachable: false, mode: "remote", tor: { state: "connecting", progress: 40, answered: true } })
            fake.nodeHealthJson = JSON.stringify({ reachable: false, mode: "remote", tor: { state: "connecting", progress: 40, answered: true } })
        },
        function (v) {
            expect("a seeded record: public sources, picked for you", prop("sourcePublic", "checked") + " " + prop("publicPicked", "checked"), "true true")
            expect("...your own node folded", shown("ownNodeOption") + " " + shown("publicChosenPane"), "false false")
            expect("...Use Tor for under it", shown("torUseSettings") + " " + JSON.stringify(checks("torUse_")), "true [true,false,false]")
            expect("...enabled with no account open", ["identifying", "all", "none"].map(function (m) { return prop("torUse_" + m, "enabled") }), [true, true, true])
            expect("...for this network", prop("nodeNetworkLine", "text"), "For stagenet. Each network has its own setting.")
            expect("...and what every mode shares", shown("torUseEveryMode"), true)
            expect("...no lock line", shown("torUseLocked"), false)
            expect("the sheet reads top to bottom", inOrder(["sourceOwn", "sourcePublic", "publicPicked", "publicChosen", "torUse_all",
                                                              "torUse_identifying", "torUse_none", "publicBuiltInTor"]), "in order")
            expect("Which Tor under Use Tor for, with the Tor chip", shown("publicBuiltInTor") + " " + prop("publicBuiltInTor", "checked")
                   + " " + prop("publicTorChip", "text") + " " + shown("publicManageTor"), "true true Connecting to Tor… 40% true")
            var notes = findAll(find(view.item, "nodeSheet", 0), function (o) { return typeof o.text === "string" && o.text.indexOf("Benefits:") >= 0 })
            expect("one description of your own node", notes.length, 1)
            find(view.item, "publicManageTor", 0).activated("")
            expect("Manage Tor asks tor.manage, through the backend", fake.count("askTorManage"), 1)
            fake.settle("torAskJson", 1, "waiting")
            expect("...nothing said while it waits", prop("publicTorNote", "text"), "")
            fake.settle("torAskJson", 1, "error", "unavailable")
            expect("...and says when the app is missing", prop("publicTorNote", "text"), "The Tor app is not installed.")
            fake.settle("torAskJson", 2, "unknown")
            expect("...or that it may still open when the ask got no answer", prop("publicTorNote", "text"),
                   "The request got no answer: the Tor app may still open. If it doesn't, try again.")
            expect("picked for you, it stores the module's own node", v.nodeDraft(), { mode: "remote", source: "default", proxy: "" })
            expect("...the button is Done", prop("saveNodeButton", "text") + " " + prop("saveNodeButton", "enabled"), "Done true")
            click("saveNodeButton")
        },
        function (v) {
            expect("Done, nothing changed: no save, and the sheet closes", [saved().url, shown("nodeSheet")], ["http://192.168.1.20:18081", false])
            v.openSheet("node")
        },
        function (v) {
            expect("the sheet opened again starts with no Tor note", prop("publicTorNote", "text"), "")
            click("torUse_none")
        },
        function (v) {
            expect("Nothing: no Which Tor", fake.last("setTorUse") + " " + shown("publicBuiltInTor"), "setTorUse,none false")
            click("sourceOwn")
        },
        function (v) {
            expect("your own node: its branch only", shown("ownNodeOption") + " " + shown("publicSourcesOption") + " " + shown("torUseSettings"), "true false false")
            expect("...one note with benefits and costs", prop("ownNodeNote", "text").indexOf("<b>Benefits:</b>") === 0 && prop("ownNodeNote", "text").indexOf("<b>Costs:</b>") > 0, true)
            expect("...no node in Logos to pick", prop("ownInLogos", "enabled") + " " + prop("ownAtAddress", "checked"), "false true")
            expect("...the way to get one", shown("localNodePane") + " " + prop("localNodeState", "text"),
                   "true The Monero Node app isn't running a node for stagenet on this computer.")
            expect("...where the node's own Tor is set", prop("ownNodePeers", "text").indexOf("Monero Node app") > 0, true)
            click("manageLocalNodeButton")
            expect("Open Monero Node asks monero.node.configure for the network shown", fake.last("askNodeConfigure"), ["askNodeConfigure", "stagenet"])
            fake.settle("nodeAskJson", 1, "cancelled", "cancelled")
            expect("...nothing said when the person cancelled", shown("nodeIntentNote"), false)
            fake.settle("nodeAskJson", 2, "refused", "failed")
            expect("...says when intents_module refused it", shown("nodeIntentNote") && prop("nodeIntentNote", "text"), "That request did not go through (failed).")
            fake.settle("nodeAskJson", 3, "error", "unavailable")
            expect("...and when the app is missing", shown("nodeIntentNote") && prop("nodeIntentNote", "text"), "The Monero node app is not installed.")
            fake.settle("nodeAskJson", 4, "unknown")
            expect("...and when the ask got no answer, that the app may still open", shown("nodeIntentNote") && prop("nodeIntentNote", "text"),
                   "The request got no answer: the Monero node app may still open. If it doesn't, try again.")
            fake.settle("nodeAskJson", 5, "ok")
            expect("...and nothing once it went through", shown("nodeIntentNote"), false)
            expect("no address yet: no route, no Tor", shown("ownRouteLine") + " " + shown("ownTorSwitch") + " " + shown("ownBuiltInTor"), "false false false")
            expect("...and nothing to save", prop("saveNodeButton", "enabled"), false)
            setText("ownAddressField", "http://192.168.1.4:18081")
        },
        function (v) {
            expect("on your network: direct, said once", prop("ownRouteLine", "text") + " " + shown("ownTorSwitch") + " " + shown("ownBuiltInTor"),
                   "Reached directly. Tor can't reach your network. false false")
            expect("...not trusted off loopback", shown("nodeTrustedBox"), false)
            setText("ownAddressField", "http://127.0.0.1:18081")
        },
        function (v) {
            expect("loopback: Trusted is offered", shown("nodeTrustedBox"), true)
            setText("ownAddressField", scene.onion)
        },
        function (v) {
            expect("an onion: always Tor, and which", prop("ownRouteLine", "text") + " " + shown("ownTorSwitch") + " " + shown("ownBuiltInTor"),
                   "Always reached through Tor. false true")
            setText("ownAddressField", "https://my.node.example:18081")
        },
        function (v) {
            expect("the internet: the switch, on", shown("ownTorSwitch") + " " + prop("ownTorSwitch", "checked") + " " + shown("ownRouteLine"), "true true false")
            expect("...what off means", prop("ownTorSwitchNote", "text"), "Otherwise its network sees this computer reaching your node.")
            expect("...Which Tor while on", shown("ownBuiltInTor"), true)
            click("ownTorSwitch")
        },
        function (v) {
            expect("off: no Which Tor", prop("ownTorSwitch", "checked") + " " + shown("ownBuiltInTor"), "false false")
            var c = v.nodeDraft()
            expect("Done stores your node direct", [c.mode, c.own, c.url, c.reachThroughTor, c.onionUrl, c.proxy, c.trusted, "password" in c],
                   ["remote", true, "https://my.node.example:18081", false, "", "", false, false])
            click("ownTorSwitch")
            click("ownOwnTor")
        },
        function (v) {
            expect("your own Tor needs its address", shown("ownProxyField") + " " + prop("saveNodeButton", "enabled"), "true false")
            setText("ownProxyField", "socks5://127.0.0.1:9050")
        },
        function (v) {
            var c = v.nodeDraft()
            expect("...or over your own Tor", [c.reachThroughTor, c.proxy], [true, "socks5://127.0.0.1:9050"])
            fake.localNodeJson = JSON.stringify({ available: true, rpcUrl: "http://127.0.0.1:38081", status: { state: "running" } })
        },
        function (v) {
            expect("a node in Logos can be picked", prop("ownInLogos", "enabled"), true)
            click("ownInLogos")
        },
        function (v) {
            expect("In Logos: its state, no address, no Tor", shown("localNodePane") + " " + prop("localNodeState", "text") + " "
                   + prop("localNodeAddress", "text") + " " + shown("ownAddressPane") + " " + shown("ownProxyField"),
                   "true Node on this device: running Address: http://127.0.0.1:38081 false false")
            v.ndProxyText = ""
            expect("a hidden, empty own Tor does not gate Save", prop("saveNodeButton", "enabled"), true)
            click("saveNodeButton")
            var c = saved()
            expect("Save, In Logos: the stored remote half, not the hidden edits",
                   [c.mode, c.url, c.onionUrl, c.source, c.proxy, c.own, "password" in c],
                   ["local", "https://node2.monerodevs.org:38089", "http://plowsof.onion:38089", "default", "", false, false])
            expect("...then the sheet closes", shown("nodeSheet"), false)
            fake.nodeConfigJson = JSON.stringify({ url: "https://my.node.example:18081", own: true, reachThroughTor: false, mode: "remote",
                                                   source: "external", network: "stagenet", username: "u", hasPassword: true })
            v.openSheet("node")
        },
        function (v) {
            expect("a stored own node opens as stored", [prop("sourceOwn", "checked"), prop("ownAtAddress", "checked"), prop("ownAddressField", "text"),
                   prop("ownTorSwitch", "checked"), prop("nodeUserField", "text")], [true, true, "https://my.node.example:18081", false, "u"])
            click("sourcePublic")
        },
        function (v) {
            expect("switching to public offers the picked node", prop("publicPicked", "checked") + " " + shown("torUseSettings"), "true true")
            click("publicChosen")
            setText("nodeHostField", "https://node.example:18089")
            setText("nodeOnionField", "http://x.onion:18089")
        },
        function (v) {
            click("saveNodeButton")
            var c = saved()
            expect("Save, a node you choose: no login from another node", [c.mode, c.url, c.onionUrl, c.username, c.password, c.own, c.source],
                   ["remote", "https://node.example:18089", "http://x.onion:18089", "", "", undefined, undefined])
            fake.nodeConfigJson = JSON.stringify({ url: "https://chosen.example:18089", username: "u", hasPassword: true, mode: "remote",
                                                   source: "external", network: "stagenet" })
            v.openSheet("node")
        },
        function (v) {
            expect("a stored chosen node opens as stored", prop("publicChosen", "checked") + " " + prop("nodeHostField", "text"), "true https://chosen.example:18089")
            var c = v.nodeDraft()
            expect("...its login stays with its address", [c.username, "password" in c], ["u", false])
            setText("nodeHostField", "http://10.0.0.2:18089")
        },
        function (v) {
            expect("a chosen address on your network says what it becomes", shown("chosenLanNote"), true)
            expect("...and a new address drops the login", [v.nodeDraft().username, v.nodeDraft().password], ["", ""])
            setText("nodeOnionField", "http://x.onion:18089")
        },
        function (v) {
            expect("...but not with an address over Tor", shown("chosenLanNote"), false)
            setText("nodeOnionField", "")
        },
        function (v) {
            expect("What this means, for a node you choose", shown("torUse_info_all") && prop("torUse_happens_all", "text").indexOf("your address over Tor") > 0, true)
            click("torUse_all")
        },
        function (v) {
            expect("picking stores it", fake.last("setTorUse"), ["setTorUse", "all"])
            expect("...and checks it", checks("torUse_"), [false, true, false])
            fake.busy = true
        },
        function (v) {
            expect("a job in flight locks the sheet", ["identifying", "all", "none"].map(function (m) { return prop("torUse_" + m, "enabled") })
                   .concat([prop("sourceOwn", "enabled"), prop("saveNodeButton", "enabled")]), [false, false, false, false, false])
            expect("...saying why", shown("torUseLocked") && prop("torUseLocked", "text"), "Close the wallet to change this.")
            fake.busy = false
            var kinds = {}
            ;["http://127.0.0.1:18081", "http://localhost:18081", "http://192.168.1.4:18089", "http://10.0.0.2:18089", "http://[::1]:18081",
              "http://node.lan:18089", "http://[fd00::4]:18081", "http://169.254.3.3:1", "https://node.monerodevs.org:18089", "http://8.8.8.8:18089",
              "http://abc.onion:18089", "http://[2001:db8::1]:1", "http://172.32.0.1:1", ""].forEach(function (u) { kinds[u] = v.addressKind(u) })
            expect("the node module's address classes", kinds, {
                "http://127.0.0.1:18081": "lan", "http://localhost:18081": "lan", "http://192.168.1.4:18089": "lan", "http://10.0.0.2:18089": "lan",
                "http://[::1]:18081": "lan", "http://node.lan:18089": "lan", "http://[fd00::4]:18081": "lan", "http://169.254.3.3:1": "lan",
                "https://node.monerodevs.org:18089": "internet", "http://8.8.8.8:18089": "internet", "http://abc.onion:18089": "onion",
                "http://[2001:db8::1]:1": "internet", "http://172.32.0.1:1": "internet", "": "" })
            expect("...by host", v.hostOf("http://user:pw@Node.Example:1/x"), "node.example")
            v.closeSheets()
            fake.nodeHealthJson = JSON.stringify({ reachable: true, height: 2000, route: "proxied", rttMs: 900, mode: "remote" })
        },
        function (v) {
            expect("a Tor route reads over Tor", v.nodeLine(), "Reachable · height 2000 · over Tor · 900ms")
            tor({ torUse: "identifying", torUseChosen: true })
            fake.statusJson = JSON.stringify({ state: "syncing", wallet: "w", network: "stagenet", route: "catch_up", onTor: false,
                                               waitingForTor: true, torUse: "identifying", connected: true })
        },
        function (v) {
            v.selectTab(1)
            find(view.item, "sendAddressField", 0).text = "5abc"
            find(view.item, "sendAmountField", 0).text = "1"
        },
        function (v) {
            expect("catching up says so", prop("torRouteLine", "text"), "Catching up directly. Sends wait until the wallet has moved to Tor.")
            expect("...and so does the chip, in words", prop("networkChip", "text"), "stagenet · Catching up 0%")
            expect("...sends wait", shown("sendWaitNote") + " " + prop("reviewButton", "enabled"), "true false")
            fake.statusJson = JSON.stringify({ state: "ready", wallet: "w", network: "stagenet", route: "waiting_for_tor", onTor: false,
                                               waitingForTor: true, torUse: "identifying", connected: false })
        },
        function (v) {
            expect("waiting for Tor says so", prop("torRouteLine", "text"), "Waiting for Tor. Nothing is fetched or sent until it is ready.")
            fake.statusJson = JSON.stringify({ state: "ready", wallet: "w", network: "stagenet", route: "tor", onTor: true,
                                               waitingForTor: false, torUse: "identifying", connected: true, synchronized: true })
        },
        function (v) {
            expect("on Tor: the chip says it, no extra line", [prop("networkChip", "text"), shown("torRouteLine")], ["stagenet · Over Tor", false])
            expect("...its detail names the Tor node", v.chipDetail().indexOf("over Tor · 900ms") > 0, true)
            expect("...the open wallet as a pill, not under the title", [prop("walletPillName", "text"), shown("walletPill"),
                   prop("walletSubtitle", "text")], ["w", true, "Private payments: hold, send and receive Monero."])
            expect("...sends open", shown("sendWaitNote") + " " + prop("reviewButton", "enabled"), "false true")
            expect("a node that isn't holding payments: no notice", shown("nodeHoldsSendsNotice"), false)
            fake.sendStatusJson = JSON.stringify({ state: "sent", txids: "ab12" })
            fake.nodeHealthJson = JSON.stringify({ reachable: true, height: 10, mode: "local",
                local: { state: "running", txProxy: "on", txProxyWaiting: true,
                         txProxyReason: "No Tor peer yet. Payments wait in the node until one connects." },
                sends: { localSends: "node", localSendsChosen: false, localSendsRecommended: "node",
                         sendNode: { url: "http://plowsof.onion:38089", operator: null } } })
        },
        function (v) {
            expect("your node holding payments: the notice, with the node's reason", [shown("nodeHoldsSendsNotice"),
                   prop("nodeHoldsSendsNotice", "message")], [true, "No Tor peer yet. Payments wait in the node until one connects. "
                   + "In Activity they show as pending, and they don't go out over the ordinary network."])
            expect("...a send says it waits", [prop("sendState", "text"), prop("sendSentLine", "text"), prop("sentTxid", "text")],
                   ["Waiting in your node", "Handed to your node, which holds it until it reaches Tor.", "Transaction ab12"])
            click("nodeHoldsSendsButton")
            fake.nodeHealthJson = JSON.stringify({ reachable: true, height: 10, mode: "local",
                local: { state: "running", txProxy: "on", txProxyWaiting: true }, sends: { localSends: "servers", sendNode: {} } })
        },
        function (v) {
            expect("...the button opens the Monero Node app", fake.last("askNodeConfigure"), ["askNodeConfigure", "stagenet"])
            expect("sends through a public node: no notice", shown("nodeHoldsSendsNotice"), false)
            fake.nodeHealthJson = JSON.stringify({ reachable: true, height: 10, mode: "local", local: { state: "running", txProxy: "on", txProxyWaiting: false } })
        },
        function (v) {
            expect("your node on Tor: no notice, and a send went out", [shown("nodeHoldsSendsNotice"), prop("sendState", "text"), prop("sendSentLine", "text")],
                   [false, "Sent", "It is on its way; it shows in Activity."])
            fake.sendStatusJson = "{}"
            fake.nodeHealthJson = JSON.stringify({ reachable: true, height: 2000, route: "proxied", rttMs: 900, mode: "remote" })
            fake.statusJson = JSON.stringify({ state: "ready", wallet: "w", network: "stagenet", route: "direct", torUse: "none", connected: true })
        },
        function (v) {
            expect("direct: no route line", shown("torRouteLine"), false)
            v.selectTab(4)
        },
        function (v) {
            expect("Settings shows the sheet's choice", [prop("settingsSourcePublic", "checked"), prop("settingsPublicChosen", "checked"),
                   prop("settingsPublicPicked", "checked"), prop("settingsSourceOwn", "checked")].join(" "), "true true false false")
            expect("...read-only", prop("settingsSourcePublic", "enabled") + " " + prop("settingsTorUse_identifying", "enabled"), "false false")
            expect("...and Use Tor for", shown("settingsTorUsePane") + " " + prop("settingsTorUse_identifying", "checked"), "true true")
            expect("...and Which Tor", shown("settingsBuiltInTor") + " " + prop("settingsBuiltInTor", "checked"), "true true")
            expect("...and where to change them", prop("settingsNodeLocked", "message").indexOf("These settings apply when a wallet opens") === 0, true)
            expect("an open wallet: no notice", v.nodeSetupNeeded, false)
            fake.nodeConfigJson = JSON.stringify({ url: "http://192.168.1.4:18081", own: true, mode: "remote", source: "external", network: "stagenet" })
        },
        function (v) {
            expect("your own node in Settings: no Use Tor for", [prop("settingsSourceOwn", "checked"), prop("settingsOwnAtAddress", "checked"),
                   shown("settingsTorUsePane"), shown("settingsBuiltInTor")].join(" "), "true true false false")
            expect("...reached directly", prop("settingsOwnRoute", "text"), "Reached directly. Tor can't reach your network.")
            fake.nodeConfigJson = JSON.stringify({ url: "https://node.example.com:18081", own: true, reachThroughTor: true, mode: "remote",
                                                   source: "external", network: "stagenet" })
        },
        function (v) {
            expect("your own node on the internet: its Tor switch and Which Tor", [shown("settingsOwnTorSwitch"), prop("settingsOwnTorSwitch", "checked"),
                   shown("settingsOwnBuiltInTor"), prop("settingsOwnBuiltInTor", "checked"), prop("settingsOwnBuiltInTor", "enabled")].join(" "),
                   "true true true true false")
        },
        function (v) {
            // A short window: the Node sheet scrolls, and its bar must leave the form's right edge clear.
            fake.statusJson = JSON.stringify({ state: "no_wallet" })
            scene.height = 560
        },
        function (v) {
            v.openSheet("node")
        },
        function (v) {
            var sheet = find(view.item, "nodeSheet", 0), form = find(view.item, "walletsNodePage", 0)
            var sv = sheet ? sheet.scrollViewItem : null
            expect("a short window: the Node sheet scrolls", sv ? sv.effectiveScrollBarWidth > 0 : "<no nodeSheet>", true)
            expect("...and its bar leaves the form clear",
                   sv && form ? Math.round(form.mapToItem(sv, form.width, 0).x) <= sv.width - sv.effectiveScrollBarWidth : "<none>", true)
            v.closeSheets()
            scene.height = 900
            tor({ torUse: "none", torUseChosen: false, existing: true })
            v.torUseAnswered = false
        },
        function (v) {
            expect("an install that connected directly: said, and Tor recommended", [shown("quickSetup"),
                   prop("quickSetupText", "text").indexOf("This wallet connected directly so far.") === 0, v.recommendedTorUse], [true, true, "identifying"])
            v.openSheet("node")
        },
        function (v) {
            expect("...the Network sheet says it too, with the way out", shown("upgradedDirectNotice"), true)
            expect("...Nothing stays checked until the person picks", checks("torUse_"), [false, false, true])
            click("upgradedUseRecommended")
        },
        function (v) {
            expect("one tap stores Only what identifies you", fake.last("setTorUse"), ["setTorUse", "identifying"])
            expect("...and closes the sheet", shown("nodeSheet") + " " + shown("quickSetup"), "false false")
            tor({ torUse: "identifying", torUseChosen: true })
            v.openSheet("node")
        },
        function (v) {
            click("torUse_all")
        },
        function (v) {
            expect("a stored click says it was saved", prop("torUseSavedLine", "text"), "Saved for stagenet. It applies when a wallet opens.")
            v.closeSheets()
            expect("amounts without trailing zeros", ["0.001000000000", "1.000000000000", "12", "", "0.000030500000"].map(v.trimXmr),
                   ["0.001", "1.0", "12", "", "0.0000305"])
            expect("another app's label: the app, then what it wrote", [v.appLabel("muster:req-cb21"), v.labelRest("muster:req-cb21"),
                   v.appLabel("Primary account"), v.appLabel("rent")], ["muster", "req-cb21", "", ""])
            fake.historyJson = JSON.stringify({ rows: [{ direction: "in", subaddrIndex: 1, txid: "a", amount: "1", amountXmr: "1.000000000000",
                                                         confirmations: 3, timestamp: 1 }] })
            fake.receiveJson = JSON.stringify({ address: "5main", subaddresses: [
                { index: 0, address: "5main", label: "Primary account" }, { index: 1, address: "7paid", label: "rent" },
                { index: 2, address: "7app", label: "muster:share" }, { index: 3, address: "7fresh", label: "" }] })
        },
        function (v) {
            expect("Receive leads with the newest address nobody paid or another app owns", v.freshSubaddress, 3)
            expect("...and knows the wallet's own addresses", [v.ownAddressIndex("5main"), v.ownAddressIndex(" 7fresh "), v.ownAddressIndex("8other")], [0, 3, -1])
            expect("the list: main address, then newest first", v.receiveRows.map(function (r) { return r.index }), [0, 3, 2, 1])
            expect("...titles in words", [v.addressTitle(v.receiveRows[0]), v.addressTitle(v.receiveRows[2]), v.addressTitle(v.receiveRows[1])],
                   ["Main address", "Muster · share", "Address 3"])
            fake.statusJson = JSON.stringify({ state: "ready", wallet: "w", network: "stagenet", route: "tor", connected: true, synchronized: true })
            v.selectTab(2)
            v.openSheet("addresses")
            v.createAddress("for Ann")
        },
        function (v) {
            expect("creating an address says it waits", [v.creatingAddress, shown("creatingAddressLine"), prop("createAddressButton", "text")],
                   [true, true, "Creating…"])
            var r = JSON.parse(fake.receiveJson); r.subaddresses.push({ index: 4, address: "7ann", label: "for Ann" }); fake.receiveJson = JSON.stringify(r)
        },
        function (v) {
            expect("...until it shows, at the top, marked new", [v.creatingAddress, v.justCreated, v.receiveRows[1].index], [false, 4, 4])
            v.saveLabel(2, "Shop")
        },
        function (v) {
            expect("saving a label says it waits", v.savingLabelIndex, 2)
            var r = JSON.parse(fake.receiveJson); r.subaddresses[2].label = "Shop"; fake.receiveJson = JSON.stringify(r)
        },
        function (v) {
            expect("...until the label is in", v.savingLabelIndex, -1)
            expect("Receive picks addresses from a dropdown; the list is in its own sheet", [shown("addressPicker"), shown("manageAddressesSheet")], [true, true])
            v.closeSheets()
            fake.statusJson = JSON.stringify({ state: "no_wallet" })
            setText("createLabelField", "left over")
            v.openSheet("create")
        },
        function (v) {
            expect("Create starts with an empty description", prop("createLabelField", "text"), "")
            v.closeSheets()
            fake.lastError = "open: something old"
            v.openWalletNamed("test")
        },
        // ---- a job whose result never arrives ----
        function (v) {
            v.sheetJobBudgetMs = 60
            setText("openPasswordField", "x")
            click("openButton")
        },
        function (v) {
            expect("a running job holds its sheet", [v.sheetJob, prop("openWalletSheet", "closePolicy")], ["open", Popup.NoAutoClose])
        },
        function (v) {},
        function (v) {},
        function (v) {
            expect("...until past its budget: then it can close, and says the outcome isn't known",
                   [v.sheetJob, prop("openWalletSheet", "closePolicy"), shown("openWalletSheet"), prop("openSheetError", "text")],
                   ["", Popup.CloseOnEscape | Popup.CloseOnPressOutside, true,
                    "The wallet backend did not answer, so this may have been done. Check before trying again."])
            fake.lastJobJson = JSON.stringify({ n: 1, jobId: "j-late", kind: "open", state: "done", error: "" })
        },
        function (v) {
            expect("...and a result after that still settles it", shown("openWalletSheet"), false)
            v.sheetJobBudgetMs = 120000
            v.openWalletNamed("test")
        },
        function (v) {
            setText("openPasswordField", "x")
            click("openButton")
        },
        function (v) {
            fake.lastJobJson = JSON.stringify({ n: 2, jobId: "b1", kind: "open", state: "failed", error: "invalid password" })
        },
        function (v) {
            expect("an open that fails says so on its sheet", prop("openSheetError", "text"), "Wrong password. Try again.")
            setText("openPasswordField", "y")
            click("openButton")
        },
        function (v) {
            expect("another open waits", v.sheetJob, "open")
            v.ready = false
        },
        function (v) {
            expect("the backend's connection changing ends the wait too", [v.sheetJob, prop("openSheetError", "text")],
                   ["", "The wallet backend did not answer, so this may have been done. Check before trying again."])
            v.ready = true
        },
        function (v) {
            // The backend's last settle comes back with its connection: the failed open before this one.
            expect("...and the settle from before this open, back with the connection, doesn't end it",
                   [shown("openWalletSheet"), prop("openSheetError", "text"), v.lateSheetJob],
                   [true, "The wallet backend did not answer, so this may have been done. Check before trying again.", "open"])
            fake.lastJobJson = JSON.stringify({ n: 3, jobId: "b1", kind: "open", state: "done", error: "" })
        },
        function (v) {
            expect("...while this open's own settle does, under a job id used before", shown("openWalletSheet"), false)
        },
        function (v) {
            fake.lastError = "open: something old"
            v.openWalletNamed("test")
        },
        function (v) {
            expect("a sheet hides the page's error line", shown("errorLine"), false)
            fake.lastError = ""
            find(view.item, "openPasswordField", 0).text = "nope"
            click("openButton")
        },
        function (v) {
            expect("Open waits in its sheet", [shown("openWalletSheet"), v.sheetJob, prop("openButton", "text")], [true, "open", "Opening…"])
            expect("...keeping what was typed, locked, so the field doesn't flash empty",
                   [prop("openPasswordField", "text"), prop("openPasswordField", "enabled")], ["nope", false])
            expect("...and Escape or a press outside doesn't close it while it opens", prop("openWalletSheet", "closePolicy"), Popup.NoAutoClose)
            fake.lastJobJson = JSON.stringify({ n: 4, kind: "open", state: "failed", error: "invalid password" })
        },
        function (v) {
            expect("...and shows the failure there, in words", [shown("openWalletSheet"), prop("openSheetError", "text"), v.sheetJob],
                   [true, "Wrong password. Try again.", ""])
            expect("...and the failed password is cleared to retype", [prop("openPasswordField", "text"), prop("openPasswordField", "enabled")], ["", true])
            expect("...and it closes as before", prop("openWalletSheet", "closePolicy"), Popup.CloseOnEscape | Popup.CloseOnPressOutside)
            click("openButton")
        },
        function (v) {
            fake.lastJobJson = JSON.stringify({ n: 5, kind: "open", state: "done", error: "" })
        },
        function (v) {
            expect("a job that succeeds closes its sheet", [shown("openWalletSheet"), v.sheetError], [false, ""])
            expect("friendly errors", [v.friendlyError("create: wallet already exists"), v.friendlyError("restore: invalid seed"), v.friendlyError("open: disk full")],
                   ["A wallet with this name already exists. Choose another name.", "That recovery phrase isn't valid. Check the 25 words.", "Disk full"])
            fake.statusJson = JSON.stringify({ state: "ready", wallet: "w", network: "stagenet", route: "tor", connected: true, synchronized: true })
            v.selectTab(4)
        },
        function (v) {
            expect("Settings: the wallet's actions open sheets, no password fields on the page",
                   [shown("changePasswordOpen"), shown("secretsOpen"), shown("oldPasswordField"), shown("revealPasswordField")], [true, true, false, false])
            click("secretsOpen")
        },
        function (v) {
            expect("the secrets sheet asks for the password", [shown("secretsSheet"), shown("revealPasswordField"), prop("revealSeedButton", "enabled")], [true, true, false])
            setText("revealPasswordField", "nope")
            click("revealSeedButton")
        },
        function (v) {
            expect("a wrong password says so in the sheet", [prop("secretsError", "text"), v.shownSecret], ["Wrong password. Try again.", ""])
            // A reply that comes after the sheet closed shows nothing, there or in the next sheet.
            fake.secret = "abandon ability able"
            scene.holdWatch = true
            setText("revealPasswordField", "right")
            click("revealSeedButton")
            find(v, "secretsSheet", 0).close()
            scene.releaseWatch()
        },
        function (v) {
            expect("a reveal answered after its sheet closed shows nothing", [v.shownSecret, shown("secretsSheet")], ["", false])
            click("secretsOpen")
        },
        function (v) {
            scene.holdWatch = true
            setText("revealPasswordField", "right")
            click("revealSeedButton")
            find(v, "secretsSheet", 0).close()
            find(v, "secretsSheet", 0).open()
        },
        function (v) {
            scene.releaseWatch()
            expect("...nor in the sheet opened again before it came", [v.shownSecret, shown("secretsSheet")], ["", true])
            scene.holdWatch = true
            setText("revealPasswordField", "right")
            click("revealSeedButton")
            walletOpen({ wallet: "another" })
            scene.releaseWatch()
        },
        function (v) {
            expect("...nor for another wallet", v.shownSecret, "")
            walletOpen()
        },
        function (v) {
            click("secretsOpen")
        },
        function (v) {
            setText("revealPasswordField", "right")
            click("revealSeedButton")
        },
        function (v) {
            expect("a reply in time shows", v.shownSecret, "abandon ability able")
            fake.secret = ""
            v.closeSheets()
            fake.statusJson = JSON.stringify({ state: "ready", wallet: "w", network: "stagenet", route: "tor", connected: true, synchronized: true })
            v.selectTab(4)
        },
        function (v) {
            click("changePasswordOpen")
        },
        function (v) {
            setText("oldPasswordField", "a"); setText("newPasswordField", "b"); setText("newPasswordRepeatField", "c")
        },
        function (v) {
            expect("change waits for matching new passwords", prop("changePasswordButton", "enabled"), false)
            setText("newPasswordRepeatField", "b")
        },
        function (v) {
            expect("...then it can change", prop("changePasswordButton", "enabled"), true)
            v.closeSheets()
            expect("no forgetWallet in the backend: no Forget offered", v.canForget, false)
            fake.statusJson = JSON.stringify({ state: "no_wallet" })
        },
        // ---- monero.wallet.send: the backend took it, the view fills the Send tab ----
        function (v) {
            setText("sendAddressField", ""); setText("sendAmountField", "")
            fill(payTo, "0.0005")
        },
        function (v) {
            expect("with no wallet open: held, and taken off the backend", [!!v.pendingSend, fake.sendFillJson], [true, ""])
            expect("...nothing filled yet", prop("sendAddressField", "text"), "")
            walletOpen()
        },
        function (v) {
            expect("a wallet opens: the held fill lands in Send", [v.page, prop("sendAddressField", "text"), prop("sendAmountField", "text")],
                   [1, payTo, "0.0005"])
            expect("...saying who filled it", [shown("sendFilledBy"), prop("sendFilledBy", "message").indexOf("Filled in by muster_backend.") === 0], [true, true])
            expect("...and nothing was sent", fake.last("prepareSend"), null)
            setText("sendAmountField", "0.0006")
        },
        function (v) {
            expect("typing over a filled field takes the attribution away", shown("sendFilledBy"), false)
            fill(payTo, "0.2")
        },
        function (v) {
            expect("with a wallet open: filled at once, typing replaced", [prop("sendAmountField", "text"), shown("sendFilledBy")], ["0.2", true])
            fake.statusJson = JSON.stringify({ state: "no_wallet", activeNetwork: "stagenet" })
        },
        function (v) {
            expect("the wallet closes: the fill goes with it", [prop("sendAddressField", "text"), prop("sendAmountField", "text"), v.filledBy],
                   ["", "", ""])
            fill(payTo, "0.3")
        },
        function (v) {
            v.pendingSend.at -= 11 * 60 * 1000
            walletOpen()
        },
        function (v) {
            expect("a held fill older than ten minutes is dropped", [v.pendingSend, prop("sendAmountField", "text"), shown("sendFilledBy")], [null, "", false])
            fake.statusJson = JSON.stringify({ state: "no_wallet", activeNetwork: "stagenet" })
        },
        function (v) {
            fill(payTo, "0.4")
        },
        function (v) {
            fake.networksJson = JSON.stringify({ networks: ["mainnet", "stagenet"], active: "mainnet" })
        },
        function (v) {
            expect("a network change drops a held fill", v.pendingSend, null)
            fake.networksJson = JSON.stringify({ networks: ["mainnet", "stagenet"], active: "stagenet" })
            fake.statusJson = JSON.stringify({ state: "no_wallet", activeNetwork: "stagenet" })
        },
        // ---- monero.wallet.review_send: the backend adopted a send another module prepared ----
        function (v) {
            walletOpen()
        },
        function (v) {
            setText("sendAddressField", "mine"); setText("sendAmountField", "1")
            fake.reviewSend("s2", "muster")
            fake.reviewJson = JSON.stringify({ requestId: "s2", requester: "muster_backend" })
            v.selectTab(0)
            fake.reviewRequested()
        },
        function (v) {
            expect("review: on the sheet in Send", [v.page, v.reviewingHandover], [1, true])
            expect("...the sheet names who prepared it, from the backend's record", [shown("reviewRequester"), prop("reviewRequester", "text").indexOf("Prepared by muster.") === 0],
                   [true, true])
            expect("...and the form is hidden", ["sendAddressField", "sendAmountField", "priorityRow", "reviewButton"].map(shown), [false, false, false, false])
            expect("...the sheet shows what is being approved", prop("previewAmount", "text"), "0.25 XMR")
            sendState("sent", { txids: "ab12,cd34" })
        },
        function (v) {
            expect("...the sheet stays attributed until Done", [shown("reviewRequester"), shown("sendAddressField")], [true, false])
            click("sendDismissButton")
            fake.reviewJson = ""
        },
        function (v) {
            expect("Done: the form is back, with what the person had typed", [shown("sendAddressField"), prop("sendAddressField", "text"),
                   prop("sendAmountField", "text"), shown("reviewRequester")], [true, "mine", "1", false])
            fake.recordedRequester = ""
            fake.reviewSend("s9", "someone")
            fake.reviewJson = JSON.stringify({ requestId: "s9", requester: "someone" })
            fake.reviewRequested()
        },
        function (v) {
            expect("an older backend records no requester: said who handed it over", [v.reviewingHandover,
                   prop("reviewRequester", "text").indexOf("Sent here for review by someone.") === 0], [true, true])
            click("sendDismissButton")
            fake.reviewJson = ""
            fake.recordedRequester = "muster"
            fake.statusJson = JSON.stringify({ state: "no_wallet", activeNetwork: "stagenet" })
        },
        // ---- monero.wallet.review_send with exactAmount: the sheet says so; a split preview says that ----
        function (v) {
            walletOpen()
        },
        function (v) {
            fake.reviewSend("s3", "muster")
            fake.reviewJson = JSON.stringify({ requestId: "s3", requester: "muster", exactAmount: "0.25" })
            fake.reviewRequested()
        },
        function (v) {
            expect("an exact review says it is one transaction for exactly that", [shown("reviewExactLine"), prop("reviewExactLine", "text")],
                   [true, "One transaction for exactly 0.25 XMR, as muster asks. The fee comes on top."])
            expect("...one transaction says nothing of transactions", shown("previewTxCount"), false)
            click("sendDismissButton")
            fake.reviewJson = ""
            fake.sendRequestId = "s4"
            fake.sendStatusJson = JSON.stringify({ state: "previewed", preview: { destination: "5BBB", amountXmr: "0.25", feeXmr: "0.0002",
                                                                                  totalXmr: "0.2502", txCount: 2 } })
        },
        function (v) {
            expect("a send split in two says so", [shown("previewTxCount"), prop("previewTxCount", "text"), shown("reviewExactLine")],
                   [true, "It goes out as 2 transactions.", false])
            fake.dismissSend()
        },
        // ---- monero.wallet.receive_address: the share sheet, as the backend holds the request ----
        function (v) {
            fake.receiveJson = JSON.stringify({ address: scene.payTo, subaddresses: [{ index: 0, address: scene.payTo },
                { index: 2, address: "8" + "C".repeat(94), label: "Alice, for the rent" }] })
            scene.shareAsk({ request: "r1", label: "zXMR redemption 4" })
        },
        function (v) {
            expect("an address asked for: the share sheet", [prop("shareSheet", "opened"), prop("shareSheet", "title")], [true, "Share an address"])
            expect("...saying who asks, and for what", [prop("shareAskedLine", "text"), prop("shareLabelLine", "text"), prop("shareWalletLine", "text")],
                   ["zxmr_backend asks for an address to be paid to.", "For: zXMR redemption 4", "From w · stagenet"])
            expect("...a new address first, then the wallet's", [prop("sharePick_-1", "checked"), prop("sharePick_0", "checked"), prop("sharePick_2", "checked")],
                   [true, false, false])
            expect("...no password asked", shown("sharePasswordField"), false)
            click("sharePick_2")
        },
        function (v) {
            expect("picking an address checks it", [v.sharePick, prop("sharePick_2", "checked"), prop("sharePick_-1", "checked")], [2, true, false])
            click("shareButton")
        },
        function (v) {},
        function (v) {
            expect("Share hands the backend the address picked", fake.last("shareAddress"), ["shareAddress", "r1", 2])
            expect("...answered: the sheet goes, declining nothing", [prop("shareSheet", "visible"), fake.count("dismissShare")], [false, 0])
            scene.shareAsk({ request: "r2", fresh: true })
        },
        function (v) {
            expect("a new address asked for: no other choice", [prop("sharePick_-1", "checked"), shown("sharePick_0") === true], [true, false])
            click("shareDeclineButton")
        },
        function (v) {},
        function (v) {
            expect("Decline answers it", [fake.last("dismissShare"), prop("shareSheet", "visible")], [["dismissShare", "r2"], false])
            scene.shareAsk({ request: "r2b", label: "zXMR reserve", primary: true })
        },
        function (v) {
            expect("the main address asked for: it alone, chosen", [prop("sharePick_0", "checked"), shown("sharePick_-1") === true, shown("sharePick_2") === true],
                   [true, false, false])
            expect("...saying it is the only choice", prop("shareSheet", "opened"), true)
            click("shareButton")
        },
        function (v) {},
        function (v) {
            expect("Share hands the backend the main address", fake.last("shareAddress"), ["shareAddress", "r2b", 0])
            fake.historyJson = JSON.stringify({ rows: [{ direction: "out", amount: "250000000000", amountXmr: "0.250000000000", feeXmr: "0.00003",
                                                         timestamp: 1764720000, confirmations: 3, txid: "ab".repeat(32) }] })
            scene.shareAsk({ request: "r3", kind: "txKey", txid: "ab".repeat(32) })
        },
        // ---- monero.wallet.tx_key ----
        function (v) {
            expect("a transaction key asked for: the share sheet", [prop("shareSheet", "opened"), prop("shareSheet", "title")], [true, "Share a transaction key"])
            expect("...naming the payment, as Activity has it", [prop("shareTxid", "text"), prop("shareTxSummary", "text").indexOf("You sent 0.25 XMR · ") === 0],
                   ["Transaction " + "ab".repeat(32), true])
            expect("...what the key gives away, and the password", [shown("shareTxKeyWarning"), shown("sharePasswordField"), shown("sharePick_-1") === true],
                   [true, true, false])
            fake.shareReply = "wrong password"
            setText("sharePasswordField", "nope")
            click("shareButton")
        },
        function (v) {},
        function (v) {
            expect("a wrong password: the sheet stays and says so, the field emptied",
                   [prop("shareSheet", "opened"), prop("shareError", "text"), prop("sharePasswordField", "text"), fake.last("shareTxKey")],
                   [true, "Wrong password. Try again.", "", ["shareTxKey", "r3", "nope"]])
            fake.shareReply = ""
            setText("sharePasswordField", "right")
            click("shareButton")
        },
        function (v) {},
        function (v) {
            expect("the right one: shared, and the sheet goes", [fake.last("shareTxKey"), prop("shareSheet", "visible"), fake.count("dismissShare")],
                   [["shareTxKey", "r3", "right"], false, 1])
            scene.shareAsk({ request: "r4", wallet: "savings" })
        },
        // ---- asked of a wallet that isn't the one open ----
        function (v) {
            expect("another wallet named: said, with Close in place of Share",
                   [shown("shareOtherWalletLine"), shown("shareButton"), shown("shareCloseWalletButton"), shown("shareChoices") === true],
                   [true, false, true, false])
            fake.statusJson = JSON.stringify({ state: "no_wallet", activeNetwork: "stagenet" })
        },
        function (v) {},
        function (v) {
            expect("its wallet closed: the sheet goes, declining nothing, and the named wallet's open sheet comes up",
                   [prop("shareSheet", "visible"), fake.count("dismissShare"), prop("openWalletSheet", "opened"), prop("openWalletName", "text")],
                   [false, 1, true, "savings"])
            find(v, "openWalletSheet", 0).close()
        },
        function (v) {
            expect("...the Wallets screen says it waits", [shown("shareWaitsNotice"), shown("shareWaitsOpen"), prop("shareWaitsNotice", "title")],
                   [true, true, "An address was asked for"])
            click("shareWaitsDecline")
        },
        function (v) {
            expect("...and Decline there answers it", [fake.last("dismissShare"), shown("shareWaitsNotice")], [["dismissShare", "r4"], false])
            fake.historyJson = ""; fake.receiveJson = ""
            scene.walletsBefore = fake.walletsJson
            fake.walletsJson = JSON.stringify([{ name: "w", network: "stagenet" }, { name: "till", network: "stagenet" }])
            fake.automationJson = scene.auto([scene.grant({ wallet: "till", endState: "later", open: false })])
        },
        // ---- automation (testnet only): a module using one wallet without anyone confirming ----
        function (v) {
            expect("a hot wallet says so on its card, in red, with what revoking cannot undo",
                   [shown("walletHot_till"), prop("walletHot_till", "text"), shown("walletHot_w")],
                   [true, "Hot · automated by zxmr_module. Its funds are at risk while it is open. " + scene.limits, false])
            expect("...and which module may use it, and until when",
                   [prop("accessWho_till_zxmr_module", "text"), prop("accessEnd_till_zxmr_module", "text")],
                   ["zxmr_module may use this wallet", "Until 20 Mar 2027"])
            expect("...with Renew and Revoke next to it; Renew is greyed on a closed wallet, and says why",
                   [shown("accessRenew_till_zxmr_module"), prop("accessRenew_till_zxmr_module", "enabled"), shown("revokeWallet_till_zxmr_module"),
                    prop("revokeWallet_till_zxmr_module", "enabled"), prop("accessRenewWhy_till_zxmr_module", "text")],
                   [true, false, true, true, "Open this wallet to renew it: access is only given on a wallet you have unlocked."])
            expect("...not in the title while another is open, or none", [shown("hotBadge"), shown("hotNotice"), shown("walletAccessLine")], [false, false, false])
            click("revokeWallet_till_zxmr_module")
        },
        function (v) {
            expect("Revoke on the card takes that module's grant on that wallet away", fake.last("revokeAutomation"), ["revokeAutomation", "till", "zxmr_module"])
            // The label turns to a warning 14 days before the end, and a strong one 3 days before: the colour and weight change, the height does not.
            scene.later = { color: String(prop("accessEnd_till_zxmr_module", "color")), weight: find(v, "accessEnd_till_zxmr_module", 0).font.weight,
                            h: find(v, "walletCard_till", 0).height }
            fake.automationJson = scene.auto([scene.grant({ wallet: "till", endState: "soon", open: false })])
        },
        function (v) {
            scene.soon = { color: String(prop("accessEnd_till_zxmr_module", "color")), weight: find(v, "accessEnd_till_zxmr_module", 0).font.weight,
                           h: find(v, "walletCard_till", 0).height }
            expect("14 days or fewer: the words say how long, in a warning tone", [prop("accessEnd_till_zxmr_module", "text"), scene.soon.color !== scene.later.color],
                   ["Ends in 9 days", true])
            fake.automationJson = scene.auto([scene.grant({ wallet: "till", endState: "urgent", open: false })])
        },
        function (v) {
            var urgent = { color: String(prop("accessEnd_till_zxmr_module", "color")), weight: find(v, "accessEnd_till_zxmr_module", 0).font.weight,
                           h: find(v, "walletCard_till", 0).height }
            expect("3 days or fewer: stronger, in red and bold", [prop("accessEnd_till_zxmr_module", "text"), urgent.color !== scene.soon.color, urgent.color !== scene.later.color,
                   urgent.weight > scene.soon.weight, scene.soon.weight === scene.later.weight], ["Ends in 2 days", true, true, true, true])
            expect("...and the card keeps its height through all three, so the page does not jump", [scene.later.h === scene.soon.h, scene.soon.h === urgent.h], [true, true])
            fake.automationJson = scene.auto([scene.grant({ wallet: "till", endState: "none", open: false })])
        },
        function (v) {
            expect("no end date: said so", [prop("accessEnd_till_zxmr_module", "text"), prop("accessRenew_till_zxmr_module", "text")], ["No end date", "Set an end date"])
            // The same JSON again, as a refresh gives it: nothing moves.
            var before = find(v, "walletCard_till", 0).height
            var json = fake.automationJson
            fake.automationJson = ""
            fake.automationJson = json
            expect("a refresh that says the same moves nothing", find(v, "walletCard_till", 0).height, before)
            // It ended: no longer hot, and said so.
            fake.automationJson = scene.auto([], [{ wallet: "till", endState: "ended", open: false }])
        },
        function (v) {
            expect("an ended grant is not hot: no hot line, no Revoke", [shown("walletHot_till"), shown("revokeWallet_till_zxmr_module")], [false, "<no revokeWallet_till_zxmr_module>"])
            expect("...it says access ended on the day, and that the module can no longer sign",
                   [prop("accessWho_till_zxmr_module", "text"), prop("accessEnd_till_zxmr_module", "text"), prop("accessEnded_till_zxmr_module", "text")],
                   ["zxmr_module had access", "Ended on 17 Dec 2026", "Access ended. zxmr_module can no longer sign with this wallet."])
            expect("...offering Renew (greyed on a closed wallet, with its reason) and Dismiss",
                   [prop("accessRenew_till_zxmr_module", "text"), prop("accessRenew_till_zxmr_module", "enabled"), prop("accessRevoke_till_zxmr_module", "text"),
                    prop("accessRevoke_till_zxmr_module", "enabled"), shown("accessRenewWhy_till_zxmr_module")], ["Renew", false, "Dismiss", true, true])
            click("accessRevoke_till_zxmr_module")
        },
        function (v) {
            expect("Dismiss tells the backend to forget it", fake.last("revokeAutomation"), ["revokeAutomation", "till", "zxmr_module"])
            fake.automationJson = scene.auto([scene.grant({ wallet: "w", scope: "duties+payouts", endState: "later" })])
            scene.walletOpen()
        },
        function (v) {},
        function (v) {
            expect("open, a hot wallet is badged in the title", [shown("hotBadge"), prop("hotBadge", "text")], [true, "HOT"])
            expect("...with the one line that says which module may use it and until when, under the title",
                   [shown("walletAccessLine"), prop("walletAccessLine", "text"), scene.inOrder(["walletSubtitle", "walletAccessLine"])],
                   [true, "zxmr_module may use it · until 20 Mar 2027", "in order"])
            expect("...and says so under it, with what the module does, until when, and Renew and Revoke",
                   [shown("hotNotice"), prop("hotNotice", "title"), prop("hotNotice", "message").indexOf("zxmr_module uses it for its duties and its payouts (until 20 Mar 2027), without anyone confirming") > 0,
                    prop("hotNotice", "message").indexOf("Its funds are at risk") > 0, shown("hotRevokeButton"), prop("hotRenewButton", "text"), prop("hotRenewButton", "enabled")],
                   [true, "Hot · automated by zxmr_module", true, true, true, "Renew", true])
            v.selectTab(4)
        },
        function (v) {
            expect("...on every tab", shown("hotNotice"), true)
            // What revoking cannot undo, once, where the grant is revoked: the hot notice, and its row in Settings.
            expect("...and says what revoking cannot undo: the view key it may keep, and what it already signed or sent",
                   [prop("hotNotice", "message").indexOf(scene.limits) > 0, prop("revokeLimits_zxmr_module", "text")],
                   [true, scene.limits])
            expect("Settings lists the grant, with its end and its own Renew and Revoke, and offers another",
                   [shown("revokeGrant_zxmr_module"), shown("accessRenew_settings_w_zxmr_module"), prop("accessEnd_settings_w_zxmr_module", "text"), shown("automateOpen")],
                   [true, true, "Until 20 Mar 2027", true])
            click("revokeGrant_zxmr_module")
        },
        function (v) {
            expect("...which takes that module's grant away", fake.last("revokeAutomation"), ["revokeAutomation", "w", "zxmr_module"])
            fake.automationReply = "not authorized"
            click("hotRevokeButton")
        },
        function (v) {
            expect("a refused revoke says why, and the badge stays", [prop("hotNotice", "message").indexOf("Not authorized") > 0, shown("hotBadge")], [true, true])
            // Revoked in the backend's memory but not written down: it comes back at its restart, so it stays hot.
            fake.automationReply = "Revoked for now, but not saved: the grant comes back when the wallet backend restarts. Revoke again to try saving it. (disk full)"
            fake.automationJson = scene.auto([scene.grant({ wallet: "w", scope: "duties+payouts", endState: "later", unsaved: true })])
            click("hotRevokeButton")
        },
        function (v) {
            expect("a revoke the backend could not save: the wallet stays hot, and says it is not saved",
                   [shown("hotBadge"), shown("hotNotice"), prop("hotNotice", "message").indexOf("zxmr_module is revoked for now, but that could not be saved") === ("While this wallet is open, ").length,
                    prop("hotNotice", "message").indexOf("Revoked for now, but not saved") > 0, prop("hotNotice", "message").indexOf("disk full") > 0,
                    prop("hotNotice", "message").indexOf("zxmr_module uses it for") < 0],
                   [true, true, true, true, true, true])
            expect("...Settings says so on its row, and still offers Revoke", [shown("revokeGrant_zxmr_module"), shown("revokeLimits_zxmr_module")], [true, true])
            fake.automationReply = ""
            // Ending soon: the line, the notice and the row all say so, and Renew opens the grant sheet for that module.
            fake.automationJson = scene.auto([scene.grant({ wallet: "w", scope: "duties+payouts", endState: "urgent" })])
        },
        function (v) {
            expect("ending in 2 days: the title's line, the notice and Settings say so",
                   [prop("walletAccessLine", "text"), prop("hotNotice", "message").indexOf("(ends in 2 days), without anyone confirming") > 0, prop("accessEnd_settings_w_zxmr_module", "text")],
                   ["zxmr_module may use it · ends in 2 days", true, "Ends in 2 days"])
            click("hotRenewButton")
        },
        function (v) {
            expect("Renew opens the grant sheet for that module, with its scope and 90 days chosen",
                   [prop("automateSheet", "opened"), prop("automateSheet", "title"), prop("automateModuleField", "text"), prop("automateScope_payouts", "checked"),
                    prop("automateEnd_days", "checked"), prop("automateEnd_days", "text")],
                   [true, "Renew access", "zxmr_module", true, true, "90 days, until 20 Mar 2027"])
            expect("...it can keep the end it has, or have none",
                   [prop("automateEnd_keep", "visible"), prop("automateEnd_keep", "text"), prop("automateEnd_none", "text"), prop("automateEndNone", "text")],
                   [true, "Keep its end, ends in 2 days", "No end date", "Access lasts until you remove it."])
            find(v, "automateSheet", 0).close()
            fake.automationReply = ""
            fake.automationJson = scene.auto([])
            click("automateOpen")
        },
        function (v) {
            expect("the grant sheet: on the open wallet, with a warning", [prop("automateSheet", "opened"), prop("automateWalletLine", "text"),
                   shown("automateWarning"), prop("automateWarning", "title"), shown("automateMainnet"), prop("automateSheet", "title")],
                   [true, "w · stagenet", true, "This wallet's funds are at risk", false, "Automate this wallet"])
            expect("...duties first, its payouts still confirmed", [prop("automateScope_duties", "checked"),
                   prop("automateWarning", "message").indexOf("only its payouts still wait for you to confirm them") > 0], [true, true])
            expect("...90 days chosen, with the date it ends on beside it; or no end date, in one plain sentence",
                   [prop("automateEnd_days", "checked"), prop("automateEnd_days", "text"), prop("automateEnd_none", "checked"), prop("automateEndNone", "text"),
                    shown("automateEnd_keep")],
                   [true, "90 days, until 20 Mar 2027", false, "Access lasts until you remove it.", false])
            expect("...nothing granted without a module and the acknowledgement", prop("automateGrant", "enabled"), false)
            setText("automateModuleField", "zxmr_module")
        },
        function (v) {
            expect("...a module, but not acknowledged: still not", prop("automateGrant", "enabled"), false)
            setText("automateModuleField", "ZXMR module")
            find(v, "automateUnderstood", 0).checked = true
        },
        function (v) {
            expect("...not a module's name: not", prop("automateGrant", "enabled"), false)
            setText("automateModuleField", "zxmr_module")
            click("automateScope_payouts")
        },
        function (v) {
            expect("payouts too: the warning says money leaves without anyone confirming",
                   [prop("automateScope_payouts", "checked"), prop("automateWarning", "message").indexOf("and sends payments out of it") > 0,
                    prop("automateGrant", "enabled")], [true, true, true])
            fake.automationReply = "not authorized"
            click("automateGrant")
        },
        function (v) {
            expect("a refused grant: the sheet stays and says why", [prop("automateSheet", "opened"), prop("automateError", "text")], [true, "Not authorized"])
            fake.automationReply = ""
            click("automateGrant")
        },
        function (v) {},
        function (v) {
            expect("granted: the module, scope, 90 days and the date shown beside it, and the sheet goes",
                   [fake.last("grantAutomation"), prop("automateSheet", "visible")],
                   [["grantAutomation", "zxmr_module", "duties+payouts", "days", "20 Mar 2027"], false])
            // Granting a module that holds the wallet again: what it holds is shown, and its end can be kept.
            fake.automationJson = scene.auto([scene.grant({ wallet: "w", endState: "later" })])
            click("automateOpen")
        },
        function (v) {
            setText("automateModuleField", "relay_module")
        },
        function (v) {
            expect("another module, which holds nothing: no end to keep offered", [shown("automateHeldLine"), shown("automateEnd_keep")], [false, false])
            find(v, "automateEnd_none", 0).clicked()
        },
        function (v) {
            expect("...no end date chosen", prop("automateEnd_none", "checked"), true)
            setText("automateModuleField", "zxmr_module")
        },
        function (v) {
            expect("a module that holds it with an end: what it holds and until when, with the end it has offered, and 90 days chosen again",
                   [shown("automateHeldLine"), prop("automateHeldLine", "text"), shown("automateEnd_keep"), prop("automateEnd_keep", "text"),
                    prop("automateEnd_days", "checked"), prop("automateEnd_keep", "checked")],
                   [true, "zxmr_module already has its duties on this wallet (until 20 Mar 2027). Granting again replaces that.", true,
                    "Keep its end, until 20 Mar 2027", true, false])
            find(v, "automateUnderstood", 0).checked = true
            click("automateGrant")
        },
        function (v) {},
        function (v) {
            expect("renewing starts at 90 days from now, not at the end it had", fake.last("grantAutomation"), ["grantAutomation", "zxmr_module", "duties", "days", "20 Mar 2027"])
            click("automateOpen")
        },
        function (v) {
            setText("automateModuleField", "zxmr_module")
        },
        function (v) {
            find(v, "automateEnd_keep", 0).clicked()
            find(v, "automateUnderstood", 0).checked = true
        },
        function (v) {
            expect("keeping the end it has: chosen", [prop("automateEnd_keep", "checked"), prop("automateEnd_days", "checked")], [true, false])
            click("automateGrant")
        },
        function (v) {},
        function (v) {
            expect("kept: the choice, with the date it has", fake.last("grantAutomation"), ["grantAutomation", "zxmr_module", "duties", "keep", "20 Mar 2027"])
            click("automateOpen")
        },
        function (v) {
            setText("automateModuleField", "zxmr_module")
        },
        function (v) {
            find(v, "automateEnd_none", 0).clicked()
            find(v, "automateUnderstood", 0).checked = true
        },
        function (v) {
            click("automateGrant")
        },
        function (v) {},
        function (v) {
            expect("no end date: no date goes with it", fake.last("grantAutomation"), ["grantAutomation", "zxmr_module", "duties", "none", ""])
            // A module with no end date: nothing to keep.
            fake.automationJson = scene.auto([scene.grant({ wallet: "w" })])
            click("automateOpen")
        },
        function (v) {
            setText("automateModuleField", "zxmr_module")
        },
        function (v) {
            expect("a grant with no end: said so, and no end to keep", [prop("automateHeldLine", "text").indexOf("(no end date)") > 0, shown("automateEnd_keep")], [true, false])
            expect("the grant sheet says what revoking cannot undo", prop("automateWarning", "message").indexOf(scene.limits) > 0, true)
            find(v, "automateSheet", 0).close()
            // Its access ended: a notice under the title, offering Renew and Dismiss; the wallet is no longer hot.
            fake.automationJson = scene.auto([], [{ wallet: "w", scope: "duties+payouts" }])
        },
        function (v) {
            expect("an ended grant on the open wallet: not hot, no badge", [shown("hotBadge"), shown("hotNotice")], [false, false])
            expect("...the title's line and a notice say access ended, and that the module can no longer sign with it",
                   [prop("walletAccessLine", "text"), shown("endedNotice"), prop("endedNotice", "title"), prop("endedNotice", "message").indexOf("zxmr_module can no longer sign with this wallet") > 0],
                   ["zxmr_module's access ended on 17 Dec 2026", true, "zxmr_module's access ended on 17 Dec 2026", true])
            expect("...with Renew and Dismiss", [prop("endedRenewButton", "text"), prop("endedRenewButton", "enabled"), prop("endedDismissButton", "text"), prop("endedDismissButton", "enabled")],
                   ["Renew", true, "Dismiss", true])
            expect("...Settings lists it too, as ended", [shown("accessRenew_settings_w_zxmr_module"), prop("accessEnd_settings_w_zxmr_module", "text")], [true, "Ended on 17 Dec 2026"])
            click("endedDismissButton")
        },
        function (v) {
            expect("Dismiss tells the backend", fake.last("revokeAutomation"), ["revokeAutomation", "w", "zxmr_module"])
            click("endedRenewButton")
        },
        function (v) {
            expect("Renew opens the grant sheet for that module, 90 days chosen, and says its access ended",
                   [prop("automateSheet", "opened"), prop("automateModuleField", "text"), prop("automateScope_payouts", "checked"), prop("automateEnd_days", "checked"),
                    prop("automateEndedLine", "text")],
                   [true, "zxmr_module", true, true, "zxmr_module's access to this wallet ended on 17 Dec 2026."])
            find(v, "automateSheet", 0).close()
            // A grant the backend took away because another wallet is under its name, or that predates wallet addresses.
            fake.automationJson = JSON.stringify({ supported: true, grants: [], dropped: [
                { wallet: "till", module: "zxmr_module", scope: "duties", grantedAt: 1765500000,
                  why: "the wallet now stored under that name is not the one it was granted on (a different address)" }] })
        },
        function (v) {
            expect("a dropped grant is said, in Settings, with why and what to do",
                   [shown("automationDropped_till_zxmr_module"), prop("automationDropped_till_zxmr_module", "text")],
                   [true, "zxmr_module no longer has automation of till: the wallet now stored under that name is not the one it was granted on (a different address). Grant it again if you still want it."])
            click("automationDroppedDismiss_zxmr_module")
        },
        function (v) {
            expect("...and Dismiss puts it away", v.droppedShown.length, 0)
            fake.automationJson = JSON.stringify({ supported: true, grants: [] })
            scene.walletOpen({ network: "mainnet" })
            click("automateOpen")
        },
        function (v) {
            expect("on mainnet: refused, said", [shown("automateMainnet"), prop("automateGrant", "enabled")], [true, false])
            find(v, "automateSheet", 0).close()
            fake.automationJson = JSON.stringify({ supported: false, grants: [] })
        },
        function (v) {
            expect("a backend without automation: nothing offered", [shown("automateOpen"), shown("hotNotice")], [false, false])
            fake.automationJson = ""
            fake.walletsJson = scene.walletsBefore
            fake.statusJson = JSON.stringify({ state: "no_wallet", activeNetwork: "stagenet" })
            v.selectTab(0)
        },
        // ---- monero.wallet.automate: a module asks to use a wallet; the backend holds it, the view reviews it ----
        function (v) {
            fake.walletsJson = JSON.stringify([{ name: "w", network: "stagenet" }, { name: "savings", network: "stagenet" }])
            fake.automationJson = JSON.stringify({ supported: true, grants: [] })
            fake.statusJson = JSON.stringify({ state: "no_wallet", activeNetwork: "stagenet" })
            scene.automateAsk({ request: "m1", purpose: "Run zXMR's reserve" })
        },
        function (v) {
            expect("its wallet closed: straight to that wallet's password prompt, nothing else opened",
                   [prop("openWalletSheet", "opened"), prop("openWalletName", "text"), prop("automateAskSheet", "opened"), v.page],
                   [true, "w", false, 0])
            expect("...saying who asked, and that nothing is allowed yet", prop("automateAskedLine", "text"),
                   "zxmr_backend asked to let a module use this wallet. Open it to see what is asked; nothing is allowed yet.")
            expect("...the Wallets screen says it waits, with Open and Decline", [shown("automateAskWaitsNotice"), shown("automateAskWaitsOpen"),
                   shown("automateAskWaitsDecline")], [true, true, true])
            find(v, "openWalletSheet", 0).close()
        },
        function (v) {
            expect("Cancel at the prompt declines it: the backend is told, once, which request",
                   [fake.count("dismissAutomateOpen"), fake.last("dismissAutomateOpen"), fake.count("declineAutomate"), shown("automateAskWaitsNotice")],
                   [1, ["dismissAutomateOpen", "m1"], 0, false])
            scene.automateAsk({ request: "m2", purpose: "Run zXMR's reserve" })
        },
        function (v) {
            expect("another request: the prompt again, once", [prop("openWalletSheet", "opened"), prop("openWalletName", "text")], [true, "w"])
            // The prompt closes as the wallet opens: that is no decline.
            scene.walletOpen()
        },
        function (v) {},
        function (v) {
            expect("opened: the review sheet, and the prompt is gone", [prop("automateAskSheet", "opened"), prop("openWalletSheet", "visible"),
                   prop("automateAskSheet", "title")], [true, false, "Let a module use this wallet?"])
            expect("...the backend was told the prompt closed, and left the request to wait; nothing declined", [fake.count("dismissAutomateOpen"), fake.count("declineAutomate")], [2, 0])
        },
        function (v) {
            expect("the review: who asks, as Logos reports it, and which module would get access",
                   [prop("automateAskValue_requester", "text"), prop("automateAskValue_module", "text"), prop("automateAskHint_requester", "text"),
                    prop("automateAskHint_module", "text")],
                   ["zxmr_backend", "zxmr_module", "As Logos reports it: the asking app can't choose this name.",
                    "The asking app chose this name. Logos doesn't check that the module belongs to it."])
            expect("...the wallet and network, the purpose as the requester's words, and what it could do",
                   [prop("automateAskValue_wallet", "text"), prop("automateAskLabel_purpose", "text"), prop("automateAskValue_purpose", "text"),
                    prop("automateAskValue_scope", "text"), prop("automateAskHint_scope", "text")],
                   ["w · stagenet", "Why, in the asking app's words (not checked)", "Run zXMR's reserve", "Its duties", v.dutiesWords])
            expect("...two different names are called out", [shown("automateAskNamesDiffer"), prop("automateAskNamesDiffer", "text").indexOf("Two different names: the app asking is “zxmr_backend” and the access would go to “zxmr_module”.") === 0],
                   [true, true])
            expect("...the funds-at-risk warning, above the buttons", [shown("automateAskWarning"), prop("automateAskWarning", "title"),
                   scene.inOrder(["automateAskWarning", "automateAskApprove"])], [true, "This wallet's funds are at risk", "in order"])
            expect("...which is the only box: the two names are one plain line of text, not a notice", scene.notices("automateAskSheet"), ["automateAskWarning"])
            expect("...and the warning says what revoking cannot undo", prop("automateAskWarning", "message").indexOf(scene.limits) > 0, true)
            expect("...nothing to fill in but one choice: how long, 90 days (chosen, with its date) or no end date; no text field or checkbox",
                   [scene.controls("automateAskSheet"), scene.controls("automateSheet") >= 4, prop("automateAskEnd_days", "checked"), prop("automateAskEnd_days", "text"),
                    prop("automateAskEnd_none", "checked"), prop("automateAskEndNone", "text"), shown("automateAskEndChange")],
                   [2, true, true, "90 days, until 20 Mar 2027", false, "Access lasts until you remove it.", false])
            expect("...two buttons: Decline, and an explicit approve", [prop("automateAskDecline", "text"), prop("automateAskApprove", "text"),
                   prop("automateAskApprove", "enabled"), shown("automateAskSwitch")], ["Decline", "Allow, and make it hot", true, false])
            expect("...nothing was approved by showing it", [fake.count("approveAutomate"), fake.count("declineAutomate")], [0, 0])
            click("automateAskApprove")
        },
        function (v) {},
        function (v) {
            expect("approving sends back exactly what the sheet showed: wallet, module, scope, network, what is held, and the choice with its date",
                   fake.last("approveAutomate"), ["approveAutomate", "m2", "w", "zxmr_module", "duties", "stagenet", "", "", "days", "20 Mar 2027"])
            expect("...answered: the sheet goes, declining nothing", [prop("automateAskSheet", "visible"), fake.count("declineAutomate")], [false, 0])
            scene.automateAsk({ request: "m3", requester: "zxmr_module", scope: "duties+payouts" })
        },
        function (v) {
            expect("the same name twice: no warning about two names", shown("automateAskNamesDiffer"), false)
            expect("...no purpose given, none shown", shown("automateAskValue_purpose"), false)
            expect("...payouts said plainly, in the warning too", [prop("automateAskValue_scope", "text"), prop("automateAskHint_scope", "text"),
                   prop("automateAskWarning", "message").indexOf("and sends payments out of it") > 0], ["Its duties and its payouts", v.payoutsWords, true])
            click("automateAskDecline")
        },
        function (v) {},
        function (v) {
            expect("Decline answers it", [fake.last("declineAutomate"), prop("automateAskSheet", "visible"), fake.count("approveAutomate")],
                   [["declineAutomate", "m3"], false, 1])
            scene.automateAsk({ request: "m4" })
        },
        function (v) {
            find(v, "automateAskSheet", 0).close()
        },
        function (v) {
            expect("dismissing it (Escape, or outside) declines it", [fake.last("declineAutomate"), fake.count("declineAutomate"), fake.count("approveAutomate")],
                   [["declineAutomate", "m4"], 2, 1])
            // The module already holds exactly this: a renewal.
            fake.automationJson = scene.auto([scene.grant({ endState: "soon" })])
            scene.automateAsk({ request: "m5", scope: "duties", held: "duties", heldEnd: scene.ends.soon, heldKey: "29 Dec 2026" })
        },
        function (v) {
            expect("a grant already held exactly is a renewal: said, the end now and the end after, and the button renews",
                   [prop("automateAskHeldLine", "text"), prop("automateAskEndChange", "text"), prop("automateAskApprove", "text")],
                   ["“zxmr_module” already has exactly this on this wallet. Allowing this renews it.",
                    "Its access now: ends in 9 days. After you allow this: until 20 Mar 2027.", "Renew"])
            find(v, "automateAskEnd_none", 0).clicked()
        },
        function (v) {
            expect("...choosing no end date changes what the sheet says follows", [prop("automateAskEndChange", "text"), prop("automateAskEnd_none", "checked"),
                   prop("automateAskEnd_days", "checked")], ["Its access now: ends in 9 days. After you allow this: no end date.", true, false])
            click("automateAskEnd_days")
        },
        function (v) {
            expect("...and 90 days again", prop("automateAskEndChange", "text"), "Its access now: ends in 9 days. After you allow this: until 20 Mar 2027.")
            click("automateAskApprove")
        },
        function (v) {},
        function (v) {
            expect("...the backend is told what is held, until when, and the choice with the date shown",
                   fake.last("approveAutomate"), ["approveAutomate", "m5", "w", "zxmr_module", "duties", "stagenet", "duties", "29 Dec 2026", "days", "20 Mar 2027"])
            // It held no end date: the renewal says so, and starts at 90 days.
            fake.automationJson = scene.auto([scene.grant({ endState: "none" })])
            scene.automateAsk({ request: "m5b", scope: "duties", held: "duties", heldEnd: scene.ends.none, heldKey: "none" })
        },
        function (v) {
            expect("a grant with no end date renewed: now no end date, after 90 days", prop("automateAskEndChange", "text"),
                   "Its access now: no end date. After you allow this: until 20 Mar 2027.")
            find(v, "automateAskEnd_none", 0).clicked()
        },
        function (v) {
            click("automateAskApprove")
        },
        function (v) {},
        function (v) {
            expect("...no end date asked for: no date goes with it, and the backend is told it held none",
                   fake.last("approveAutomate"), ["approveAutomate", "m5b", "w", "zxmr_module", "duties", "stagenet", "duties", "none", "none", ""])
            // Narrower than it holds: nothing widens, and it says what it can no longer do.
            fake.automationJson = scene.auto([scene.grant({ scope: "duties+payouts", endState: "later" })])
            scene.automateAsk({ request: "m5c", scope: "duties", held: "duties+payouts", heldEnd: scene.ends.later, heldKey: "20 Mar 2027" })
        },
        function (v) {
            expect("a narrower scope: said, with the payouts it loses", [prop("automateAskHeldLine", "text"), prop("automateAskApprove", "text")],
                   ["“zxmr_module” already uses this wallet for its duties and its payouts. Allowing this changes it to its duties, and it can no longer send payments without you.",
                    "Allow this change"])
            click("automateAskDecline")
        },
        function (v) {},
        function (v) {
            // It held this wallet once: its access ended.
            fake.automationJson = scene.auto([], [{ scope: "duties" }])
            scene.automateAsk({ request: "m5d", scope: "duties", ended: { date: "17 Dec 2026" } })
        },
        function (v) {
            expect("a module whose access ended: said, not a renewal", [prop("automateAskEndedLine", "text"), shown("automateAskHeldLine"), shown("automateAskEndChange"),
                   prop("automateAskApprove", "text")],
                   ["“zxmr_module” had access to this wallet until it ended on 17 Dec 2026. Allowing this gives it access again.", false, false, "Allow, and make it hot"])
            click("automateAskDecline")
        },
        function (v) {},
        function (v) {
            fake.automationJson = scene.auto([scene.grant({ endState: "later" })])
            scene.automateAsk({ request: "m6", scope: "duties+payouts", held: "duties", heldEnd: scene.ends.later, heldKey: "20 Mar 2027" })
        },
        function (v) {
            expect("a different scope: what changes", [prop("automateAskHeldLine", "text"), prop("automateAskApprove", "text")],
                   ["“zxmr_module” already uses this wallet for its duties. Allowing this changes it to its duties and its payouts.", "Allow this change"])
            fake.automateReply = "what this module holds changed while you looked: check it again"
            click("automateAskApprove")
        },
        function (v) {},
        function (v) {
            expect("a refusal the person can fix leaves the request and its sheet, saying why",
                   [prop("automateAskSheet", "opened"), prop("automateAskError", "text"), prop("automateAskApprove", "enabled")],
                   [true, "What this module holds changed while you looked: check it again", true])
            fake.automateReply = ""
            find(v, "automateAskSheet", 0).close()
        },
        function (v) {
            expect("declined", fake.last("declineAutomate"), ["declineAutomate", "m6"])
            fake.automationJson = JSON.stringify({ supported: true, grants: [] })
            // Another wallet is open than the one asked for.
            scene.automateAsk({ request: "m7", wallet: "savings" })
        },
        function (v) {
            expect("another wallet open: said plainly, with one step to switch", [prop("automateAskSheet", "opened"), prop("automateAskSheet", "title"),
                   prop("automateAskOtherLine", "text"), prop("automateAskSwitch", "text"), shown("automateAskApprove"), shown("automateAskValue_module")],
                   [true, "Switch wallet?", "It asks about the wallet “savings”, and “w” is open. Switching closes “w”, asks for the password of “savings”, then shows you what is asked. Nothing is allowed yet.",
                    "Switch wallet", false, false])
            expect("...who asks is still said", prop("automateAskValue_requester", "text"), "zxmr_backend")
            click("automateAskSwitch")
        },
        function (v) {
            expect("Switch closes the open wallet, and answers nothing", [fake.count("closeWallet"), fake.count("declineAutomate")], [1, 5])
            fake.statusJson = JSON.stringify({ state: "no_wallet", activeNetwork: "stagenet" })
        },
        function (v) {},
        function (v) {
            expect("closed: the sheet goes without declining, and the named wallet's prompt comes up",
                   [prop("automateAskSheet", "visible"), fake.count("declineAutomate"), prop("openWalletSheet", "opened"), prop("openWalletName", "text")],
                   [false, 5, true, "savings"])
            scene.walletOpen({ wallet: "savings" })
        },
        function (v) {},
        function (v) {
            expect("opened: the review of that wallet", [prop("automateAskSheet", "opened"), prop("automateAskValue_wallet", "text"), shown("automateAskApprove")],
                   [true, "savings · stagenet", true])
            // The network turns out to be mainnet.
            scene.walletOpen({ wallet: "savings", network: "mainnet" })
        },
        function (v) {},
        function (v) {
            expect("a wallet on mainnet: said, and nothing to approve", [shown("automateAskMainnet"), prop("automateAskApprove", "enabled")], [true, false])
            scene.walletOpen({ wallet: "savings" })
        },
        function (v) {},
        function (v) {
            // intents_module gives up on it (10 minutes): the backend says so, then lets it go.
            fake.automateJson = ""
            fake.automateExpired("m7")
        },
        function (v) {},
        function (v) {
            expect("a request intents_module gave up on leaves the screen, declining nothing", [prop("automateAskSheet", "visible"), fake.count("declineAutomate")], [false, 5])
            scene.automateAsk({ request: "m8", wallet: "savings" })
        },
        function (v) {
            expect("a wallet already open: straight to the review", prop("automateAskSheet", "opened"), true)
            // Answered elsewhere (or the app closing): the sheet goes.
            fake.automateJson = ""
        },
        function (v) {},
        function (v) {
            expect("a request the backend no longer holds takes its sheet away, declining nothing", [prop("automateAskSheet", "visible"), fake.count("declineAutomate")], [false, 5])
            fake.statusJson = JSON.stringify({ state: "no_wallet", activeNetwork: "stagenet" })
        },
        // ---- the same intents through intents_module: the backend answers, the view shows ----
        // An unlock while another wallet is open: the sheet says which closes, and asks for no password yet.
        function (v) {
            scene.hadWallets = fake.walletsJson
            fake.walletsJson = JSON.stringify(["w", "savings", "main"].map(function (n) { return { name: n, network: "stagenet" } }))
            fake.statusJson = JSON.stringify({ state: "ready", wallet: "w", network: "stagenet", activeNetwork: "stagenet" })
        },
        function (v) {
            fake.lastError = "subaddress: an older one"
            fake.unlockRequester = "zxmr_ui"; fake.unlockRequest = "d0"; fake.unlockWallet = "savings"
            fake.unlockRequested("savings", "d0")
        },
        function (v) {
            expect("an unlock over another wallet offers to switch", [prop("openWalletSheet", "opened"), shown("unlockSwitchLine"), shown("unlockSwitchButton"),
                   shown("openPasswordField"), shown("openButton"), shown("openSheetError")], [true, true, true, false, false, false])
            expect("...naming the app that asks", prop("unlockAskedLine", "text"), "zxmr_ui asked to open this wallet.")
            fake.statusJson = JSON.stringify({ state: "closing", wallet: "w", network: "stagenet", activeNetwork: "stagenet" })
        },
        function (v) {
            fake.lastError = "close: the wallet is busy"
            fake.statusJson = JSON.stringify({ state: "ready", wallet: "w", network: "stagenet", activeNetwork: "stagenet" })
        },
        function (v) {
            expect("a close that fails keeps the request, and says why", [prop("openWalletSheet", "opened"), v.unlockPending, prop("openSheetError", "text"), fake.count("dismissUnlock")],
                   [true, true, "The wallet is busy", 0])
            fake.lastError = ""
            fake.statusJson = JSON.stringify({ state: "no_wallet", activeNetwork: "stagenet" })
        },
        function (v) {
            expect("once it closed, the password", [prop("openWalletSheet", "opened"), shown("openPasswordField"), shown("openButton"), shown("unlockSwitchLine")], [true, true, true, false])
            find(v, "unlockUse_main", 0).clicked()
            expect("another wallet can be opened instead, said plainly", [prop("openWalletName", "text"), prop("openNameField", "text"), prop("unlockAskedLine", "text")],
                   ["main", "main", "zxmr_ui asked to open “savings”. If you open this one instead, it is told no."])
            fake.unlockWallet = ""; fake.unlockRequest = ""; fake.unlockRequester = ""
            find(v, "openWalletSheet", 0).close()
            fake.walletsJson = scene.hadWallets
        },
        function (v) {
            fake.unlockWallet = "asked-for"; fake.unlockRequest = "d1"
            fake.unlockRequested("asked-for", "d1")
        },
        function (v) {
            expect("an unlock the backend holds opens the open sheet on that wallet", [prop("openWalletSheet", "opened"),
                   prop("openWalletName", "text"), shown("unlockAskedLine"), v.unlockPending], [true, "asked-for", true, true])
            find(v, "openWalletSheet", 0).close()
        },
        function (v) {
            expect("closing it without an open tells the backend which request it showed, which answers cancelled",
                   [fake.count("dismissUnlock"), fake.last("dismissUnlock")], [1, ["dismissUnlock", "d1"]])
            expect("...and nothing waits any more", v.unlockPending, false)
            fake.unlockWallet = "asked-for"; fake.unlockRequest = "d2"
            fake.unlockRequested("asked-for", "d2")
        },
        function (v) {
            expect("another unlock: the open sheet again", [prop("openWalletSheet", "opened"), v.backendUnlockRequest], [true, "d2"])
            // intents_module gives up on it (10 minutes): the backend says so, then lets it go.
            fake.unlockExpired("d2")
            fake.unlockWallet = ""; fake.unlockRequest = ""
        },
        function (v) {
            expect("an unlock intents_module gave up on leaves the screen", [prop("openWalletSheet", "visible"), v.unlockPending], [false, false])
            fake.unlockWallet = "asked-for"; fake.unlockRequest = "d3"
            fake.unlockRequested("asked-for", "d3")
        },
        function (v) {
            v.sheetJob = "open"   // the person sent the open: that open answers it
            fake.unlockExpired("d3")
            fake.unlockWallet = ""; fake.unlockRequest = ""
        },
        function (v) {
            expect("...but not while the open the person sent runs", prop("openWalletSheet", "visible"), true)
            v.sheetJob = ""
            find(v, "openWalletSheet", 0).close()
            scene.takes = fake.count("takeSendFill")
            fake.sendFillJson = JSON.stringify({ address: scene.payTo, amount: "0.5", by: "muster_backend", at: Date.now(), network: "stagenet" })
        },
        function (v) {
            expect("a fill the backend took is held until a wallet opens, and taken off the backend",
                   [!!v.pendingSend && v.pendingSend.address === scene.payTo, v.pendingSend && v.pendingSend.by, fake.count("takeSendFill") - scene.takes,
                    fake.sendFillJson], [true, "muster_backend", 1, ""])
            walletOpen()
        },
        function (v) {
            expect("...then fills the Send tab, saying who asked", [v.page, prop("sendAddressField", "text"), prop("sendAmountField", "text"),
                   shown("sendFilledBy"), prop("sendFilledBy", "message").indexOf("Filled in by muster_backend.") === 0],
                   [1, scene.payTo, "0.5", true, true])
            setText("sendAddressField", ""); setText("sendAmountField", "")
            v.selectTab(0)
            fake.accountsManageRequested()
        },
        function (v) {
            expect("monero.accounts.manage from the backend shows Settings", v.page, 4)
            fake.sendRequestId = "s20"
            fake.sendStatusJson = JSON.stringify({ state: "previewed", preview: { destination: "5BBB", amountXmr: "0.25", feeXmr: "0.0001", totalXmr: "0.2501" } })
            fake.reviewJson = JSON.stringify({ requestId: "s20", requester: "muster_backend" })
            fake.reviewRequested()
        },
        function (v) {
            expect("a send the backend took for review is on the sheet, attributed, the form hidden",
                   [v.page, v.reviewingHandover, shown("sendRecipientCard"),
                    prop("reviewRequester", "text").indexOf("Sent here for review by muster_backend.") === 0], [1, true, false, true])
            scene.cancels = fake.count("cancelSend")
            fake.statusJson = JSON.stringify({ state: "no_wallet", activeNetwork: "stagenet" })
        },
        function (v) {
            expect("closing the wallet declines a handed-over send still undecided", fake.count("cancelSend"), scene.cancels + 1)
            fake.reviewJson = ""
        },
        // ---- a send phi_monero_wallet_backend forgot (it started over) ----
        function (v) {
            walletOpen()
            v.selectTab(1)
            fake.sendError = "unknown requestId"
        },
        function (v) {
            expect("a forgotten send still to be decided: the form back, saying nothing went out",
                   [shown("sendAddressField"), prop("sendError", "text")],
                   [true, "The wallet backend restarted, and this payment wasn't sent. Review it again."])
            fake.sendError = ""
            fake.sendRequestId = "s31"
            fake.sendStatusJson = JSON.stringify({ state: "unknown", error: "unknown requestId" })
        },
        function (v) {
            expect("a confirmed one: outcome unknown, in words", [shown("sendUnknownBanner"), prop("sendUnknownReason", "text")],
                   [true, "The wallet backend restarted while sending it."])
            fake.dismissSend()
        },
        // ---- text a node supplies, in a tooltip: plain ----
        function (v) {
            walletOpen({ meta: { label: "<b>bold</b>" } })
            fake.nodeHealthJson = JSON.stringify({ reachable: false, error: "<img src=x><b>refused</b>" })
        },
        function (v) {
            ["networkChipTip", "walletPillTip", "nodeSheetStatusTip"].forEach(function (n) {
                var tip = find(v, n, 0)
                expect(n + " is plain text", tip ? [tip.textFormat, tip.labelItem.textFormat] : "no " + n, [Text.PlainText, Text.PlainText])
            })
            expect("...the node's words as they came", prop("networkChipTip", "text").indexOf("<img src=x><b>refused</b>") >= 0, true)
            fake.nodeHealthJson = "{}"
            fake.statusJson = JSON.stringify({ state: "no_wallet", activeNetwork: "stagenet" })
        },
        // ---- a phone's width: what the view gets in a 390 px window beside Basecamp's sidebar ----
        // The Wallets screen and its sheets are checked in the app too (tests/narrow-width.mjs); the
        // open wallet's screens need a wallet, which only this fake backend has.
        function (v) {
            tor({ torUse: "identifying", torUseChosen: true, existing: false })
            fake.walletsJson = JSON.stringify([{ name: "a-wallet-with-a-long-name-for-the-shop-till", network: "stagenet",
                                                 label: "The till on the corner of the street, and its float" }, { name: "watch", viewOnly: true }])
            fake.lastError = "wallets: the wallet backend did not answer"
            scene.width = 290
        },
        function (v) {},
        function (v) {
            scene.narrowCheck("the Wallets screen")
            // A wallet whose module has a long name and an end in two days, and one whose access ended: the labels fit the width.
            var longModule = "a_module_with_a_long_name_that_has_no_break_in_it_at_all_to_wrap_x"
            fake.automationJson = scene.auto([scene.grant({ wallet: "a-wallet-with-a-long-name-for-the-shop-till", module: longModule, endState: "later", open: false })],
                                             [{ wallet: "watch", module: longModule, open: false }])
        },
        function (v) {
            var card = find(v, "walletCard_a-wallet-with-a-long-name-for-the-shop-till", 0)
            scene.later = { h: card.height }
            scene.narrowCheck("the Wallets screen, with a label and an ended grant")
            expect("at a phone's width: the label, Renew and Revoke are there, and the ended one has Renew and Dismiss",
                   [shown("accessEnd_a-wallet-with-a-long-name-for-the-shop-till_a_module_with_a_long_name_that_has_no_break_in_it_at_all_to_wrap_x"),
                    shown("accessRevoke_watch_a_module_with_a_long_name_that_has_no_break_in_it_at_all_to_wrap_x"),
                    shown("accessRenew_watch_a_module_with_a_long_name_that_has_no_break_in_it_at_all_to_wrap_x")], [true, true, true])
            var longModule = "a_module_with_a_long_name_that_has_no_break_in_it_at_all_to_wrap_x"
            fake.automationJson = scene.auto([scene.grant({ wallet: "a-wallet-with-a-long-name-for-the-shop-till", module: longModule, endState: "urgent", open: false })],
                                             [{ wallet: "watch", module: longModule, open: false }])
        },
        function (v) {
            var card = find(v, "walletCard_a-wallet-with-a-long-name-for-the-shop-till", 0)
            expect("the label changing from later to urgent does not change the card's height", card.height, scene.later.h)
            scene.narrowCheck("the Wallets screen, a label ending in two days")
            fake.automationJson = scene.auto([])
            fake.lastError = ""; v.openSheet("add")
        },
        function (v) { scene.sheetCheck("addWalletSheet", true); v.openSheet("create") },
        function (v) { scene.sheetCheck("createWalletSheet", true); v.openSheet("seed") },
        function (v) { scene.sheetCheck("restoreSeedSheet", true); v.openSheet("keys") },
        function (v) { scene.sheetCheck("restoreKeysSheet", true); fake.unlockRequest = "nw"; fake.unlockWallet = "a-wallet-with-a-long-name-for-the-shop-till"; v.openWalletNamed("a-wallet-with-a-long-name-for-the-shop-till") },
        function (v) {
            v.sheetJob = "open"
            expect("on a phone a sheet whose job runs can't be dragged away", [prop("openWalletSheet", "sheet"), prop("openWalletSheet", "dragToClose")], [true, false])
            v.sheetJob = ""
            expect("...and can before", prop("openWalletSheet", "dragToClose"), true)
        },
        function (v) { scene.sheetCheck("openWalletSheet", true); fake.unlockWallet = ""; fake.unlockRequest = ""; v.forgetTarget = "watch"; find(v, "forgetSheet", 0).open() },
        function (v) { scene.sheetCheck("forgetSheet", true); v.openSheet("node") },
        function (v) { v.chooseNodeSource("own", "address"); setText("ownAddressField", "http://my-own-monero-node.example.org:18081") },
        function (v) { scene.sheetCheck("nodeSheet", true); v.chooseNodeSource("public", "chosen"); v.openSheet("node") },
        function (v) { scene.sheetCheck("nodeSheet", true) },
        function (v) {
            walletOpen({ walletHeight: 3312345, daemonHeight: 3312345, synchronized: true, meta: { label: "The till on the corner" } })
            fake.balancesJson = JSON.stringify({ balance: "2000000000000", unlocked: "1000000000000", balanceXmr: "2.000000000000", unlockedXmr: "1.000000000000" })
            fake.receiveJson = JSON.stringify({ address: scene.payTo, subaddresses: [{ index: 0, address: scene.payTo, label: "Primary account" },
                { index: 1, address: "8" + "B".repeat(94), label: "muster:share for the summer trip" }, { index: 2, address: "8" + "C".repeat(94), label: "Alice, for the rent" }] })
            fake.qrModulesJson = JSON.stringify({ size: 29, bits: "1".repeat(841) })
            fake.historyJson = JSON.stringify({ rows: [
                { direction: "in", amount: "1000000000000", amountXmr: "1.000000000000", feeXmr: "0", timestamp: 1764720000, confirmations: 5,
                  height: 3312340, txid: "9f".repeat(32), subaddrIndex: 2 },
                { direction: "out", amount: "0", amountXmr: "0.000000000000", feeXmr: "0.000029", timestamp: 1764520000, confirmations: 0,
                  pending: true, txid: "ab".repeat(32), destinations: [{ address: scene.payTo }] } ] })
            fake.sendRequestId = ""; fake.sendStatusJson = "{}"
        },
        function (v) {
            // The open wallet is automated by a module with a long name, ending in two days.
            fake.automationJson = scene.auto([scene.grant({ wallet: "w", module: "a_module_with_a_long_name_that_has_no_break_in_it_at_all_to_wrap_x",
                                                           scope: "duties+payouts", endState: "later" })])
        },
        function (v) {
            scene.later = { header: find(v, "headerRow", 0).height, notice: find(v, "hotNotice", 0).height }
            scene.narrowCheck("Balance, hot")
            fake.automationJson = scene.auto([scene.grant({ wallet: "w", module: "a_module_with_a_long_name_that_has_no_break_in_it_at_all_to_wrap_x",
                                                           scope: "duties+payouts", endState: "urgent" })])
        },
        function (v) {
            expect("at a phone's width the header and the notice keep their height as the label goes from later to urgent",
                   [find(v, "headerRow", 0).height, find(v, "hotNotice", 0).height], [scene.later.header, scene.later.notice])
            scene.narrowCheck("Balance, hot and ending soon")
            expect("...the label and its buttons are on screen", [shown("walletAccessLine"), shown("hotRenewButton"), shown("hotRevokeButton")], [true, true, true])
            fake.automationJson = scene.auto([], [{ wallet: "w", module: "a_module_with_a_long_name_that_has_no_break_in_it_at_all_to_wrap_x" }])
        },
        function (v) {
            scene.narrowCheck("Balance, access ended")
            expect("...an ended grant: the notice with Renew and Dismiss", [shown("endedNotice"), shown("endedRenewButton"), shown("endedDismissButton")], [true, true, true])
            fake.automationJson = scene.auto([scene.grant({ wallet: "w", module: "a_module_with_a_long_name_that_has_no_break_in_it_at_all_to_wrap_x",
                                                           scope: "duties+payouts", endState: "urgent" })],
                                             [{ wallet: "w", module: "another_module_that_ended" }])
        },
        function (v) {
            scene.narrowCheck("Balance")
            expect("the heights the chip's tooltip gives are in Settings too", prop("settingsNodeDetail", "text").indexOf("Block 3312345 of 3312345") === 0, true)
            expect("...and the open wallet's description", prop("settingsWalletName", "text"), "w · The till on the corner")
            v.selectTab(1); setText("sendAddressField", scene.payTo); setText("sendAmountField", "0.123456789012")
        },
        function (v) {
            scene.narrowCheck("Send")
            fake.sendRequestId = "s30"
            fake.sendStatusJson = JSON.stringify({ state: "sent", txids: "1a".repeat(32),
                                                   preview: { destination: scene.payTo, amountXmr: "0.25", feeXmr: "0.000031", totalXmr: "0.250031" } })
        },
        function (v) { scene.narrowCheck("Send, sent"); fake.dismissSend(); v.selectTab(2) },
        function (v) { scene.narrowCheck("Receive"); setText("receiveAmountField", "0.5") },
        function (v) {
            scene.narrowCheck("Receive, an amount asked for")
            setText("receiveAmountField", "")
            scene.overlayItem.width = 360
            find(v, "addressMenu", 0).popupUnder(find(v, "addressPicker", 0))
        },
        function (v) {
            var m = find(v, "addressMenu", 0)
            expect("in a phone-wide window the address menu is a sheet", [m.visible, m.sheet], [true, true])
            m.close()
            scene.overlayItem.width = scene.overlayItem.parent ? scene.overlayItem.parent.width : 1280
            v.openSheet("addresses")
        },
        function (v) { v.labelIndex = 2; v.labelDraft = "Alice, for the rent" },
        function (v) { scene.sheetCheck("manageAddressesSheet", true); v.selectTab(3); v.openTx = "9f".repeat(32) },
        function (v) { scene.narrowCheck("Activity"); v.selectTab(4) },
        function (v) { scene.narrowCheck("Settings"); find(v, "passwordSheet", 0).open() },
        function (v) { scene.sheetCheck("passwordSheet", true); find(v, "secretsSheet", 0).open() },
        function (v) { v.secretKind = "mnemonic seed"; v.shownSecret = "word ".repeat(25).trim() },
        function (v) { scene.sheetCheck("secretsSheet", true); scene.shareAsk({ request: "p1", label: "zXMR redemption 4" }) },
        function (v) { scene.sheetCheck("shareSheet", true); scene.shareAsk({ request: "p2", kind: "txKey", txid: "1a".repeat(32) }) },
        function (v) { scene.sheetCheck("shareSheet", true); fake.shareJson = ""; find(v, "automateSheet", 0).open() },
        function (v) {
            scene.sheetCheck("automateSheet", true)
            scene.automateAsk({ request: "p5", requester: "a_requester_with_a_long_name_that_has_no_break_in_it_at_all_60", wallet: "w",
                                module: "a_module_with_a_long_name_that_has_no_break_in_it_at_all_to_wrap_x", scope: "duties+payouts",
                                purpose: "A purpose in the requester's words, long enough to wrap over several lines on a phone, with a_very_long_unbroken_word_" + "x".repeat(60) })
        },
        function (v) {
            expect("the review at a phone's width: a sheet with its warning and both buttons", [prop("automateAskSheet", "visible"), shown("automateAskWarning"),
                   shown("automateAskApprove"), shown("automateAskDecline")], [true, true, true, true])
            scene.sheetCheck("automateAskSheet", true)
        },
        function (v) { fake.automateJson = ""; fake.statusJson = JSON.stringify({ state: "ready", wallet: "another-wallet-with-a-long-name-for-the-shop", network: "stagenet" }) },
        function (v) { scene.automateAsk({ request: "p6", wallet: "a-wallet-with-a-long-name-for-the-shop-till" }) },
        function (v) { scene.sheetCheck("automateAskSheet", true); fake.automateJson = ""; scene.walletOpen() },
        // ---- a desktop's width again: dialogs in place, the menu a dropdown ----
        function (v) { scene.width = 1280 },
        function (v) {},
        function (v) { scene.narrowCheck("Settings on a desktop"); find(v, "passwordSheet", 0).open() },
        function (v) { scene.sheetCheck("passwordSheet", false); v.selectTab(2) },
        function (v) { find(v, "addressMenu", 0).popupUnder(find(v, "addressPicker", 0)) },
        function (v) {
            var m = find(v, "addressMenu", 0)
            expect("on a desktop the address menu drops down", [m.visible, m.sheet], [true, false])
            m.close()
            fake.statusJson = JSON.stringify({ state: "no_wallet", activeNetwork: "stagenet" })
        },
        function (v) { v.openSheet("node") },
        function (v) { scene.sheetCheck("nodeSheet", false) },
        // ---- Basecamp closing the tab destroys the open sheet without closing it ----
        function (v) {
            fake.unlockWallet = "asked-for"; fake.unlockRequest = "d9"
            fake.unlockRequested("asked-for", "d9")
        },
        function (v) {
            expect("an unlock on the open sheet", [prop("openWalletSheet", "opened"), v.backendUnlockRequest], [true, "d9"])
            scene.dismisses = fake.count("dismissUnlock")
            view.active = false
        },
        function (v) {
            expect("the tab closing answers it, as Cancel does", [fake.count("dismissUnlock") - scene.dismisses, fake.last("dismissUnlock")],
                   [1, ["dismissUnlock", "d9"]])
            fake.unlockWallet = ""; fake.unlockRequest = ""
            view.active = true
        },
        // The same for a module's request on its review sheet.
        function (v) {
            scene.walletOpen()
            scene.automateAsk({ request: "m9" })
        },
        function (v) {
            expect("a request for automation on its review sheet", [prop("automateAskSheet", "opened"), v.automateAskRequest], [true, "m9"])
            scene.dismisses = fake.count("declineAutomate")
            view.active = false
        },
        function (v) {
            expect("the tab closing declines it, as Decline does", [fake.count("declineAutomate") - scene.dismisses, fake.last("declineAutomate")],
                   [1, ["declineAutomate", "m9"]])
        }
    ]
    property var later: ({})
    property var soon: ({})
    property int dismisses: 0
    property int cancels: 0
    property int takes: 0

    // ---- a phone's width ----
    readonly property Item overlayItem: Overlay.overlay
    // The outermost visible items under `top` whose right edge passes `limit`, or the right edge of a
    // clipping or bordered box they sit in, and the texts that paint past their own box. A sideways
    // scroller's content is its own.
    function pastTheEdge(top, ref, limit) {
        var out = []
        function label(it) { return (it.objectName ? it.objectName + " " : "") + String(it).replace(/\(0x.*$/, "").replace(/_QMLTYPE_\d+/, "") }
        function walk(it, lim, box, depth) {
            if (!it || !it.visible || it.width <= 0 || it.opacity === 0 || depth > 60) return
            // An empty plain item draws nothing.
            if (String(it).indexOf("QQuickItem(") === 0 && it.children.length === 0) return
            var right = it.mapToItem(ref, 0, 0).x + it.width
            if (right > lim + 1) { out.push(label(it) + " to " + Math.round(right) + " past " + box + " at " + Math.round(lim)); return }
            if (String(it).indexOf("ScrollBar") >= 0 || (it.flickableDirection !== undefined && it.flickableDirection === 1)) return
            // A tab bar places its own tabs: Basecamp 0.4.0's shares its width out among them, later ones scroll.
            if (String(it).indexOf("LogosTabBar") === 0) return
            // A text whose box fits can still paint past it: neither wrapped nor elided, nor clipped.
            if (it.elide !== undefined && it.cursorPosition === undefined && it.text !== "" && !it.clip
                && it.elide === Text.ElideNone && it.contentWidth > it.width + 1) {
                out.push(label(it) + " '" + String(it.text).slice(0, 40) + "' paints " + Math.round(it.contentWidth) + " in " + Math.round(it.width)); return
            }
            var bounded = it.clip === true || (it.border !== undefined && it.border.width > 0)
            for (var i = 0; i < it.children.length; i++) walk(it.children[i], bounded ? Math.min(lim, right) : lim, bounded ? label(it) : box, depth + 1)
        }
        walk(top, limit, "the view", 0)
        return out
    }
    function narrowCheck(what) {
        var past = pastTheEdge(view.item, view.item, view.item.width)
        if (past.length) bad.push(what + " at " + view.item.width + " px: " + past.join(", "))
    }
    // A dialog open now: a bottom sheet or not, and nothing of it past the view's edge. An open dialog
    // sits in the window's overlay, so it is walked from its own item: title, body and buttons.
    function sheetCheck(name, wantSheet) {
        var d = find(view.item, name, 0)
        if (!d) { bad.push("no " + name); return }
        expect(name + (wantSheet ? " is a sheet at " : " is not a sheet at ") + view.item.width + " px", [d.visible, d.sheet], [true, wantSheet])
        var past = pastTheEdge(d.contentItem.parent, view.item, view.item.width)
        if (past.length) bad.push(name + " at " + view.item.width + " px (step " + step + "): " + past.join(", "))
        d.close()
    }
    property int step: 0
    Timer {
        id: driver
        interval: 30
        repeat: true
        onTriggered: {
            try { scene.steps[scene.step](view.item) } catch (e) { bad.push("step " + scene.step + " threw " + e) }
            scene.step += 1
            if (scene.step >= scene.steps.length) {
                driver.stop()
                console.log(bad.length ? "STATES-FAIL " + bad.join("; ") : "STATES-OK " + scene.steps.length + " steps")
                Qt.quit()
            }
        }
    }

    Loader {
        id: view
        anchors.fill: parent
        source: "../qml/MoneroWalletView.qml"
        onStatusChanged: {
            if (status === Loader.Error) { console.log("STATES-FAIL load"); Qt.quit(); return }
            if (status === Loader.Ready) driver.start()
        }
    }
}
