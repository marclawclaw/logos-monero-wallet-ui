#include "unlock_book.h"

UnlockBook::Answers UnlockBook::take(const std::string &dispatch, const std::string &wallet,
                                     const std::string &openWallet, const std::string &job,
                                     const std::string &jobWallet, std::int64_t now) {
    if (wallet.empty()) return {{dispatch, false, "bad_request", "names no wallet"}};
    // Another wallet open: the person decides on screen whether to close it.
    if (openWallet == wallet) return {{dispatch, true, "", "finds the wallet open"}};
    // The open in flight is for this wallet: its outcome answers this request too.
    if (!job.empty() && jobWallet == wallet) {
        Answers out = dropJob(job);
        m_job = job;
        m_onJob.push_back({dispatch, wallet, now});
        return out;
    }
    // The newer ask waits for the person; those on screen end. Those waiting on a job stay.
    Answers out = dropShown("cancelled", "superseded");
    m_shown = {dispatch, wallet, now};
    return out;
}

UnlockBook::Answers UnlockBook::openSent(const std::string &wallet, const std::string &job,
                                         const std::string &refusal) {
    if (m_shown.dispatch.empty() || m_shown.wallet != wallet) return {};
    if (job.empty()) return dropShown("failed", refusal);
    Answers out = dropJob(job);
    m_job = job;
    m_shown.shown = true;
    m_onJob.push_back(m_shown);
    for (const Request &r : m_riders) m_onJob.push_back(r);
    m_shown = {};
    m_riders.clear();
    return out;
}

UnlockBook::Answers UnlockBook::jobSettled(const std::string &job, bool done, const std::string &openedWallet,
                                           const std::string &state, bool retry) {
    if (m_job.empty() || job != m_job) return {};
    // A mistyped password: the person tries again on the same sheet, so the requests wait on it
    // again, the one it showed in front. Unless a newer request took the screen meanwhile.
    if (!done && retry && m_shown.dispatch.empty() && !m_onJob.empty()) {
        std::size_t front = m_onJob.size() - 1;
        for (std::size_t i = 0; i < m_onJob.size(); ++i)
            if (m_onJob[i].shown) front = i;
        for (std::size_t i = 0; i < m_onJob.size(); ++i) {
            Request r = m_onJob[i];
            r.shown = false;
            if (i == front) m_shown = r;
            else m_riders.push_back(r);
        }
        m_onJob.clear();
        m_job.clear();
        return {};
    }
    Answers out;
    for (const Request &r : m_onJob) {
        const bool ok = done && openedWallet == r.wallet;
        out.push_back({r.dispatch, ok, ok ? "" : "failed",
                       ok ? "opened" : done ? "a different wallet was opened" : "the open " + state});
    }
    m_onJob.clear();
    m_job.clear();
    return out;
}

UnlockBook::Answers UnlockBook::walletOpened(const std::string &wallet) {
    if (m_shown.dispatch.empty()) return {};
    if (m_shown.wallet == wallet) {
        Answers out{{m_shown.dispatch, true, "", "opened"}};
        for (const Request &r : m_riders) out.push_back({r.dispatch, true, "", "opened"});
        m_shown = {};
        m_riders.clear();
        return out;
    }
    return dropShown("failed", "a different wallet was opened");
}

UnlockBook::Answers UnlockBook::dismiss(const std::string &dispatch) {
    if (dispatch.empty() || dispatch != m_shown.dispatch) return {};
    return dropShown("cancelled", "dismissed");
}

std::vector<std::string> UnlockBook::expire(std::int64_t now, std::int64_t deadlineMs) {
    if (m_shown.dispatch.empty() || now < shownDeadline(deadlineMs)) return {};
    std::vector<std::string> out{m_shown.dispatch};
    for (const Request &r : m_riders) out.push_back(r.dispatch);
    m_shown = {};
    m_riders.clear();
    return out;
}

std::int64_t UnlockBook::shownDeadline(std::int64_t deadlineMs) const {
    if (m_shown.dispatch.empty()) return 0;
    std::int64_t newest = m_shown.since;
    for (const Request &r : m_riders) newest = r.since > newest ? r.since : newest;
    return newest + deadlineMs;
}

UnlockBook::Answers UnlockBook::close() {
    Answers out = dropShown("cancelled", "the app closed");
    for (const Request &r : m_onJob) out.push_back({r.dispatch, false, "failed", "the app closed while the open ran"});
    m_onJob.clear();
    m_job.clear();
    return out;
}

// One open runs at a time: requests on another job than `job` lost it, and fail.
UnlockBook::Answers UnlockBook::dropJob(const std::string &job) {
    if (m_job.empty() || m_job == job) return {};
    Answers out;
    for (const Request &r : m_onJob) out.push_back({r.dispatch, false, "failed", "the open it waited on was lost"});
    m_onJob.clear();
    m_job.clear();
    return out;
}

UnlockBook::Answers UnlockBook::dropShown(const std::string &error, const std::string &why) {
    if (m_shown.dispatch.empty()) return {};
    Answers out{{m_shown.dispatch, false, error, why}};
    for (const Request &r : m_riders) out.push_back({r.dispatch, false, error, why});
    m_shown = {};
    m_riders.clear();
    return out;
}
