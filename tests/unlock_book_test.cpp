// The monero.wallet.unlock requests the backend holds (src/unlock_book.h), without Qt or Basecamp.
// Built and run by `nix build .#checks.<system>.unlock-book`.
#include "unlock_book.h"

#include <cstdio>
#include <string>

static int failures = 0;
#define EXPECT(cond)                                                              \
    do {                                                                          \
        if (!(cond)) {                                                            \
            std::fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond); \
            ++failures;                                                           \
        }                                                                         \
    } while (0)

using A = UnlockBook::Answers;

static bool answered(const A &a, const std::string &dispatch, bool ok, const std::string &error) {
    for (const auto &x : a)
        if (x.dispatch == dispatch) return x.ok == ok && x.error == error;
    return false;
}

// A second request supersedes the one on screen, but not one whose open is already running: that
// one hears how the open went.
static void a_newer_ask_leaves_an_open_in_flight_alone() {
    UnlockBook b;
    EXPECT(b.take("a", "savings", "", "", "", 0).empty());
    EXPECT(b.openSent("savings", "job1", "").empty());
    EXPECT(b.shownDispatch().empty());
    A got = b.take("b", "travel", "", "job1", "savings", 1);
    EXPECT(got.empty());  // a is not cancelled
    EXPECT(b.shownDispatch() == "b");
    got = b.jobSettled("job1", true, "savings", "done");
    EXPECT(got.size() == 1 && answered(got, "a", true, ""));
    EXPECT(b.shownDispatch() == "b");  // b still waits for the person
}

// A request for the wallet whose open is already running is answered by that open.
static void an_ask_for_the_wallet_being_opened_joins_its_open() {
    UnlockBook b;
    A got = b.take("a", "savings", "", "job7", "savings", 0);
    EXPECT(got.empty() && b.shownDispatch().empty() && b.job() == "job7");
    got = b.jobSettled("job7", true, "savings", "done");
    EXPECT(answered(got, "a", true, ""));
    // And with an earlier request waiting on the same open: both hear it.
    b.take("c", "savings", "", "", "", 0);
    b.openSent("savings", "job8", "");
    b.take("d", "savings", "", "job8", "savings", 1);
    got = b.jobSettled("job8", false, "", "failed");
    EXPECT(got.size() == 2 && answered(got, "c", false, "failed") && answered(got, "d", false, "failed"));
}

// An open refused at once, say while another wallet job runs, answers the request it was for.
static void an_open_refused_at_once_answers_its_request() {
    UnlockBook b;
    b.take("a", "savings", "", "", "", 0);
    A got = b.openSent("savings", "", "another wallet job is still running");
    EXPECT(answered(got, "a", false, "failed"));
    EXPECT(b.shownDispatch().empty());
    // An open for another wallet leaves the request waiting.
    b.take("b", "savings", "", "", "", 0);
    EXPECT(b.openSent("travel", "job2", "").empty() && b.shownDispatch() == "b");
}

// Closing the sheet answers the request it showed, and no other.
static void a_late_dismiss_leaves_a_newer_request() {
    UnlockBook b;
    b.take("a", "savings", "", "", "", 0);
    A got = b.take("b", "travel", "", "", "", 1);
    EXPECT(answered(got, "a", false, "cancelled"));
    EXPECT(b.dismiss("a").empty());  // the sheet's close for a arrives after b
    EXPECT(b.shownDispatch() == "b");
    got = b.dismiss("b");
    EXPECT(answered(got, "b", false, "cancelled") && b.shownDispatch().empty());
    EXPECT(b.dismiss("").empty());
}

