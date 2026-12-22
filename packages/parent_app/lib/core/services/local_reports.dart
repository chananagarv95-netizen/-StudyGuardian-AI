import 'package:shared/models/report_model.dart';
import 'package:shared/services/firestore_service.dart';
import 'package:shared/utils/report_builder.dart';

/// Free plan: builds, on this phone, the reports the Cloud Functions job
/// would have saved, for the periods it keeps fresh. Periods that already
/// have a saved (server) report are skipped, so after the functions are
/// deployed this reads nothing. Nothing is written: reports stay
/// server-only in the rules.
Future<List<ReportModel>> buildMissingReports(
  FirestoreService firestore,
  String deviceId,
  List<ReportModel> saved, {
  DateTime? now,
}) async {
  final today = _key(now ?? DateTime.now());
  final have = {for (final r in saved) r.id};
  final missing = [
    for (final p in reportPeriods(today))
      if (!have.contains(_id(deviceId, p))) p
  ];
  if (missing.isEmpty) return const [];

  // One read of the whole span, then cut per period.
  final first = missing.map((p) => p.start).reduce((a, b) => a.compareTo(b) <= 0 ? a : b);
  final last = missing.map((p) => p.end).reduce((a, b) => a.compareTo(b) >= 0 ? a : b);
  final (analytics, usageDays) = await (
    firestore.getAnalyticsForDateRange(deviceId, first, last),
    firestore.getUsageForDateRange(deviceId, first, last),
  ).wait;
  final days = [for (final a in analytics) a.toFirestore()];
  final usage = [for (final u in usageDays) u.toFirestore()];
  bool inside(Map<String, dynamic> m, ReportPeriod p) {
    final d = m['date'] as String? ?? '';
    return d.compareTo(p.start) >= 0 && d.compareTo(p.end) <= 0;
  }

  final built = <ReportModel>[];
  for (final p in missing) {
    final data = summarizeReport(p.type,
        days.where((m) => inside(m, p)).toList()
          ..sort((a, b) => (a['date'] as String).compareTo(b['date'] as String)),
        usage.where((m) => inside(m, p)).toList());
    if (data == null) continue;
    built.add(ReportModel(
      id: _id(deviceId, p),
      deviceId: deviceId,
      type: ReportType.fromString(p.type),
      startDate: DateTime.parse(p.start),
      endDate: DateTime.parse(p.end),
      data: data,
      generatedAt: now ?? DateTime.now(),
    ));
  }
  return built;
}

/// The server's report id (`buildReport` in firebase/functions).
String _id(String deviceId, ReportPeriod p) => '${deviceId}_${p.type}_${p.start}';

String _key(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
