import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:shared/services/auth_service.dart';
import 'package:shared/services/firestore_service.dart';
import 'package:shared/services/fcm_service.dart';
import 'package:shared/services/hive_service.dart';
import 'package:shared/models/user_model.dart';
import 'package:shared/models/device_model.dart';
import 'package:shared/models/device_status_model.dart';
import 'package:shared/models/daily_usage_model.dart';
import 'package:shared/models/study_analytics_model.dart';
import 'package:shared/models/report_model.dart';
import 'package:shared/models/notification_model.dart';
import 'package:shared/models/family_model.dart';

import '../services/security_service.dart';

// ─── Service Providers ───────────────────────────────────────────────────────

/// Provides the authentication service singleton.
final authServiceProvider = Provider<AuthService>((ref) => AuthService());

/// Provides the Firestore service singleton.
final firestoreServiceProvider =
    Provider<FirestoreService>((ref) => FirestoreService());

/// Provides the FCM service singleton.
final fcmServiceProvider = Provider<FCMService>((ref) => FCMService());

/// Provides the Hive local storage service singleton.
final hiveServiceProvider = Provider<HiveService>((ref) => HiveService());

/// Provides the security service for PIN and biometric authentication.
final securityServiceProvider = Provider<SecurityService>((ref) {
  final hiveService = ref.watch(hiveServiceProvider);
  return SecurityService(hiveService: hiveService);
});

/// Whether a parent PIN has been configured.
final hasPinProvider = Provider<bool>((ref) {
  return ref.watch(securityServiceProvider).hasPin;
});

/// Whether biometric authentication is enabled.
final isBiometricEnabledProvider = Provider<bool>((ref) {
  return ref.watch(securityServiceProvider).isBiometricEnabled;
});

// ─── Auth Providers ──────────────────────────────────────────────────────────

/// Streams the Firebase auth state (null when signed out).
final authStateProvider = StreamProvider<User?>((ref) {
  final authService = ref.watch(authServiceProvider);
  return authService.authStateChanges;
});

/// Fetches the current user's profile document from Firestore.
final currentUserProvider = StreamProvider<UserModel?>((ref) {
  final uid = ref.watch(authStateProvider).valueOrNull?.uid;
  if (uid == null) return Stream.value(null);
  return ref.watch(firestoreServiceProvider).streamUser(uid);
});

/// False until the parent passes the PIN / biometric gate in this session.
/// Only consulted when a PIN is set.
final appUnlockedProvider = StateProvider<bool>((ref) => false);

// ─── Selection Providers ─────────────────────────────────────────────────────

/// Currently selected child device ID for monitoring.
final selectedDeviceIdProvider = StateProvider<String?>((ref) => null);

/// Theme mode for the app (defaults to dark).
final themeModeProvider = StateProvider<ThemeMode>((ref) => ThemeMode.dark);

/// The current parent's role within their family.
/// Returns null if the user is not loaded or is not a parent.
final currentParentRoleProvider = Provider<ParentRole?>((ref) {
  final user = ref.watch(currentUserProvider).valueOrNull;
  if (user == null || !user.isParent) return null;
  return user.parentRole;
});

// ─── Family & Device Providers ───────────────────────────────────────────────

/// Streams the current user's family (live, so a newly created family or a
/// child joining shows up without a restart).
final familyProvider = StreamProvider<FamilyModel?>((ref) {
  final uid = ref.watch(authStateProvider).valueOrNull?.uid;
  if (uid == null) return Stream.value(null);
  return ref.watch(firestoreServiceProvider).streamFamilyForParent(uid);
});

/// Streams every device of the family, unpaired ones included (kept for
/// their history).
final allDevicesProvider = StreamProvider<List<DeviceModel>>((ref) {
  final family = ref.watch(familyProvider).valueOrNull;
  if (family == null) return Stream.value(const []);
  return ref.watch(firestoreServiceProvider).streamDevicesByFamily(family.id);
});

/// Paired (live) child devices. Keeps the AsyncValue shape of the stream.
final devicesProvider = Provider<AsyncValue<List<DeviceModel>>>((ref) =>
    ref.watch(allDevicesProvider).whenData(
        (all) => all.where((d) => !d.unpaired).toList()));

/// Unpaired devices whose history can still be viewed (read-only).
final archivedDevicesProvider = Provider<List<DeviceModel>>((ref) =>
    (ref.watch(allDevicesProvider).valueOrNull ?? const [])
        .where((d) => d.unpaired)
        .toList());

