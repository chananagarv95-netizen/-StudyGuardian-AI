import 'dart:async';

import 'package:permission_handler/permission_handler.dart';
import 'package:shared/models/performance_mode.dart';
import 'package:shared/services/firestore_service.dart';
import 'package:shared/services/hive_service.dart';
import 'package:shared/utils/logger.dart';

import '../../data/repositories/sync_repository_impl.dart';
import '../di/providers.dart';
import 'permission_revoked_handler.dart';
import 'platform_channel_service.dart';
import 'work_manager_service.dart';

/// Starts and runs monitoring for a paired device while the app is open:
/// the persistent notification, an immediate sync, the WorkManager schedule
/// (following the parent's sync mode) and the permission watchdog.
class MonitoringController {
  static const _tag = 'Monitoring';

  final String deviceId;
  final PlatformChannelService _platform;
  final FirestoreService _firestore;
  final HiveService _hive;
  final void Function() onChanged;

  /// Called after this device was unpaired by the parent and local pairing
  /// state has been cleared.
  final void Function() onUnpaired;
  late final SyncRepositoryImpl _sync = SyncRepositoryImpl(
      firestoreService: _firestore, platformService: _platform);

  PerformanceMode? _mode;
  Timer? _liveTimer;
  PermissionRevokedHandler? _permissionWatch;
  bool _syncing = false;
  bool _unpaired = false;

  /// Error text of the last failed sync, or `null` if it succeeded.
  String? lastError;

  MonitoringController({
    required this.deviceId,
    required PlatformChannelService platform,
    required FirestoreService firestore,
    required HiveService hive,
    required this.onChanged,
    required this.onUnpaired,
  })  : _platform = platform,
        _firestore = firestore,
        _hive = hive;

  bool get isSyncing => _syncing;

  DateTime? get lastSyncAt =>
      DateTime.tryParse(_hive.getSettings(kLastSyncKey) as String? ?? '');

  Future<void> start() async {
    // Android 13+ hides the foreground-service notification without this.
    await Permission.notification.request();
    await _platform.startForegroundService();
    onChanged();
    await syncNow();
    if (!_unpaired) await _startPermissionWatch();
  }

  /// Syncs once, then aligns the background schedule with the parent's mode.
  Future<void> syncNow() async {
    if (_syncing || _unpaired) return;
    _syncing = true;
    onChanged();
    try {
      final mode = await _sync.runFullSync(deviceId);
      lastError = null;
      await _hive.saveSettings(kLastSyncKey, DateTime.now().toIso8601String());
      if (mode != _mode) _applyMode(mode);
    } on DeviceUnpairedException {
      await _unpair();
      return;
    } on SyncSkippedException {
      lastError =
          'Usage collection skipped while the screen is off and battery is low';
      if (_mode == null) _applyMode(PerformanceMode.balanced);
    } catch (e, st) {
      lastError = e.toString();
      AppLogger.e(_tag, 'Sync failed', e, st);
      // First run failed: still schedule background retries.
      if (_mode == null) _applyMode(PerformanceMode.balanced);
    } finally {
      _syncing = false;
      onChanged();
    }
  }

  void _applyMode(PerformanceMode mode) {
    _mode = mode;
    WorkManagerService.registerPeriodicSync(deviceId: deviceId, mode: mode);
    // WorkManager cannot run more often than every 15 minutes, so live
    // mode's 3-minute cadence only holds while this app is open.
    _liveTimer?.cancel();
    _liveTimer = mode == PerformanceMode.live
        ? Timer.periodic(mode.syncInterval, (_) => syncNow())
        : null;
  }

  Future<void> _startPermissionWatch() async {
    final familyId = _hive.getSettings(kFamilyIdKey) as String?;
    if (familyId == null) return;
    final device = await _firestore.getDevice(deviceId).catchError((_) => null);
    _permissionWatch = PermissionRevokedHandler(
      platformService: _platform,
      firestoreService: _firestore,
      familyId: familyId,
      deviceId: deviceId,
      deviceName: device?.deviceName ?? 'Child device',
    )..startMonitoring();
  }

  Future<void> _unpair() async {
    AppLogger.w(_tag, 'Device was unpaired by the parent');
    _unpaired = true;
    dispose();
    try {
      await WorkManagerService.cancelAllSync();
    } catch (e, st) {
      AppLogger.e(_tag, 'Could not cancel background sync', e, st);
    }
    await _platform.stopForegroundService();
    await _hive.saveSettings(kDeviceIdKey, null);
    await _hive.saveSettings(kFamilyIdKey, null);
    await _hive.saveSettings(kLastSyncKey, null);
    onUnpaired();
  }

  void dispose() {
    _liveTimer?.cancel();
    _permissionWatch?.dispose();
  }
}