// intents_module gives up on a delivery after ten minutes; the request leaves the screen then.
static void a_request_expires_at_the_brokers_deadline() {
    UnlockBook b;
    b.take("a", "savings", "", "", "", 1000);
    EXPECT(b.shownDeadline() == 1000 + UnlockBook::kBrokerDeadlineMs);
    EXPECT(b.expire(1000 + UnlockBook::kBrokerDeadlineMs - 1).empty());
    EXPECT(b.shownDispatch() == "a");
    EXPECT(b.expire(1000 + UnlockBook::kBrokerDeadlineMs) == std::vector<std::string>{"a"});
    EXPECT(b.shownDispatch().empty() && b.shownDeadline() == 0);
    EXPECT(b.expire(1000 + 2 * UnlockBook::kBrokerDeadlineMs).empty());
}

// Those back on screen with it after a mistyped password leave with it, and the backend hears each
// one, so it stops waiting for their answers.
static void an_expired_request_names_every_one_dropped() {
    UnlockBook b;
    b.take("a", "savings", "", "", "", 1000);
    b.openSent("savings", "j1", "");
    b.take("b", "savings", "", "j1", "savings", 2000);
    b.jobSettled("j1", false, "", "failed", true);
    EXPECT(b.shownDispatch() == "a");
    EXPECT((b.expire(2000 + UnlockBook::kBrokerDeadlineMs) == std::vector<std::string>{"a", "b"}));
    EXPECT(b.shownDispatch().empty());
}

// Answered at once: no wallet named, or that wallet already open.
static void answered_at_once() {
    UnlockBook b;
    EXPECT(answered(b.take("a", "", "", "", "", 0), "a", false, "bad_request"));
    EXPECT(answered(b.take("b", "savings", "savings", "", "", 0), "b", true, ""));
    EXPECT(b.shownDispatch().empty());
}

// Another wallet open: the request waits for the person, who closes that one first.
static void another_wallet_open_waits_on_screen() {
    UnlockBook b;
    EXPECT(b.take("a", "savings", "travel", "", "", 0).empty());
    EXPECT(b.shownDispatch() == "a" && b.shownWallet() == "savings");
    EXPECT(answered(b.walletOpened("savings"), "a", true, ""));
}

// Any open that settles answers the request on screen: ok only for its wallet.
static void any_open_answers_the_request_on_screen() {
    UnlockBook b;
    b.take("a", "savings", "", "", "", 0);
    A got = b.walletOpened("travel");
    EXPECT(answered(got, "a", false, "failed") && b.shownDispatch().empty());
    b.take("b", "savings", "", "", "", 0);
    got = b.walletOpened("savings");
    EXPECT(answered(got, "b", true, "") && b.shownDispatch().empty());
}

// Requests left on a job that is gone fail when another open starts.
static void requests_on_a_lost_job_fail() {
    UnlockBook b;
    b.take("a", "savings", "", "", "", 0);
    b.openSent("savings", "job1", "");
    b.take("b", "travel", "", "", "", 1);
    A got = b.openSent("travel", "job2", "");
    EXPECT(answered(got, "a", false, "failed") && b.job() == "job2");
    EXPECT(b.jobSettled("job1", true, "savings", "done").empty());
}

// A mistyped password ends nothing: the request goes back on screen for the person to try again,
// and the next open answers it. Any other failure answers it, as before.
static void a_mistyped_password_puts_the_request_back() {
    UnlockBook b;
    b.take("a", "savings", "", "", "", 1000);
    b.openSent("savings", "job1", "");
    EXPECT(b.shownDispatch().empty());
    A got = b.jobSettled("job1", false, "", "failed", true);
    EXPECT(got.empty());
    EXPECT(b.shownDispatch() == "a" && b.shownWallet() == "savings" && b.job().empty());
    EXPECT(b.shownDeadline() == 1000 + UnlockBook::kBrokerDeadlineMs);  // its own deadline still
    b.openSent("savings", "job2", "");
    got = b.jobSettled("job2", true, "savings", "done");
    EXPECT(got.size() == 1 && answered(got, "a", true, ""));
    // Another failure answers it.
    b.take("c", "savings", "", "", "", 0);
    b.openSent("savings", "job3", "");
    got = b.jobSettled("job3", false, "", "failed", false);
    EXPECT(answered(got, "c", false, "failed") && b.shownDispatch().empty());
}

