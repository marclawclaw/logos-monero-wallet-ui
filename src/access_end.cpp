#include "access_end.h"

#include <QDateTime>

namespace access_end {

qint64 defaultEnd(qint64 now) { return now + qint64(kDefaultDays) * kDaySecs; }

QString dateText(qint64 secs, const QTimeZone &zone) {
    static const char *const months[] = {"Jan", "Feb", "Mar", "Apr", "May", "Jun",
                                         "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"};
    const QDate d = QDateTime::fromSecsSinceEpoch(secs, zone).date();
    if (!d.isValid()) return {};
    return QStringLiteral("%1 %2 %3").arg(d.day()).arg(QLatin1String(months[d.month() - 1])).arg(d.year());
}

bool inForce(qint64 expiresAt, qint64 now) { return expiresAt <= 0 || now < expiresAt; }

Label labelFor(qint64 expiresAt, qint64 now, const QTimeZone &zone) {
    if (expiresAt <= 0) return {QStringLiteral("none"), QStringLiteral("no end date"), QString()};
    const QString date = dateText(expiresAt, zone);
    if (!inForce(expiresAt, now)) return {QStringLiteral("ended"), QStringLiteral("ended on ") + date, date};
    const qint64 left = expiresAt - now;
    // Whole days left, rounded up: "ends in 3 days" is never said with 2 days and a bit to go.
    const qint64 days = (left + kDaySecs - 1) / kDaySecs;
    if (days > kWarnDays) return {QStringLiteral("later"), QStringLiteral("until ") + date, date};
    const QString state = days <= kUrgentDays ? QStringLiteral("urgent") : QStringLiteral("soon");
    QString text;
    if (left < 3600) {
        text = QStringLiteral("ends in under an hour");
    } else if (left <= kDaySecs) {
        const qint64 hours = (left + 3599) / 3600;
        text = QStringLiteral("ends in %1 %2").arg(hours).arg(hours == 1 ? QStringLiteral("hour") : QStringLiteral("hours"));
    } else {
        text = QStringLiteral("ends in %1 days").arg(days);
    }
    return {state, text, date};
}

int urgency(const QString &state) {
    if (state == QLatin1String("ended")) return 4;
    if (state == QLatin1String("urgent")) return 3;
    if (state == QLatin1String("soon")) return 2;
    if (state == QLatin1String("later")) return 1;
    return 0;
}

}  // namespace access_end
