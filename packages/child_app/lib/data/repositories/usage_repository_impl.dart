import 'dart:math';
import 'package:shared/models/app_usage_model.dart';
import 'package:shared/models/app_category.dart';
import 'package:shared/models/daily_usage_model.dart';
import 'package:shared/models/study_analytics_model.dart';
import 'package:shared/services/firestore_service.dart';
import 'package:shared/utils/app_classifier.dart';
import 'package:shared/utils/study_score_calculator.dart';
import 'package:shared/utils/summary_generator.dart';
import 'package:shared/utils/logger.dart';
import '../../core/services/platform_channel_service.dart';
import '../../domain/repositories/usage_repository.dart';

/// Implementation of [UsageRepository] using platform channels and Firestore.
class UsageRepositoryImpl implements UsageRepository {
  final PlatformChannelService _platformService;
  final FirestoreService _firestoreService;

  UsageRepositoryImpl({
    required PlatformChannelService platformService,
    required FirestoreService firestoreService,
  })  : _platformService = platformService,
        _firestoreService = firestoreService;

  @override
  Future<({DailyUsageModel usage, int appSwitchCount})> collectDailyUsage(
      String deviceId, String date,
      {DateTime? pairedAt}) async {
    try {
      // Parse date to get start/end epoch
      final dateTime = DateTime.parse(date);
      final startOfDay = DateTime(dateTime.year, dateTime.month, dateTime.day);
      final endOfDay =
          DateTime(dateTime.year, dateTime.month, dateTime.day + 1);
      final pairing = pairedAt?.toLocal();
      final countingStart = pairing != null &&
              pairing.isAfter(startOfDay) &&
              pairing.isBefore(endOfDay)
          ? pairing
          : startOfDay;

      // Query native UsageStatsManager
      final snapshot = await _platformService.getUsageStats(
        countingStart.millisecondsSinceEpoch,
        endOfDay.millisecondsSinceEpoch,
      );

      // Transform raw usage into AppUsageModel list
      final apps = snapshot.apps
          .map((entry) {
            final packageName = entry['packageName'] as String? ?? '';
            return AppUsageModel(
              packageName: packageName,
              appName: entry['appName'] as String? ?? packageName,
              category: AppClassifier.classifyApp(
                  packageName, entry['appName'] as String? ?? packageName),
              foregroundTime: (entry['foregroundTime'] as num?)?.toInt() ?? 0,
              backgroundTime: (entry['backgroundTime'] as num?)?.toInt() ?? 0,
              openCount: (entry['openCount'] as num?)?.toInt() ?? 0,
              longestSession: (entry['longestSession'] as num?)?.toInt() ?? 0,
            );
          })
          .where((app) => app.foregroundTime > 0)
          .toList();

      // Compute totals
      final totalScreenTime =
          apps.fold<int>(0, (sum, app) => sum + app.foregroundTime);

      final usage = DailyUsageModel(
        deviceId: deviceId,
        date: date,
        totalScreenTime: totalScreenTime,
        unlockCount: snapshot.unlockCount,
        screenOnTime: totalScreenTime,
        screenOffTime: 0,
        apps: apps,
      );

      AppLogger.i(
          'UsageRepo',
          'Collected ${apps.length} apps, '
              '${totalScreenTime}m total screen time for $date');
      return (usage: usage, appSwitchCount: snapshot.appSwitchCount);
    } catch (e, st) {
      AppLogger.e('UsageRepo', 'Failed to collect daily usage', e, st);
      rethrow;
    }
  }

  @override
  StudyAnalyticsModel computeStudyAnalytics(DailyUsageModel usage,
      {required int appSwitchCount}) {
    try {
      final deviceId = usage.deviceId;
      final date = usage.date;

      // Compute per-category time from apps
      int educationTime = 0;
      int entertainmentTime = 0;
      int socialMediaTime = 0;
      int gameTime = 0;
      int longestStudySession = 0;
      final List<String> distractingApps = [];

      for (final app in usage.apps) {
        switch (app.category) {
          case AppCategory.education:
            educationTime += app.foregroundTime;
            if (app.longestSession > longestStudySession) {
              longestStudySession = app.longestSession;
            }
            break;
          case AppCategory.entertainment:
            entertainmentTime += app.foregroundTime;
            break;
          case AppCategory.socialMedia:
            socialMediaTime += app.foregroundTime;
            distractingApps.add(app.appName);
            break;
          case AppCategory.games:
            gameTime += app.foregroundTime;
            distractingApps.add(app.appName);
            break;
          default:
            break;
        }
      }

      // Use shared calculator methods
      final studyScore = StudyScoreCalculator.calculateStudyScore(
        educationTime,
        usage.totalScreenTime,
      );

      // The calculator penalises min(switches * 2, 50) and is tuned for a
      // per-hour rate; a raw daily count (often hundreds) would always cap.
      final switchesPerHour =
          (appSwitchCount / max(usage.totalScreenTime / 60, 1)).round();
      final focusScore = StudyScoreCalculator.calculateFocusScore(
        switchesPerHour,
        socialMediaTime,
        usage.totalScreenTime,
      );

      final distractionScore = StudyScoreCalculator.calculateDistractionScore(
        entertainmentTime,
        socialMediaTime,
        gameTime,
        usage.totalScreenTime,
      );

      final productivityPercent = StudyScoreCalculator.calculateProductivity(
        educationTime,
        entertainmentTime,
        gameTime,
        socialMediaTime,
      );

      final analytics = StudyAnalyticsModel(
        deviceId: deviceId,
        date: date,
        studyScore: studyScore,
        focusScore: focusScore,
        distractionScore: distractionScore,
        productivityPercent: productivityPercent,
        studyHours: educationTime / 60.0,
        entertainmentHours: entertainmentTime / 60.0,
        longestStudySession: longestStudySession,
        mostDistractingApps: distractingApps.take(5).toList(),
        aiSummary: '', // Will be filled after creation via SummaryGenerator
        totalScreenTime: usage.totalScreenTime,
        educationTime: educationTime,
        gameTime: gameTime,
        socialMediaTime: socialMediaTime,
      );

      // Generate summary from both models
      final summary = SummaryGenerator.generateDailySummary(usage, analytics);

      // Return a copy with the summary filled in
      final analyticsWithSummary = analytics.copyWith(aiSummary: summary);

      AppLogger.i(
          'UsageRepo',
          'Computed analytics for $date: '
              'study=${analyticsWithSummary.studyScore}, '
              'focus=${analyticsWithSummary.focusScore}');
      return analyticsWithSummary;
    } catch (e, st) {
      AppLogger.e('UsageRepo', 'Failed to compute study analytics', e, st);
      rethrow;
    }
  }

  @override
  Future<void> syncUsageToFirestore(DailyUsageModel usage) async {
    try {
      await _firestoreService.saveDailyUsage(usage);
      AppLogger.i(
          'UsageRepo', 'Usage synced for ${usage.deviceId}/${usage.date}');
    } catch (e, st) {
      AppLogger.e('UsageRepo', 'Failed to sync usage', e, st);
      rethrow;
    }
  }

  @override
  Future<void> syncAnalyticsToFirestore(StudyAnalyticsModel analytics) async {
    try {
      await _firestoreService.saveStudyAnalytics(analytics);
      AppLogger.i('UsageRepo',
          'Analytics synced for ${analytics.deviceId}/${analytics.date}');
    } catch (e, st) {
      AppLogger.e('UsageRepo', 'Failed to sync analytics', e, st);
      rethrow;
    }
  }
}
