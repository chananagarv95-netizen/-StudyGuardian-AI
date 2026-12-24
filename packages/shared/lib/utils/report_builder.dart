/// Builds report data on the device, for the free plan (no Cloud Functions).
///
/// [summarizeReport] mirrors `summarize` in firebase/functions/src/index.ts
/// and [reportPeriods] mirrors the periods `generateReportsFor` refreshes, so
/// a report looks the same whoever builds it. Both implementations are
/// checked against test/fixtures/report_vectors.json; change them together.
library;

/// The report `data` for one period, from study_analytics maps [days]
/// (oldest first) and daily_usage maps [usage] (as stored in Firestore), or
/// null when there are no [days].
Map<String, dynamic>? summarizeReport(
  String type,
  List<Map<String, dynamic>> days,
  List<Map<String, dynamic>> usage,
) {
  if (days.isEmpty) return null;

  // Insertion-ordered, like the JS Map, so ties sort the same way.
  final totals = <String, ({String appName, String category, num minutes})>{};
  for (final u in usage) {
    final apps = u['apps'];
    if (apps is! List) continue; // malformed upload
    for (final app in apps) {
      if (app is! Map) continue;
      final key = _str(app['packageName'], '');
      final prev = totals[key] ??
          (
            appName: _str(app['appName'], key),
            category: _str(app['category'], 'others'),
            minutes: 0,
          );
      totals[key] = (
        appName: prev.appName,
        category: prev.category,
        minutes: prev.minutes + _num(app['foregroundTime']),
      );
    }
  }
  final entries = totals.entries.toList();
  final order = {for (var i = 0; i < entries.length; i++) entries[i].key: i};
  entries.sort((a, b) {
    final c = b.value.minutes.compareTo(a.value.minutes);
    return c != 0 ? c : order[a.key]!.compareTo(order[b.key]!); // stable
  });
  final topApps = [
    for (final e in entries.take(5))
      {
        'packageName': e.key,
        'appName': e.value.appName,
        'category': e.value.category,
        'minutes': e.value.minutes,
      }
  ];

  List<num> n(String f) => [for (final d in days) _num(d[f])];
  final studyScore = _avg(n('studyScore'));
  final totalScreenTime = _sum(n('totalScreenTime'));
  final educationTime = _sum(n('educationTime'));
  final summary = type == 'daily'
      ? _str(days.first['aiSummary'], '')
      : 'Across ${days.length} day(s) with data: average study score '
          '$studyScore/100, ${_fmt(_tenth(educationTime / 60))}h of study out '
          'of ${_fmt(_tenth(totalScreenTime / 60))}h screen time.';

  return {
    'daysWithData': days.length,
    'studyScore': studyScore,
    'focusScore': _avg(n('focusScore')),
    'distractionScore': _avg(n('distractionScore')),
    'productivityPercent': _avg(n('productivityPercent')),
    'totalScreenTime': totalScreenTime,
    'studyHours': _tenth(educationTime / 60),
    'entertainmentHours': _tenth(_sum(n('entertainmentHours'))),
    'educationTime': educationTime,
    'socialMediaTime': _sum(n('socialMediaTime')),
    'gameTime': _sum(n('gameTime')),
    'topApps': topApps,
    'summary': summary,
  };
}

/// One report period: inclusive `yyyy-MM-dd` keys.
typedef ReportPeriod = ({String type, String start, String end});

/// The periods the server job keeps fresh on [today] (`yyyy-MM-dd`): the
/// last 7 days, the last full Monday–Sunday week and the last month.
List<ReportPeriod> reportPeriods(String today) {
  final t = DateTime.utc(
      int.parse(today.substring(0, 4)),
      int.parse(today.substring(5, 7)),
      int.parse(today.substring(8, 10)));
  String key(DateTime d) => d.toIso8601String().substring(0, 10);
  DateTime back(int days) => DateTime.utc(t.year, t.month, t.day - days);
  final thisMonday = back(t.weekday - 1);
  final lastMonthEnd = DateTime.utc(t.year, t.month, 0);
  return [
    for (var b = 1; b <= 7; b++)
      (type: 'daily', start: key(back(b)), end: key(back(b))),
    (
      type: 'weekly',
      start: key(DateTime.utc(thisMonday.year, thisMonday.month, thisMonday.day - 7)),
      end: key(DateTime.utc(thisMonday.year, thisMonday.month, thisMonday.day - 1)),
    ),
    (
      type: 'monthly',
      start: key(DateTime.utc(lastMonthEnd.year, lastMonthEnd.month, 1)),
      end: key(lastMonthEnd),
    ),
  ];
}

/// JS `Number(v)` for the values Firestore holds: finite numbers and
/// numeric strings; anything else is 0.
num _num(Object? v) {
  final n = v is num ? v : (v is String ? num.tryParse(v.trim()) : null);
  return n != null && n.isFinite ? n : 0;
}

/// JS `String(v ?? fallback)`.
String _str(Object? v, String fallback) => v == null ? fallback : '$v';

num _sum(List<num> xs) => xs.fold<num>(0, (a, b) => a + b);

int _avg(List<num> xs) => xs.isEmpty ? 0 : _round(_sum(xs) / xs.length);

/// JS `Math.round`: halves go up (values here are never negative).
int _round(num x) => (x + 0.5).floor();

num _tenth(num x) => _round(x * 10) / 10;

/// Prints like JS: 2 not 2.0.
String _fmt(num x) => x == x.roundToDouble() ? '${x.toInt()}' : '$x';