/// The selected device, or the first paired device. An archived device may
/// be selected explicitly to browse its history.
final activeDeviceProvider = Provider<String?>((ref) {
  final selected = ref.watch(selectedDeviceIdProvider);
  final all = ref.watch(allDevicesProvider).valueOrNull ?? const [];
  // A stale selection (record gone) falls back to the first paired device.
  if (selected != null && all.any((d) => d.id == selected)) return selected;
  return all.where((d) => !d.unpaired).firstOrNull?.id;
});

/// The [DeviceModel] for [activeDeviceProvider].
final activeDeviceModelProvider = Provider<DeviceModel?>((ref) {
  final id = ref.watch(activeDeviceProvider);
  final all = ref.watch(allDevicesProvider).valueOrNull ?? const [];
  return all.where((d) => d.id == id).firstOrNull;
});

/// Whether the signed-in parent is the family's primary parent (the only
/// one the rules let administer devices, codes and the family).
final isPrimaryParentProvider = Provider<bool>((ref) {
  final uid = ref.watch(authStateProvider).valueOrNull?.uid;
  final family = ref.watch(familyProvider).valueOrNull;
  return uid != null && family != null && family.primaryParentId == uid;
});

// ─── Real-time Data Providers ────────────────────────────────────────────────

/// Streams the real-time status of one device.
final deviceStatusByIdProvider =
    StreamProvider.family<DeviceStatusModel?, String>((ref, deviceId) {
  return ref.watch(firestoreServiceProvider).streamDeviceStatus(deviceId);
});

/// Streams the selected device's real-time status.
final deviceStatusStreamProvider =
    StreamProvider<DeviceStatusModel?>((ref) {
  final deviceId = ref.watch(activeDeviceProvider);
  if (deviceId == null) return Stream.value(null);
  return ref.watch(firestoreServiceProvider).streamDeviceStatus(deviceId);
});

/// Streams notifications for the family.
final notificationStreamProvider =
    StreamProvider<List<NotificationModel>>((ref) {
  final family = ref.watch(familyProvider).valueOrNull;
  if (family == null) return Stream.value([]);

  final firestoreService = ref.watch(firestoreServiceProvider);
  return firestoreService.streamNotifications(family.id);
});

/// Count of unread notifications.
final unreadCountProvider = Provider<int>((ref) {
  final notifications = ref.watch(notificationStreamProvider).valueOrNull ?? [];
  return notifications.where((n) => !n.read).length;
});

// ─── Usage & Analytics Providers ─────────────────────────────────────────────

/// Streams one day's usage for the selected device (`date` is yyyy-MM-dd).
final dailyUsageProvider =
    StreamProvider.family<DailyUsageModel?, String>((ref, date) {
  final deviceId = ref.watch(activeDeviceProvider);
  if (deviceId == null) return Stream.value(null);
  return ref.watch(firestoreServiceProvider).streamDailyUsage(deviceId, date);
});

/// Fetches usage for a date range.
final usageRangeProvider = FutureProvider.family<List<DailyUsageModel>,
    ({String startDate, String endDate})>((ref, range) async {
  final deviceId = ref.watch(activeDeviceProvider);
  if (deviceId == null) return [];

  final firestoreService = ref.watch(firestoreServiceProvider);
  return firestoreService.getUsageForDateRange(
      deviceId, range.startDate, range.endDate);
});

/// Streams one day's study analytics for the selected device.
final studyAnalyticsProvider =
    StreamProvider.family<StudyAnalyticsModel?, String>((ref, date) {
  final deviceId = ref.watch(activeDeviceProvider);
  if (deviceId == null) return Stream.value(null);
  return ref.watch(firestoreServiceProvider).streamDailyAnalytics(deviceId, date);
});

/// Study analytics for a date range (used by the week/month views).
final analyticsRangeProvider = FutureProvider.family<List<StudyAnalyticsModel>,
    ({String startDate, String endDate})>((ref, range) async {
  final deviceId = ref.watch(activeDeviceProvider);
  if (deviceId == null) return [];
  return ref.watch(firestoreServiceProvider)
      .getAnalyticsForDateRange(deviceId, range.startDate, range.endDate);
});

/// Fetches reports for the selected device.
final reportsProvider =
    FutureProvider.family<List<ReportModel>, ReportType>((ref, type) async {
  final deviceId = ref.watch(activeDeviceProvider);
  if (deviceId == null) return [];

  final firestoreService = ref.watch(firestoreServiceProvider);
  return firestoreService.getReportsByType(deviceId, type);
});

/// Fetches all reports for selected device.
final allReportsProvider = FutureProvider<List<ReportModel>>((ref) async {
  final deviceId = ref.watch(activeDeviceProvider);
  if (deviceId == null) return [];

  final firestoreService = ref.watch(firestoreServiceProvider);
  return firestoreService.getReportsByDevice(deviceId);
});
