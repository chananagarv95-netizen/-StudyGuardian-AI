import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared/models/device_model.dart';
import 'package:shared/models/performance_mode.dart';
import 'package:shared/services/firestore_service.dart';
import 'package:shared/utils/alert_ledger.dart';
import 'package:shared/utils/logger.dart';
import '../../core/services/platform_channel_service.dart';
import '../../domain/repositories/sync_repository.dart';
import 'usage_repository_impl.dart';
import 'package:shared/models/device_status_model.dart';

/// Implementation of [SyncRepository] backed by Firestore.
///
/// Includes battery-saving optimizations:
/// - **Change detection**: Skips syncing device status when it hasn't changed.
/// - **Idle skip**: Skips full sync when the screen is off and battery is low.
class SyncRepositoryImpl implements SyncRepository {
  final FirestoreService _firestoreService;
  final PlatformChannelService _platformService;

  /// Hash of the last synced device status to detect changes.
  String? _lastStatusHash;

  SyncRepositoryImpl({
    required FirestoreService firestoreService,
    required PlatformChannelService platformService,
  })  : _firestoreService = firestoreService,
        _platformService = platformService;

  /// Creates a simple hash of device status to detect changes.
  String _statusHash(Map<String, dynamic> statusMap) {
    final key = '${statusMap['battery']}_'
        '${statusMap['isCharging']}_'
        '${statusMap['foregroundApp']}_'
        '${statusMap['wifiConnected']}_'
        '${statusMap['screenOn']}';
    return key;
  }

  @override
  Future<PerformanceMode> runFullSync(String deviceId) async {
    final device = await _loadDeviceOrThrowUnpaired(deviceId);
    try {
      AppLogger.i('SyncRepo', 'Starting full sync for device $deviceId');
      final status = await _platformService.getDeviceStatus();
      await _syncStatus(device, status);
      if (status['screenOn'] == false &&
          ((status['battery'] as num?)?.toInt() ?? 100) < 15) {
        AppLogger.d('SyncRepo', 'Skipping usage collection on low battery');
        throw const SyncSkippedException();
      }

      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      // First sync after midnight (or after days offline): finish the days
      // since the last complete collection too, so reports are complete.
      // Capped at a week; Android keeps usage events for roughly that long.
      final first = device.createdAt.toLocal();
      final collected = device.lastCollectedDate;
      var day = collected == null
          ? DateTime(first.year, first.month, first.day)
          : DateTime.parse(collected);
      final weekAgo = DateTime(today.year, today.month, today.day - 6);
      if (day.isBefore(weekAgo)) day = weekAgo;
      for (;
          day.isBefore(today);
          day = DateTime(day.year, day.month, day.day + 1)) {
        await _syncDay(device, _dateKey(day));
      }
      await _syncDay(device, _dateKey(today));
      await _firestoreService.updateOnlineStatus(deviceId, true);
      AppLogger.i('SyncRepo', 'Full sync completed for device $deviceId');
    } on FirebaseException catch (e) {
      if (e.code == 'permission-denied') {
        await _checkRevocation(deviceId);
      }
      rethrow;
    }
    return _effectiveMode(device);
  }

