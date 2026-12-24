import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:parent_app/core/services/alert_check_service.dart';
import 'package:parent_app/core/services/local_reports.dart';
import 'package:shared/models/daily_usage_model.dart';
import 'package:shared/models/report_model.dart';
import 'package:shared/models/study_analytics_model.dart';
import 'package:shared/services/firestore_service.dart';
import 'package:shared/utils/alert_ledger.dart';

/// Serves analytics/usage for a date range and counts the reads.
class _FakeFirestore implements FirestoreService {
  _FakeFirestore(this.days);
  final List<StudyAnalyticsModel> days;
  int reads = 0;

  bool _in(String d, String a, String b) => d.compareTo(a) >= 0 && d.compareTo(b) <= 0;

  @override
  Future<List<StudyAnalyticsModel>> getAnalyticsForDateRange(
      String deviceId, String start, String end) async {
    reads++;
    return days.where((d) => _in(d.date, start, end)).toList();
  }

  @override
  Future<List<DailyUsageModel>> getUsageForDateRange(
      String deviceId, String start, String end) async {
    reads++;
    return const [];
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

StudyAnalyticsModel _day(String date, int score) => StudyAnalyticsModel(
      deviceId: 'd1', date: date, studyScore: score, focusScore: score,
      distractionScore: 100 - score, productivityPercent: 50, studyHours: 1,
      entertainmentHours: 1, longestStudySession: 30, mostDistractingApps: const [],
      aiSummary: 'day $date', totalScreenTime: 120, educationTime: 60,
      gameTime: 10, socialMediaTime: 5,
    );

void main() {
  group('free-plan reports', () {
    final now = DateTime(2026, 12, 22, 9); // Tuesday
    final fs = _FakeFirestore([
      _day('2026-12-15', 40), _day('2026-12-16', 60), _day('2026-12-21', 80),
      _day('2026-11-10', 70),
    ]);

    test('builds the periods with data, with the server ids', () async {
      final built = await buildMissingReports(fs, 'd1', const [], now: now);
      final ids = built.map((r) => r.id).toSet();
      expect(ids, {
        'd1_daily_2026-12-21', 'd1_daily_2026-12-16', 'd1_daily_2026-12-15',
        'd1_weekly_2026-12-14', 'd1_monthly_2026-11-01',
      });
      final week = built.firstWhere((r) => r.type == ReportType.weekly);
      expect(week.data['daysWithData'], 2);
      expect(week.data['studyScore'], 50);
      expect(week.startDate, DateTime(2026, 12, 14));
      expect(week.endDate, DateTime(2026, 12, 20));
      expect(built.firstWhere((r) => r.id == 'd1_daily_2026-12-21').data['summary'],
          'day 2026-12-21');
    });

    test('server reports win, and once all exist nothing is read', () async {
      ReportModel saved(String id) => ReportModel(id: id, deviceId: 'd1',
          type: ReportType.daily, startDate: now, endDate: now, generatedAt: now);
      final weekly = await buildMissingReports(
          fs, 'd1', [saved('d1_weekly_2026-12-14')], now: now);
      expect(weekly.map((r) => r.id), isNot(contains('d1_weekly_2026-12-14')));

      final all = [
        for (var d = 15; d <= 21; d++) saved('d1_daily_2026-12-$d'),
        saved('d1_weekly_2026-12-14'), saved('d1_monthly_2026-11-01'),
      ];
      fs.reads = 0;
      expect(await buildMissingReports(fs, 'd1', all, now: now), isEmpty);
      expect(fs.reads, 0);
    });
  });

  group('background alert check', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('sg_ledger'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('first run shows nothing; then only new, un-pushed alerts, once',
        () {
      final ledger = AlertLedger(File('${dir.path}/shown'));
      final old = {'perm_d1_1': <String, dynamic>{'title': 'old'}};
      expect(alertsToShow(old, ledger), isEmpty); // no burst after sign-in

      final next = {
        ...old,
        'battery_d1_2026-12-22': <String, dynamic>{'title': 'Battery low'},
        'device_d2': <String, dynamic>{'title': 'New device', 'pushed': true},
      };
      expect(alertsToShow(next, ledger), ['battery_d1_2026-12-22']);
      expect(alertsToShow(next, ledger), isEmpty); // shown once
    });

    test('ledger keeps only the newest ids', () {
      final ledger = AlertLedger(File('${dir.path}/small'), keep: 3);
      ledger.add(['a', 'b', 'c', 'd']);
      expect(ledger.contains('a'), isFalse);
      expect(ledger.contains('d'), isTrue);
    });
  });
}
