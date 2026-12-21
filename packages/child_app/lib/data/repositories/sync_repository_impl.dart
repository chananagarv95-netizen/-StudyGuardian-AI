import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared/models/device_model.dart';
import 'package:shared/models/performance_mode.dart';
import 'package:shared/services/firestore_service.dart';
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

  /// Returns `true` if the sync should be skipped to save battery.
  Future<bool> _shouldSkipSync() async {
    try {
      final status = await _platformService.getDeviceStatus();
      final screenOn = status['screenOn'] as bool? ?? true;
      final battery = (status['battery'] as num?)?.toInt() ?? 100;

      // Skip sync if screen is off AND battery is below 15%
      if (!screenOn && battery < 15) {
        AppLogger.d('SyncRepo', 'Skipping sync — screen off, battery $battery%');
        return true;
      }
      return false;
    } catch (_) {
      return false;
    }
  }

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
    // Battery optimization: skip if idle and battery low
    if (!await _shouldSkipSync()) {
      AppLogger.i('SyncRepo', 'Starting full sync for device $deviceId');
      await _syncStatus(deviceId);

      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      // First sync after midnight (or after days offline): finish the days
      // since the last sync too, so their usage and reports are complete.
      // Capped at a week; Android keeps usage events for roughly that long.
      final last = device.lastSeen;
      var day = DateTime(last.year, last.month, last.day);
      final weekAgo = today.subtract(const Duration(days: 7));
      if (day.isBefore(weekAgo)) day = weekAgo;
      for (; day.isBefore(today); day = day.add(const Duration(days: 1))) {
        await _syncDay(deviceId, _dateKey(day));
      }
      await _syncDay(deviceId, _dateKey(today));
      await _firestoreService.updateOnlineStatus(deviceId, true);
      AppLogger.i('SyncRepo', 'Full sync completed for device $deviceId');
    }
    return _effectiveMode(device);
  }

  String _dateKey(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  Future<void> _syncDay(String deviceId, String dateKey) async {
    final usageRepo = UsageRepositoryImpl(
      platformService: _platformService,
      firestoreService: _firestoreService,
    );
    final collected = await usageRepo.collectDailyUsage(deviceId, dateKey);
    await usageRepo.syncUsageToFirestore(collected.usage);
    await usageRepo.syncAnalyticsToFirestore(usageRepo.computeStudyAnalytics(
      collected.usage,
      appSwitchCount: collected.appSwitchCount,
    ));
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

  Future<void> _syncStatus(String deviceId) async {
    final statusMap = await _platformService.getDeviceStatus();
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
  }
}

/// The parent unpaired this device (its record is gone or no longer ours).
class DeviceUnpairedException implements Exception {
  const DeviceUnpairedException();
}
