// What the app says of a grant's end (src/access_end.*): the clock and the time zone are arguments, so
// every instant here has one answer on every machine, in every locale.
#include <QtTest>

#include "access_end.h"

using namespace access_end;

namespace {
const QTimeZone kUtc = QTimeZone::UTC;
// Fixed offsets, so no test depends on the machine's tz database.
const QTimeZone kAuckland = QTimeZone::fromSecondsAheadOfUtc(13 * 3600);
const QTimeZone kSamoaWest = QTimeZone::fromSecondsAheadOfUtc(-11 * 3600);
// 2026-12-20 12:00:00 UTC
constexpr qint64 kNow = 1797768000;
constexpr qint64 kDay = 86400;
}  // namespace

class AccessEndTest : public QObject {
    Q_OBJECT
private slots:
    void theDefaultIsNinetyDaysOfSeconds() {
        QCOMPARE(kDefaultDays, 90);
        QCOMPARE(defaultEnd(kNow), kNow + 90 * kDay);
        // 20 Dec 2026 + 90 days
        QCOMPARE(dateText(defaultEnd(kNow), kUtc), QStringLiteral("20 Mar 2027"));
    }

    void aDateIsDayMonthYearInEnglishWhateverTheLocale() {
        QLocale::setDefault(QLocale(QLocale::German, QLocale::Germany));
        QCOMPARE(dateText(kNow, kUtc), QStringLiteral("20 Dec 2026"));
        QLocale::setDefault(QLocale(QLocale::Japanese, QLocale::Japan));
        QCOMPARE(dateText(kNow, kUtc), QStringLiteral("20 Dec 2026"));
        QCOMPARE(labelFor(kNow + 40 * kDay, kNow, kUtc).text, QStringLiteral("until 29 Jan 2027"));
        QLocale::setDefault(QLocale::c());
        // No leading zero, every month by its name.
        const char *months[] = {"Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"};
        for (int m = 1; m <= 12; ++m) {
            const qint64 t = QDateTime(QDate(2027, m, 5), QTime(12, 0), kUtc).toSecsSinceEpoch();
            QCOMPARE(dateText(t, kUtc), QStringLiteral("5 %1 2027").arg(QLatin1String(months[m - 1])));
        }
    }

    void theDateIsTheCalendarDayInTheZoneItIsReadIn() {
        // 23:30 UTC on the 31st: already the 1st in Auckland, still the 31st in Samoa West.
        const qint64 t = QDateTime(QDate(2026, 12, 31), QTime(23, 30), kUtc).toSecsSinceEpoch();
        QCOMPARE(dateText(t, kUtc), QStringLiteral("31 Dec 2026"));
        QCOMPARE(dateText(t, kAuckland), QStringLiteral("1 Jan 2027"));
        QCOMPARE(dateText(t, kSamoaWest), QStringLiteral("31 Dec 2026"));
        // The label's date is the same date, and what it says is the date it is given.
        QCOMPARE(labelFor(t + 60 * kDay, kNow, kAuckland).date, dateText(t + 60 * kDay, kAuckland));
    }

    void ninetyDaysFromNowCanFallOnAnotherDateThanTheSheetShowed() {
        // The sheet shows the date for "now"; the grant is made later. Near midnight the dates differ,
        // which is what the backend compares to refuse.
        const qint64 shown = QDateTime(QDate(2026, 12, 20), QTime(23, 59, 0), kUtc).toSecsSinceEpoch();
        const qint64 pressed = shown + 120;
        QVERIFY(dateText(defaultEnd(shown), kUtc) != dateText(defaultEnd(pressed), kUtc));
        QCOMPARE(dateText(defaultEnd(shown), kUtc), QStringLiteral("20 Mar 2027"));
        QCOMPARE(dateText(defaultEnd(pressed), kUtc), QStringLiteral("21 Mar 2027"));
    }

    void ninetyDaysAcrossAClockChangeIsStillNinetyDaysOfSeconds() {
        const QTimeZone paris("Europe/Paris");
        if (!paris.isValid()) QSKIP("no tz database here");
        // 1 Mar 2027 12:00 Paris; 90 days later the clocks have gone forward (28 Mar).
        const qint64 t = QDateTime(QDate(2027, 3, 1), QTime(12, 0), paris).toSecsSinceEpoch();
        const qint64 end = defaultEnd(t);
        QCOMPARE(end - t, qint64(90 * kDay));
        QCOMPARE(dateText(end, paris), QStringLiteral("30 May 2027"));
        QCOMPARE(QDateTime::fromSecsSinceEpoch(end, paris).time(), QTime(13, 0));
    }

    void noEndDateSaysSo() {
        for (qint64 e : {qint64(0), qint64(-5)}) {
            const Label l = labelFor(e, kNow, kUtc);
            QCOMPARE(l.state, QStringLiteral("none"));
            QCOMPARE(l.text, QStringLiteral("no end date"));
            QCOMPARE(l.date, QString());
            QVERIFY(inForce(e, kNow));
            QVERIFY(inForce(e, std::numeric_limits<qint64>::max()));
        }
    }

