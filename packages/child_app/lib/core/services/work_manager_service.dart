import 'package:workmanager/workmanager.dart';
import 'package:shared/models/performance_mode.dart';
import 'package:shared/services/firestore_service.dart';
import 'package:shared/utils/logger.dart';

import '../../data/repositories/sync_repository_impl.dart';
import 'platform_channel_service.dart';

/// Schedules and runs the background sync.
///
/// The device id and the registered mode travel in the task's inputData so
/// the background isolate never has to open Hive (Hive boxes must not be
/// opened by two isolates at once).
class WorkManagerService {
  static const String _tag = 'WorkManager';

  static const String syncTaskName = 'com.studyguardian.child.sync';
  static const String immediateSyncTaskName =
      'com.studyguardian.child.immediateSync';

  /// Android never runs periodic work more often than this.
  static const Duration minPeriodic = Duration(minutes: 15);

  /// Registers (or updates) the periodic sync for [deviceId].
  ///
  /// [PerformanceMode.live] asks for 3 minutes but WorkManager's floor is 15;
  /// faster syncing in live mode happens only while the app is open (see
  /// MonitoringController).
  static Future<void> registerPeriodicSync({
    required String deviceId,
    PerformanceMode mode = PerformanceMode.balanced,
  }) async {
    final frequency =
        mode.syncInterval < minPeriodic ? minPeriodic : mode.syncInterval;
    try {
      await Workmanager().registerPeriodicTask(
        syncTaskName,
        syncTaskName,
        frequency: frequency,
        inputData: {'deviceId': deviceId, 'mode': mode.name},
        constraints: Constraints(networkType: NetworkType.connected),
        existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
        backoffPolicy: BackoffPolicy.exponential,
        backoffPolicyDelay: const Duration(minutes: 1),
        tag: 'studyguardian_sync',
      );
      AppLogger.i(_tag,
          'Periodic sync registered (${mode.displayName}, every ${frequency.inMinutes} min)');
    } catch (e, st) {
      AppLogger.e(_tag, 'Failed to register periodic sync', e, st);
    }
  }

  /// Runs one sync as soon as the network allows.
  static Future<void> triggerImmediateSync(String deviceId) async {
    try {
      await Workmanager().registerOneOffTask(
        immediateSyncTaskName,
        immediateSyncTaskName,
        inputData: {'deviceId': deviceId},
        constraints: Constraints(networkType: NetworkType.connected),
        tag: 'studyguardian_immediate',
      );
    } catch (e, st) {
      AppLogger.e(_tag, 'Failed to trigger immediate sync', e, st);
    }
  }

  /// Cancels all registered sync tasks.
  static Future<void> cancelAllSync() async {
    await Workmanager().cancelByTag('studyguardian_sync');
    await Workmanager().cancelByTag('studyguardian_immediate');
  }

  /// Background entry point, called from `callbackDispatcher` in main.dart.
  /// Returns `false` on failure so WorkManager retries with backoff.
  static Future<bool> handleBackgroundTask(
    String taskName,
    Map<String, dynamic>? inputData,
  ) async {
    final deviceId = inputData?['deviceId'] as String?;
    if (deviceId == null) {
      AppLogger.w(_tag, '$taskName has no deviceId; nothing to sync');
      return true;
    }
    try {
      final mode = await SyncRepositoryImpl(
        firestoreService: FirestoreService(),
        platformService: PlatformChannelService(),
      ).runFullSync(deviceId);

      // Follow the parent's choice of sync mode.
      final registered = inputData?['mode'] as String?;
      if (taskName == syncTaskName && registered != mode.name) {
        await registerPeriodicSync(deviceId: deviceId, mode: mode);
      }
      return true;
    } on DeviceUnpairedException {
      // Stop syncing; Hive is cleared next time the app opens (the
      // background isolate must not write Hive).
      AppLogger.w(_tag, 'Device was unpaired by the parent; stopping sync');
      await PlatformChannelService().stopForegroundService();
      await cancelAllSync();
      return true;
    } catch (e, st) {
      AppLogger.e(_tag, 'Background sync failed', e, st);
      return false;
    }
  }
}
