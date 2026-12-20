import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parent_app/core/di/providers.dart';
import 'package:parent_app/core/services/security_service.dart';
import 'package:parent_app/presentation/screens/security/auth_gate_screen.dart';
import 'package:parent_app/presentation/screens/study_analytics/study_analytics_screen.dart';
import 'package:parent_app/presentation/widgets/score_gauge.dart';
import 'package:shared/models/study_analytics_model.dart';
import 'package:shared/services/hive_service.dart';

/// PIN 1234, biometrics off; no Hive or platform channels needed.
class _FakeSecurity extends SecurityService {
  _FakeSecurity() : super(hiveService: HiveService());
  @override
  bool get hasPin => true;
  @override
  bool get isBiometricEnabled => false;
  @override
  bool verifyPin(String pin) => pin == '1234';
}

StudyAnalyticsModel _day(String date, int score, int edu, List<String> apps) =>
    StudyAnalyticsModel(
      deviceId: 'd1', date: date, studyScore: score, focusScore: score,
      distractionScore: 100 - score, productivityPercent: score.toDouble(),
      studyHours: edu / 60, entertainmentHours: 1, longestStudySession: edu,
      mostDistractingApps: apps, aiSummary: '', totalScreenTime: edu * 2,
      educationTime: edu, gameTime: 10, socialMediaTime: 5,
    );

void main() {
  testWidgets('score gauge renders a 0 score (no data yet)', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: ScoreGauge(score: 0, label: 'Study', color: Colors.green)),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('0'), findsOneWidget);
  });

  testWidgets('app lock: wrong PIN refused, right PIN unlocks', (tester) async {
    var unlocked = false;
    await tester.pumpWidget(ProviderScope(
      overrides: [securityServiceProvider.overrideWithValue(_FakeSecurity())],
      child: MaterialApp(
        home: AuthGateScreen(onAuthenticated: () => unlocked = true),
      ),
    ));
    expect(find.byIcon(Icons.close), findsNothing); // lock cannot be dismissed

    await tester.enterText(find.byType(TextField), '0000');
    await tester.tap(find.text('Verify'));
    await tester.pumpAndSettle();
    expect(find.text('Incorrect PIN'), findsOneWidget);
    expect(unlocked, isFalse);

    await tester.enterText(find.byType(TextField), '1234');
    await tester.tap(find.text('Verify'));
    await tester.pump();
    expect(unlocked, isTrue);
  });

  test('week/month analytics: scores averaged, times summed', () {
    expect(aggregateAnalytics(const []), isNull);
    final agg = aggregateAnalytics([
      _day('2026-12-19', 40, 30, ['Game']),
      _day('2026-12-20', 61, 90, ['Game', 'Chat']),
    ])!;
    expect(agg.studyScore, 51); // (40 + 61) / 2 rounded
    expect(agg.educationTime, 120);
    expect(agg.totalScreenTime, 240);
    expect(agg.entertainmentHours, 2);
    expect(agg.longestStudySession, 90);
    expect(agg.mostDistractingApps.first, 'Game');
  });
}