    void farAwaySaysUntilTheDate() {
        const Label l = labelFor(kNow + 90 * kDay, kNow, kUtc);
        QCOMPARE(l.state, QStringLiteral("later"));
        QCOMPARE(l.text, QStringLiteral("until 20 Mar 2027"));
        QCOMPARE(l.date, QStringLiteral("20 Mar 2027"));
    }

    void theWarningStartsFourteenDaysBeforeTheEnd() {
        QCOMPARE(labelFor(kNow + 14 * kDay + 1, kNow, kUtc).state, QStringLiteral("later"));
        QCOMPARE(labelFor(kNow + 15 * kDay, kNow, kUtc).state, QStringLiteral("later"));
        const Label l = labelFor(kNow + 14 * kDay, kNow, kUtc);
        QCOMPARE(l.state, QStringLiteral("soon"));
        QCOMPARE(l.text, QStringLiteral("ends in 14 days"));
        QCOMPARE(labelFor(kNow + 4 * kDay, kNow, kUtc).state, QStringLiteral("soon"));
        QCOMPARE(labelFor(kNow + 3 * kDay + 1, kNow, kUtc).state, QStringLiteral("soon"));
    }

    void theStrongWarningStartsThreeDaysBeforeTheEnd() {
        const Label l = labelFor(kNow + 3 * kDay, kNow, kUtc);
        QCOMPARE(l.state, QStringLiteral("urgent"));
        QCOMPARE(l.text, QStringLiteral("ends in 3 days"));
        QCOMPARE(labelFor(kNow + 2 * kDay + 1, kNow, kUtc).text, QStringLiteral("ends in 3 days"));
        QCOMPARE(labelFor(kNow + 2 * kDay, kNow, kUtc).text, QStringLiteral("ends in 2 days"));
        QCOMPARE(labelFor(kNow + kDay + 1, kNow, kUtc).text, QStringLiteral("ends in 2 days"));
    }

    void withinADayItCountsHours() {
        QCOMPARE(labelFor(kNow + kDay, kNow, kUtc).text, QStringLiteral("ends in 24 hours"));
        QCOMPARE(labelFor(kNow + 7 * 3600 - 1, kNow, kUtc).text, QStringLiteral("ends in 7 hours"));
        QCOMPARE(labelFor(kNow + 3600, kNow, kUtc).text, QStringLiteral("ends in 1 hour"));
        QCOMPARE(labelFor(kNow + 3599, kNow, kUtc).text, QStringLiteral("ends in under an hour"));
        QCOMPARE(labelFor(kNow + 1, kNow, kUtc).text, QStringLiteral("ends in under an hour"));
        QCOMPARE(labelFor(kNow + 1, kNow, kUtc).state, QStringLiteral("urgent"));
    }

    void atTheEndItHasEnded() {
        // At the end itself, as the backend counts: it admits nothing then.
        QVERIFY(inForce(kNow + 1, kNow));
        QVERIFY(!inForce(kNow, kNow));
        QVERIFY(!inForce(kNow - 1, kNow));
        const Label l = labelFor(kNow, kNow, kUtc);
        QCOMPARE(l.state, QStringLiteral("ended"));
        QCOMPARE(l.text, QStringLiteral("ended on 20 Dec 2026"));
        const Label old = labelFor(kNow - 80 * kDay, kNow, kUtc);
        QCOMPARE(old.state, QStringLiteral("ended"));
        QCOMPARE(old.text, QStringLiteral("ended on 1 Oct 2026"));
    }

    void theStateDoesNotDependOnTheZoneOnlyTheDateDoes() {
        for (qint64 left : {qint64(5), qint64(2 * kDay), qint64(10 * kDay), qint64(60 * kDay), qint64(-3)}) {
            const Label a = labelFor(kNow + left, kNow, kUtc);
            const Label b = labelFor(kNow + left, kNow, kAuckland);
            const Label c = labelFor(kNow + left, kNow, kSamoaWest);
            QCOMPARE(b.state, a.state);
            QCOMPARE(c.state, a.state);
        }
        // "ends in N days" has no date in it, so it is the same everywhere.
        QCOMPARE(labelFor(kNow + 10 * kDay, kNow, kAuckland).text, labelFor(kNow + 10 * kDay, kNow, kSamoaWest).text);
    }

    void urgencyOrdersTheStates() {
        QVERIFY(urgency("none") < urgency("later"));
        QVERIFY(urgency("later") < urgency("soon"));
        QVERIFY(urgency("soon") < urgency("urgent"));
        QVERIFY(urgency("urgent") < urgency("ended"));
        QCOMPARE(urgency("nonsense"), 0);
    }
};

QTEST_APPLESS_MAIN(AccessEndTest)
#include "access_end_test.moc"
