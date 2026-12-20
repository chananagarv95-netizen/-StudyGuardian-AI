import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:shared/services/auth_service.dart';
import 'package:shared/services/firestore_service.dart';
import 'package:shared/services/hive_service.dart';
import 'package:shared/models/device_model.dart';
import 'package:shared/models/family_model.dart';
import '../../data/repositories/auth_repository_impl.dart';
import '../../data/repositories/device_repository_impl.dart';
import '../services/platform_channel_service.dart';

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

/// This device's id once it has joined a family; `null` before pairing.
/// Initialised from Hive and updated by the join screen, so the router
/// reacts immediately.
final pairedDeviceIdProvider = StateProvider<String?>((ref) {
  return ref.watch(hiveServiceProvider).getSettings(kDeviceIdKey) as String?;
});

/// The family this device belongs to.
final familyProvider = FutureProvider<FamilyModel?>((ref) async {
  final uid = ref.watch(authStateProvider).valueOrNull?.uid;
  if (uid == null) return null;
  final families =
      await ref.watch(firestoreServiceProvider).getFamiliesForChild(uid);
  return families.isEmpty ? null : families.first;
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
  return ref.watch(platformChannelServiceProvider).isBatteryOptimizationDisabled();
});

final foregroundServiceProvider = FutureProvider<bool>((ref) async {
  return ref.watch(platformChannelServiceProvider).isForegroundServiceRunning();
});

final localDeviceStatusProvider =
    FutureProvider<Map<String, dynamic>>((ref) async {
  return ref.watch(platformChannelServiceProvider).getDeviceStatus();
});