  String _dateKey(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  Future<void> _syncDay(DeviceModel device, String dateKey) async {
    final usageRepo = UsageRepositoryImpl(
      platformService: _platformService,
      firestoreService: _firestoreService,
    );
    final collected = await usageRepo.collectDailyUsage(device.id, dateKey,
        pairedAt: device.createdAt);
    if (dateKey != _dateKey(DateTime.now())) {
      final previous =
          await _firestoreService.getDailyUsage(device.id, dateKey);
      if (previous != null &&
          previous.totalScreenTime > 0 &&
          collected.usage.totalScreenTime == 0) {
        // Android has expired that day's events: keep what was saved and
        // move on (throwing here would block every later sync on this day).
        AppLogger.w('SyncRepo', 'Keeping saved usage for $dateKey (no events left)');
        await _firestoreService.markCollected(device.id, dateKey);
        return;
      }
    }
    await usageRepo.syncUsageToFirestore(collected.usage);
    final analytics = usageRepo.computeStudyAnalytics(
      collected.usage,
      appSwitchCount: collected.appSwitchCount,
    );
    await usageRepo.syncAnalyticsToFirestore(analytics);
    await _firestoreService.markCollected(device.id, dateKey);
    // Catch-up days are history, not something to warn about now.
    if (dateKey == _dateKey(DateTime.now()) &&
        analytics.distractionScore > distractionThreshold) {
      await _raiseOnce(
          FirestoreService.distractionAlertId(device.id, dateKey),
          () => _firestoreService.raiseDistraction(
              device, analytics.distractionScore, dateKey));
    }
  }

  /// Alert thresholds; the rules and Cloud Functions use the same values.
  static const lowBatteryThreshold = 15;
  static const distractionThreshold = 70;

  /// Raises a free-plan alert once. Its fixed id already stops repeats; the
  /// ledger also saves the refused write on every later sync that day.
  Future<void> _raiseOnce(String id, Future<bool> Function() raise) async {
    try {
      final ledger = await AlertLedger.open('raised_alerts');
      if (ledger.contains(id)) return;
      await raise();
      ledger.add([id]);
    } catch (e) {
      AppLogger.w('SyncRepo', 'Alert $id not raised: $e');
    }
  }

  Future<void> _checkRevocation(String deviceId) async {
    try {
      final device = await _firestoreService.getDevice(deviceId);
      if (device == null || device.unpaired)
        throw const DeviceUnpairedException();
      final family = await _firestoreService.getFamily(device.familyId);
      if (family == null) throw const DeviceUnpairedException();
    } on FirebaseException catch (e) {
      if (e.code == 'permission-denied') throw const DeviceUnpairedException();
      rethrow;
    }
  }

  /// The device record, or [DeviceUnpairedException] when the parent removed
  /// it (a deleted device reads as missing or, via the rules, as denied).
  Future<DeviceModel> _loadDeviceOrThrowUnpaired(String deviceId) async {
    try {
      final device = await _firestoreService.getDevice(deviceId);
      if (device == null || device.unpaired) {
        throw const DeviceUnpairedException();
      }
      return device;
    } on FirebaseException catch (e) {
      if (e.code == 'permission-denied') throw const DeviceUnpairedException();
      rethrow;
    }
  }

  /// The parent-selected mode; an expired live mode counts as balanced.
  PerformanceMode _effectiveMode(DeviceModel device) {
    final expires = device.liveModeExpiresAt;
    if (device.performanceMode == PerformanceMode.live &&
        expires != null &&
        expires.isBefore(DateTime.now())) {
      return PerformanceMode.balanced;
    }
    return device.performanceMode;
  }

  Future<void> _syncStatus(
      DeviceModel device, Map<String, dynamic> statusMap) async {
    final deviceId = device.id;
    if (statusMap.isEmpty) return;
    final currentHash = _statusHash(statusMap);
    if (currentHash == _lastStatusHash) {
      AppLogger.d('SyncRepo', 'Device status unchanged, skipping upload');
      return;
    }
    await _firestoreService.updateDeviceStatus(DeviceStatusModel(
      deviceId: deviceId,
      battery: (statusMap['battery'] as num?)?.toInt() ?? 0,
      isCharging: statusMap['isCharging'] as bool? ?? false,
      batteryHealth: statusMap['batteryHealth'] as String? ?? 'unknown',
      temperature: (statusMap['temperature'] as num?)?.toDouble() ?? 0.0,
      wifiConnected: statusMap['wifiConnected'] as bool? ?? false,
      wifiSSID: statusMap['wifiSSID'] as String? ?? '',
      networkType: statusMap['networkType'] as String? ?? 'none',
      storageUsed: (statusMap['storageUsed'] as num?)?.toInt() ?? 0,
      storageTotal: (statusMap['storageTotal'] as num?)?.toInt() ?? 0,
      ramUsed: (statusMap['ramUsed'] as num?)?.toInt() ?? 0,
      ramTotal: (statusMap['ramTotal'] as num?)?.toInt() ?? 0,
      foregroundApp: statusMap['foregroundApp'] as String? ?? '',
      screenOn: statusMap['screenOn'] as bool? ?? false,
      deviceUptime: (statusMap['deviceUptime'] as num?)?.toInt() ?? 0,
      signalStrength: (statusMap['signalStrength'] as num?)?.toInt() ?? 0,
      updatedAt: DateTime.now(),
    ));
    _lastStatusHash = currentHash;

    final battery = (statusMap['battery'] as num?)?.toInt();
    if (battery != null &&
        battery < lowBatteryThreshold &&
        statusMap['isCharging'] != true) {
      final day = _dateKey(DateTime.now());
      await _raiseOnce(FirestoreService.batteryLowAlertId(deviceId, day),
          () => _firestoreService.raiseBatteryLow(device, battery, day));
    }
  }
}

/// The parent unpaired this device (its record is gone or no longer ours).
class DeviceUnpairedException implements Exception {
  const DeviceUnpairedException();
}

class SyncSkippedException implements Exception {
  const SyncSkippedException();
}
