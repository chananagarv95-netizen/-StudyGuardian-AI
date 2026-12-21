import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:shared/services/auth_service.dart';
import 'package:shared/services/firestore_service.dart';
import 'package:shared/services/hive_service.dart';
import 'package:shared/models/device_model.dart';
import 'package:shared/models/family_model.dart';
import 'package:shared/utils/logger.dart';
import '../../data/repositories/auth_repository_impl.dart';
import '../../data/repositories/device_repository_impl.dart';
import '../services/platform_channel_service.dart';
import '../services/work_manager_service.dart';

// ─── Service Providers ───────────────────────────────────────────────────────

final authServiceProvider = Provider<AuthService>((ref) => AuthService());

final firestoreServiceProvider =
    Provider<FirestoreService>((ref) => FirestoreService());

final hiveServiceProvider = Provider<HiveService>((ref) => HiveService());

final platformChannelServiceProvider =
    Provider<PlatformChannelService>((ref) => PlatformChannelService());

final authRepositoryProvider = Provider<AuthRepositoryImpl>((ref) {
  return AuthRepositoryImpl(
    authService: ref.watch(authServiceProvider),
    firestoreService: ref.watch(firestoreServiceProvider),
  );
});

final deviceRepositoryProvider = Provider<DeviceRepositoryImpl>((ref) {
  return DeviceRepositoryImpl(
    firestoreService: ref.watch(firestoreServiceProvider),
  );
});

// ─── Auth ────────────────────────────────────────────────────────────────────

final authStateProvider = StreamProvider<User?>((ref) {
  return ref.watch(authServiceProvider).authStateChanges;
});

// ─── Theme ───────────────────────────────────────────────────────────────────

final themeModeProvider = StateProvider<ThemeMode>((ref) => ThemeMode.dark);

// ─── Pairing state (Hive settings keys) ──────────────────────────────────────

const kDeviceIdKey = 'deviceId';
const kFamilyIdKey = 'familyId';
const kLastSyncKey = 'lastSyncAt';
const kPendingDeviceIdKey = 'pendingDeviceId';
const kPendingFamilyIdKey = 'pendingFamilyId';

/// This device's id once it has joined a family; `null` before pairing.
/// Initialised from Hive and updated by the join screen, so the router
/// reacts immediately.
final pairedDeviceIdProvider = StateProvider<String?>((ref) {
  return ref.watch(hiveServiceProvider).getSettings(kDeviceIdKey) as String?;
});

/// Checks saved pairing before the router asks for monitoring permission.
final pairingReconciliationProvider = FutureProvider<bool>((ref) async {
  final uid = ref.watch(authStateProvider).valueOrNull?.uid;
  final deviceId = ref.watch(pairedDeviceIdProvider);
  if (uid == null || deviceId == null) return true;
  var revoked = false;
  try {
    final device = await ref.read(firestoreServiceProvider).getDevice(deviceId);
    revoked = device == null || device.unpaired;
  } on FirebaseException catch (e) {
    // A missing document is denied by the current device read rule.
    if (e.code == 'permission-denied') {
      revoked = true;
    } else {
      return true;
    }
  } catch (e, st) {
    AppLogger.w('Pairing', 'Could not verify saved pairing: $e');
    AppLogger.e('Pairing', 'Pairing check failed', e, st);
    return true; // Offline and transient failures do not revoke pairing.
  }
  if (!revoked ||
      ref.read(pairedDeviceIdProvider) != deviceId ||
      ref.read(authStateProvider).valueOrNull?.uid != uid) return true;
  try {
    await WorkManagerService.cancelAllSync();
  } catch (e, st) {
    AppLogger.e('Pairing', 'Could not cancel background sync', e, st);
  }
  await ref.read(platformChannelServiceProvider).stopForegroundService();
  final hive = ref.read(hiveServiceProvider);
  await hive.saveSettings(kDeviceIdKey, null);
  await hive.saveSettings(kFamilyIdKey, null);
  await hive.saveSettings(kLastSyncKey, null);
  ref.read(pairedDeviceIdProvider.notifier).state = null;
  return true;
});

/// The family this device belongs to.
final familyProvider = FutureProvider<FamilyModel?>((ref) async {
  if (ref.watch(pairedDeviceIdProvider) == null) return null;
  final familyId =
      ref.watch(hiveServiceProvider).getSettings(kFamilyIdKey) as String?;
  if (familyId == null) return null;
  return ref.watch(firestoreServiceProvider).getFamily(familyId);
});

/// This device's Firestore record (sync mode, last seen).
final deviceProvider = FutureProvider<DeviceModel?>((ref) async {
  final deviceId = ref.watch(pairedDeviceIdProvider);
  if (deviceId == null) return null;
  return ref.watch(firestoreServiceProvider).getDevice(deviceId);
});

// ─── Permissions / native state ──────────────────────────────────────────────

final usagePermissionProvider = FutureProvider<bool>((ref) async {
  return ref.watch(platformChannelServiceProvider).hasUsagePermission();
});

final batteryOptimizationProvider = FutureProvider<bool>((ref) async {
  return ref
      .watch(platformChannelServiceProvider)
      .isBatteryOptimizationDisabled();
});

final foregroundServiceProvider = FutureProvider<bool>((ref) async {
  return ref.watch(platformChannelServiceProvider).isForegroundServiceRunning();
});

final localDeviceStatusProvider =
    FutureProvider<Map<String, dynamic>>((ref) async {
  return ref.watch(platformChannelServiceProvider).getDeviceStatus();
});