// A request that joined the open goes back with the one on screen, which stays in front, and is
// answered with it: ok by the next open, cancelled when the sheet closes.
static void requests_on_the_open_go_back_together() {
    UnlockBook b;
    b.take("a", "savings", "", "", "", 0);
    b.openSent("savings", "job1", "");
    b.take("d", "savings", "", "job1", "savings", 5);
    EXPECT(b.jobSettled("job1", false, "", "failed", true).empty());
    EXPECT(b.shownDispatch() == "a");
    EXPECT(b.shownDeadline() == 5 + UnlockBook::kBrokerDeadlineMs);  // the newest one's
    A got = b.dismiss("a");
    EXPECT(got.size() == 2 && answered(got, "a", false, "cancelled") && answered(got, "d", false, "cancelled"));
    // Both ride the next open too.
    b.take("e", "savings", "", "", "", 0);
    b.openSent("savings", "job2", "");
    b.take("f", "savings", "", "job2", "savings", 1);
    b.jobSettled("job2", false, "", "failed", true);
    b.openSent("savings", "job3", "");
    EXPECT(b.shownDispatch().empty());
    got = b.jobSettled("job3", true, "savings", "done");
    EXPECT(got.size() == 2 && answered(got, "e", true, "") && answered(got, "f", true, ""));
    // An open the person sent from the Wallets screen, joined by a request: that request goes on
    // screen after a mistyped password.
    b.take("g", "savings", "", "job4", "savings", 0);
    EXPECT(b.jobSettled("job4", false, "", "failed", true).empty() && b.shownDispatch() == "g");
}

// A newer request took the screen while the open ran: the open's requests hear it failed.
static void a_newer_request_on_screen_keeps_it() {
    UnlockBook b;
    b.take("a", "savings", "", "", "", 0);
    b.openSent("savings", "job1", "");
    b.take("b", "travel", "", "job1", "savings", 1);
    A got = b.jobSettled("job1", false, "", "failed", true);
    EXPECT(answered(got, "a", false, "failed") && b.shownDispatch() == "b");
}

// Unloading: no open was sent for those on screen, so cancelled; those on an open fail, since
// nobody will hear how it went. Never cancelled for those.
static void unloading_answers_every_request() {
    UnlockBook b;
    b.take("a", "savings", "", "", "", 0);
    b.openSent("savings", "job1", "");
    b.take("b", "travel", "", "job1", "savings", 1);
    b.take("c", "savings", "", "job1", "savings", 2);
    A got = b.close();
    EXPECT(got.size() == 3 && answered(got, "b", false, "cancelled") && answered(got, "a", false, "failed")
           && answered(got, "c", false, "failed"));
    EXPECT(b.shownDispatch().empty() && b.job().empty() && b.close().empty());
    EXPECT(b.jobSettled("job1", true, "savings", "done").empty());
}

int main() {
    a_mistyped_password_puts_the_request_back();
    requests_on_the_open_go_back_together();
    a_newer_request_on_screen_keeps_it();
    unloading_answers_every_request();
    a_newer_ask_leaves_an_open_in_flight_alone();
    an_ask_for_the_wallet_being_opened_joins_its_open();
    an_open_refused_at_once_answers_its_request();
    a_late_dismiss_leaves_a_newer_request();
    a_request_expires_at_the_brokers_deadline();
    an_expired_request_names_every_one_dropped();
    answered_at_once();
    another_wallet_open_waits_on_screen();
    requests_on_a_lost_job_fail();
    any_open_answers_the_request_on_screen();
    if (failures) {
        std::fprintf(stderr, "%d failed\n", failures);
        return 1;
    }
    std::printf("unlock book: all passed\n");
    return 0;
}
