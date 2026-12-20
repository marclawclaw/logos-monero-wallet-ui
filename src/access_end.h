// When a module's access to a wallet ends, and how the app says so (ADR-0016). Qt Core only; every
// function takes the clock and the time zone it is to read, so a test fixes both. Nothing here reads
// the system clock or the locale: the same instant gives the same words on every machine.
#pragma once

#include <QString>
#include <QTimeZone>
#include <QtGlobal>

namespace access_end {

// Access lasts this long unless the person picks "No end date".
constexpr int kDefaultDays = 90;
constexpr qint64 kDaySecs = 86400;
// The label turns to a warning this many days before the end, and to a strong one this many.
constexpr int kWarnDays = 14;
constexpr int kUrgentDays = 3;

// The end of a grant made at `now` for the default time, in Unix seconds.
qint64 defaultEnd(qint64 now);

// The calendar date of `secs` in `zone`, "20 Mar 2027": day without a leading zero, the English
// month's three letters, the year. Not the locale's: the date shown is compared with the date granted.
QString dateText(qint64 secs, const QTimeZone &zone);

// What the app says of one grant's end, `expiresAt` in Unix seconds (<= 0: no end date).
//   state: "none" no end date; "later" more than kWarnDays left; "soon" kWarnDays or fewer;
//          "urgent" kUrgentDays or fewer; "ended" the end has been reached.
//   text:  "no end date" | "until 20 Mar 2027" | "ends in 5 days" | "ends in 7 hours" |
//          "ends in under an hour" | "ended on 2 Mar 2027"
//   date:  the end's date ("" when none).
struct Label {
    QString state;
    QString text;
    QString date;
};
Label labelFor(qint64 expiresAt, qint64 now, const QTimeZone &zone);

// A grant is in force until its end; at the end it admits nothing (the backend's rule, the same
// comparison): no end date, or `now` before it.
bool inForce(qint64 expiresAt, qint64 now);

// The more urgent of two states, for a line that speaks for several grants.
int urgency(const QString &state);

}  // namespace access_end
