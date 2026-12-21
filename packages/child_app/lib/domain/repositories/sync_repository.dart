import 'package:shared/models/performance_mode.dart';

/// Repository contract for syncing this device's data to Firestore.
abstract class SyncRepository {
  /// Uploads device status, today's usage and analytics for [deviceId] and
  /// returns the sync mode the parent has chosen for this device.
  ///
  /// Throws on failure; the caller (WorkManager / the app) retries later.
  /// Firestore's offline cache keeps writes made while offline.
  Future<PerformanceMode> runFullSync(String deviceId);
}
