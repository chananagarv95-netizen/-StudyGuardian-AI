/// Firestore database service for StudyGuardian AI.
///
/// Provides complete CRUD operations for every Firestore collection
/// used by the application: users, families, devices, device_status,
/// daily_usage, study_analytics, reports, and notifications.
library;

import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/user_model.dart';
import '../models/family_model.dart';
import '../models/device_model.dart';
import '../models/device_status_model.dart';
import '../models/daily_usage_model.dart';
import '../models/study_analytics_model.dart';
import '../models/report_model.dart';
import '../models/notification_model.dart';
import '../utils/logger.dart';

/// Service layer for all Firestore database operations.
class FirestoreService {
  /// Firestore instance used by this service.
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  // ===========================================================================
  // Users
  // ===========================================================================

  /// Creates or overwrites a user document at `users/{user.id}`.
  Future<void> createUser(UserModel user) async {
    try {
      await _db.collection('users').doc(user.id).set(user.toFirestore());
      AppLogger.i('Firestore', 'User created: ${user.id}');
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to create user ${user.id}',
          e, stackTrace);
      rethrow;
    }
  }

  /// Fetches the user document for [userId].
  ///
  /// Returns `null` if the document does not exist.
  Future<UserModel?> getUser(String userId) async {
    try {
      final doc = await _db.collection('users').doc(userId).get();
      if (!doc.exists || doc.data() == null) return null;
      return UserModel.fromFirestore(doc);
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to get user $userId',
          e, stackTrace);
      rethrow;
    }
  }

  /// Streams the user document for [userId] (`null` until it exists).
  Stream<UserModel?> streamUser(String userId) {
    return _db.collection('users').doc(userId).snapshots().map(
        (s) => s.exists ? UserModel.fromFirestore(s) : null);
  }

  /// Updates specific fields on the user document for [userId].
  Future<void> updateUser(String userId, Map<String, dynamic> data) async {
    try {
      await _db.collection('users').doc(userId).update(data);
      AppLogger.i('Firestore', 'User updated: $userId');
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to update user $userId',
          e, stackTrace);
      rethrow;
    }
  }

  // ===========================================================================
  // Families
  // ===========================================================================

  /// Creates a family document at `families/{family.id}` together with its
  /// lookup document `pairing_codes/{family.pairingCode}`.
  ///
  /// The lookup document is what lets a child device that is not yet a
  /// family member turn a typed code into a family id (security rules allow
  /// `get` on a single code but never listing them).
  Future<void> createFamily(FamilyModel family) async {
    try {
      final batch = _db.batch();
      batch.set(_db.collection('families').doc(family.id), family.toFirestore());
      batch.set(_db.collection('pairing_codes').doc(family.pairingCode), {
        'familyId': family.id,
        'createdBy': family.primaryParentId,
        'createdAt': FieldValue.serverTimestamp(),
      });
      await batch.commit();
      AppLogger.i('Firestore', 'Family created: ${family.id}');
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to create family ${family.id}',
          e, stackTrace);
      rethrow;
    }
  }

  /// A fresh 6-character pairing code from an unambiguous alphabet.
  static String newPairingCode() {
    const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final rng = Random.secure();
    return List.generate(6, (_) => chars[rng.nextInt(chars.length)]).join();
  }

  /// Adds [childId] to the family whose pairing code is [code].
  ///
  /// Returns the family id, or `null` when the code does not exist.
  Future<String?> joinFamilyByCode(String code, String childId) async {
    try {
      final codeDoc =
          await _db.collection('pairing_codes').doc(code.toUpperCase()).get();
      final familyId = codeDoc.data()?['familyId'] as String?;
      if (familyId == null) return null;
      // An earlier join may have committed before the app stopped (device
      // not yet registered): resume instead of writing the marker again.
      final mine = await _db
          .collection('families')
          .where('childIds', arrayContains: childId)
          .get(const GetOptions(source: Source.server));
      if (mine.docs.any((d) => d.id == familyId)) return familyId;
      // The joins/{uid} marker and the childIds update must be one write:
      // the security rules accept the join only together with a newly
      // created marker under the family's current code.
      final batch = _db.batch();
      batch.set(codeDoc.reference.collection('joins').doc(childId), {
        'joinedAt': FieldValue.serverTimestamp(),
      });
      batch.update(_db.collection('families').doc(familyId), {
        'childIds': FieldValue.arrayUnion([childId]),
      });
      await batch.commit();
      return familyId;
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to join family by code', e, stackTrace);
      rethrow;
    }
  }

  /// Streams the first family in which [userId] is a parent (or `null`).
  Stream<FamilyModel?> streamFamilyForParent(String userId) {
    return _db
        .collection('families')
        .where('parentIds', arrayContains: userId)
        .limit(1)
        // Metadata events are needed so the server acknowledgement of a
        // just-created family is delivered (it may change nothing else).
        .snapshots(includeMetadataChanges: true)
        // Skip locally-pending snapshots: right after the parent creates the
        // family, the cache emits it before the server has it, and queries
        // gated on membership (devices, notifications) were then rejected
        // with PERMISSION_DENIED (seen on the emulator).
        .where((s) => !s.metadata.hasPendingWrites)
        .map((s) => s.docs.isEmpty ? null : FamilyModel.fromFirestore(s.docs.first))
        .distinct((a, b) =>
            a?.id == b?.id &&
            a?.pairingCode == b?.pairingCode &&
            a?.childIds.join(',') == b?.childIds.join(','));
  }

  /// Streams every device registered to [familyId], including unpaired ones
  /// (kept for their history). A record that fails to decode is skipped so
  /// one malformed row cannot hide the rest.
  Stream<List<DeviceModel>> streamDevicesByFamily(String familyId) {
    return _db
        .collection('devices')
        .where('familyId', isEqualTo: familyId)
        .snapshots()
        .map((s) => s.docs.expand((d) {
              try {
                return [DeviceModel.fromFirestore(d)];
              } catch (e) {
                AppLogger.w('Firestore', 'Skipping malformed device ${d.id}: $e');
                return const <DeviceModel>[];
              }
            }).toList());
  }

  /// Unpairs [device] and revokes its child's access in one write:
  /// - every active device of that child in the family is marked unpaired
  ///   (records are kept so parents keep the history),
  /// - the child is removed from the family,
  /// - the family's pairing code is rotated, so the removed child cannot
  ///   rejoin with the old code; pairing again needs the new code.
  Future<void> unpairDevice(DeviceModel device) async {
    final family = await getFamily(device.familyId);
    if (family == null) throw StateError('Family ${device.familyId} not found');
    final siblings = await _db
        .collection('devices')
        .where('familyId', isEqualTo: device.familyId)
        .get();
    for (var attempt = 0;; attempt++) {
      final code = newPairingCode();
      final batch = _db.batch();
      for (final d in siblings.docs) {
        final data = d.data();
        if (data['userId'] == device.userId && data['unpaired'] != true) {
          batch.update(d.reference, {'unpaired': true, 'isOnline': false});
        }
      }
      batch.update(_db.collection('families').doc(device.familyId), {
        'childIds': FieldValue.arrayRemove([device.userId]),
        'pairingCode': code,
      });
      batch.set(_db.collection('pairing_codes').doc(code), {
        'familyId': device.familyId,
        'createdBy': family.primaryParentId,
        'createdAt': FieldValue.serverTimestamp(),
      });
      batch.delete(_db.collection('pairing_codes').doc(family.pairingCode));
      try {
        await batch.commit();
        return;
      } on FirebaseException catch (e) {
        // A taken code makes the pairing_codes create fail; try another.
        if (e.code != 'permission-denied' || attempt >= 2) rethrow;
      }
    }
  }

  // ===========================================================================
  // Alerts a child device raises itself (free plan, no Cloud Functions)
  //
  // The security rules accept only these exact ids, wordings and conditions
  // (childAlert in firebase/firestore.rules), and Cloud Functions use the
  // same ids (alertIds in firebase/functions/src/index.ts): whoever writes an
  // alert first wins, so a parent never gets it twice. Returns false when the
  // alert already exists.
  // ===========================================================================

  /// Ids shared with the rules and Cloud Functions.
  static String devicePairedAlertId(String deviceId) => 'device_$deviceId';
  static String batteryLowAlertId(String deviceId, String day) =>
      'battery_${deviceId}_$day';
  static String distractionAlertId(String deviceId, String day) =>
      'distraction_${deviceId}_$day';

  /// Tells the parents that Usage Access was turned off on this device.
  Future<void> reportPermissionRevoked({
    required String deviceId,
    required String familyId,
    required String deviceName,
  }) =>
      _raiseAlert(
        id: 'perm_${deviceId}_${DateTime.now().millisecondsSinceEpoch}',
        type: 'permissionRevoked',
        title: 'Usage Access turned off',
        body: '$deviceName turned off Usage Access. Monitoring data may be '
            'incomplete until it is turned back on.',
        deviceId: deviceId,
        familyId: familyId,
        deviceName: deviceName,
      );

  /// "New device paired", once per device.
  Future<bool> raiseDevicePaired(DeviceModel device) => _raiseAlert(
        id: devicePairedAlertId(device.id),
        type: 'deviceOnline',
        title: 'New device paired',
        body: '${device.deviceName} has joined your family and will start '
            'syncing.',
        deviceId: device.id,
        familyId: device.familyId,
        deviceName: device.deviceName,
      );

  /// "Battery low", at most once per device per [day]. The rules accept it
  /// only while the uploaded status shows [battery] (< 15) and unplugged.
  Future<bool> raiseBatteryLow(DeviceModel device, int battery, String day) =>
      _raiseAlert(
        id: batteryLowAlertId(device.id, day),
        type: 'batteryLow',
        title: 'Battery low',
        body: '${device.deviceName} is at $battery% and not charging.',
        deviceId: device.id,
        familyId: device.familyId,
        deviceName: device.deviceName,
      );

  /// "High distraction today", at most once per device per [day]. The rules
  /// accept it only when that day's uploaded score is [score] (> 70).
  Future<bool> raiseDistraction(DeviceModel device, int score, String day) =>
      _raiseAlert(
        id: distractionAlertId(device.id, day),
        type: 'distractionAlert',
        title: 'High distraction today',
        body: 'Distraction score on ${device.deviceName} reached $score/100. '
            'Consider checking in.',
        deviceId: device.id,
        familyId: device.familyId,
        deviceName: device.deviceName,
      );

  Future<bool> _raiseAlert({
    required String id,
    required String type,
    required String title,
    required String body,
    required String deviceId,
    required String familyId,
    required String deviceName,
  }) async {
    try {
      await _db.collection('notifications').doc(id).set({
        'familyId': familyId,
        'type': type,
        'title': title,
        'body': body,
        'deviceId': deviceId,
        'deviceName': deviceName,
        'timestamp': FieldValue.serverTimestamp(),
        'read': false,
      });
      return true;
    } on FirebaseException catch (e) {
      // Writing over an existing alert is an update, which the rules refuse:
      // the alert is already there.
      if (e.code == 'permission-denied') return false;
      rethrow;
    }
  }

  /// Records that [date] (`yyyy-MM-dd`) was fully collected and uploaded, so
  /// catch-up after an outage restarts from that day, not from the heartbeat.
  Future<void> markCollected(String deviceId, String date) async {
    await _db.collection('devices').doc(deviceId).update({
      'lastCollectedDate': date,
    });
  }

  /// Removes an FCM token from the user's profile (on sign-out), so alerts
  /// for this family stop reaching the device.
  Future<void> removeFcmToken(String userId, String token) async {
    await _db.collection('users').doc(userId).update({
      'fcmTokens': FieldValue.arrayRemove([token]),
    });
  }

  /// Stores an FCM registration token on the user's profile so Cloud
  /// Functions can push alerts to this device.
  Future<void> addFcmToken(String userId, String token) async {
    try {
      await _db.collection('users').doc(userId).update({
        'fcmTokens': FieldValue.arrayUnion([token]),
      });
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to save FCM token', e, stackTrace);
      rethrow;
    }
  }

  /// Fetches the family document for [familyId].
  ///
  /// Returns `null` if the document does not exist.
  Future<FamilyModel?> getFamily(String familyId) async {
    try {
      final doc = await _db.collection('families').doc(familyId).get();
      if (!doc.exists || doc.data() == null) return null;
      return FamilyModel.fromFirestore(doc);
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to get family $familyId',
          e, stackTrace);
      rethrow;
    }
  }

  /// Updates specific fields on the family document for [familyId].
  Future<void> updateFamily(
      String familyId, Map<String, dynamic> data) async {
    try {
      await _db.collection('families').doc(familyId).update(data);
      AppLogger.i('Firestore', 'Family updated: $familyId');
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to update family $familyId',
          e, stackTrace);
      rethrow;
    }
  }

  /// Returns all families where [userId] is listed as a parent.
  Future<List<FamilyModel>> getFamiliesForUser(String userId) async {
    try {
      final query = await _db
          .collection('families')
          .where('parentIds', arrayContains: userId)
          .get();

      return query.docs
          .map((doc) => FamilyModel.fromFirestore(doc))
          .toList();
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to get families for user $userId',
          e, stackTrace);
      rethrow;
    }
  }

  /// Returns all families where [userId] is listed as a child.
  Future<List<FamilyModel>> getFamiliesForChild(String userId) async {
    try {
      final query = await _db
          .collection('families')
          .where('childIds', arrayContains: userId)
          .get();

      return query.docs
          .map((doc) => FamilyModel.fromFirestore(doc))
          .toList();
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to get families for child $userId',
          e, stackTrace);
      rethrow;
    }
  }

  /// Adds [parentId] to the `parentIds` array on the family document.
  ///
  /// Uses [FieldValue.arrayUnion] so duplicates are automatically ignored.
  Future<void> addParentToFamily(String familyId, String parentId) async {
    try {
      await _db.collection('families').doc(familyId).update({
        'parentIds': FieldValue.arrayUnion([parentId]),
      });
      AppLogger.i('Firestore', 'Parent $parentId added to family $familyId');
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to add parent $parentId to family $familyId', e, stackTrace);
      rethrow;
    }
  }

  /// Adds [childId] to the `childIds` array on the family document.
  ///
  /// Uses [FieldValue.arrayUnion] so duplicates are automatically ignored.
  Future<void> addChildToFamily(String familyId, String childId) async {
    try {
      await _db.collection('families').doc(familyId).update({
        'childIds': FieldValue.arrayUnion([childId]),
      });
      AppLogger.i('Firestore', 'Child $childId added to family $familyId');
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to add child $childId to family $familyId', e, stackTrace);
      rethrow;
    }
  }

  // ===========================================================================
  // Devices
  // ===========================================================================

  /// Creates or overwrites a device document at `devices/{device.id}`.
  Future<void> createDevice(DeviceModel device) async {
    try {
      await _db.collection('devices').doc(device.id).set(device.toFirestore());
      AppLogger.i('Firestore', 'Device created: ${device.id}');
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to create device ${device.id}',
          e, stackTrace);
      rethrow;
    }
  }

  /// Fetches the device document for [deviceId].
  ///
  /// Returns `null` if the document does not exist.
  Future<DeviceModel?> getDevice(String deviceId) async {
    try {
      final doc = await _db.collection('devices').doc(deviceId).get();
      if (!doc.exists || doc.data() == null) return null;
      return DeviceModel.fromFirestore(doc);
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to get device $deviceId',
          e, stackTrace);
      rethrow;
    }
  }

  /// Returns all devices belonging to the family identified by [familyId].
  Future<List<DeviceModel>> getDevicesByFamily(String familyId) async {
    try {
      final query = await _db
          .collection('devices')
          .where('familyId', isEqualTo: familyId)
          .get();

      return query.docs
          .map((doc) => DeviceModel.fromFirestore(doc))
          .toList();
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to get devices for family $familyId',
          e, stackTrace);
      rethrow;
    }
  }

  /// Updates specific fields on the device document for [deviceId].
  Future<void> updateDevice(
      String deviceId, Map<String, dynamic> data) async {
    try {
      await _db.collection('devices').doc(deviceId).update(data);
      AppLogger.i('Firestore', 'Device updated: $deviceId');
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to update device $deviceId',
          e, stackTrace);
      rethrow;
    }
  }

  /// Updates the online status and last-seen timestamp for [deviceId].
  Future<void> updateOnlineStatus(String deviceId, bool isOnline) async {
    try {
      await _db.collection('devices').doc(deviceId).update({
        'isOnline': isOnline,
        'lastSeen': FieldValue.serverTimestamp(),
      });
      AppLogger.i('Firestore', 'Device $deviceId online status updated to $isOnline');
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to update online status for device $deviceId', e, stackTrace);
      rethrow;
    }
  }

  // ===========================================================================
  // Device Status
  // ===========================================================================

  /// Creates or overwrites the device status document at
  /// `device_status/{status.deviceId}`.
  Future<void> updateDeviceStatus(DeviceStatusModel status) async {
    try {
      await _db
          .collection('device_status')
          .doc(status.deviceId)
          .set(status.toFirestore());
      AppLogger.i('Firestore', 'Device status updated for ${status.deviceId}');
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to update device status for ${status.deviceId}', e, stackTrace);
      rethrow;
    }
  }

  /// Fetches the device status for [deviceId].
  ///
  /// Returns `null` if no status document exists.
  Future<DeviceStatusModel?> getDeviceStatus(String deviceId) async {
    try {
      final doc =
          await _db.collection('device_status').doc(deviceId).get();
      if (!doc.exists || doc.data() == null) return null;
      return DeviceStatusModel.fromFirestore(doc);
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to get device status for $deviceId',
          e, stackTrace);
      rethrow;
    }
  }

  /// Returns a real-time stream of the [DeviceStatusModel] for [deviceId].
  ///
  /// Emits `null` when the document does not exist.
  Stream<DeviceStatusModel?> streamDeviceStatus(String deviceId) {
    return _db
        .collection('device_status')
        .doc(deviceId)
        .snapshots()
        .map((snapshot) {
      if (!snapshot.exists || snapshot.data() == null) return null;
      return DeviceStatusModel.fromFirestore(snapshot);
    }).handleError((Object e, StackTrace stackTrace) {
      AppLogger.e('Firestore', 'Error streaming device status for $deviceId',
          e, stackTrace);
    });
  }

  // ===========================================================================
  // App Usage (Daily)
  // ===========================================================================

  /// Saves daily usage data at `daily_usage/{deviceId}_{date}`.
  Future<void> saveDailyUsage(DailyUsageModel usage) async {
    try {
      final docId = '${usage.deviceId}_${usage.date}';
      await _db.collection('daily_usage').doc(docId).set(usage.toFirestore());
      AppLogger.i('Firestore', 'Daily usage saved: $docId');
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to save daily usage',
          e, stackTrace);
      rethrow;
    }
  }

  /// Fetches the daily usage document for [deviceId] on [date].
  ///
  /// [date] should be in `yyyy-MM-dd` format.
  /// Returns `null` if no document exists.
  Future<DailyUsageModel?> getDailyUsage(
      String deviceId, String date) async {
    try {
      final q = await _dayQuery('daily_usage', deviceId, date).get();
      return q.docs.isEmpty ? null : DailyUsageModel.fromFirestore(q.docs.first);
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to get daily usage for $deviceId on $date',
          e, stackTrace);
      rethrow;
    }
  }

  /// One device's document for one day, as a query: a missing document then
  /// reads as an empty result. (A direct get/listen on a missing doc is
  /// denied, because the rules authorize via the doc's own deviceId, and a
  /// denied listener never recovers.)
  Query<Map<String, dynamic>> _dayQuery(
          String collection, String deviceId, String date) =>
      _db
          .collection(collection)
          .where('deviceId', isEqualTo: deviceId)
          .where('date', isEqualTo: date)
          .limit(1);

  /// Streams the daily usage document for [deviceId] on [date] (`yyyy-MM-dd`).
  Stream<DailyUsageModel?> streamDailyUsage(String deviceId, String date) {
    return _dayQuery('daily_usage', deviceId, date).snapshots().map((s) =>
        s.docs.isEmpty ? null : DailyUsageModel.fromFirestore(s.docs.first));
  }

  /// Streams the study analytics document for [deviceId] on [date].
  Stream<StudyAnalyticsModel?> streamDailyAnalytics(
      String deviceId, String date) {
    return _dayQuery('study_analytics', deviceId, date).snapshots().map((s) =>
        s.docs.isEmpty ? null : StudyAnalyticsModel.fromFirestore(s.docs.first));
  }

  /// Returns daily usage documents for [deviceId] within the inclusive
  /// date range from [startDate] to [endDate].
  ///
  /// Dates should be in `yyyy-MM-dd` format.
  Future<List<DailyUsageModel>> getUsageForDateRange(
    String deviceId,
    String startDate,
    String endDate,
  ) async {
    try {
      final query = await _db
          .collection('daily_usage')
          .where('deviceId', isEqualTo: deviceId)
          .where('date', isGreaterThanOrEqualTo: startDate)
          .where('date', isLessThanOrEqualTo: endDate)
          .orderBy('date')
          .get();

      return query.docs
          .map((doc) => DailyUsageModel.fromFirestore(doc))
          .toList();
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to get usage for $deviceId ($startDate – $endDate)', e, stackTrace);
      rethrow;
    }
  }

  // ===========================================================================
  // Study Analytics
  // ===========================================================================

  /// Saves study analytics at `study_analytics/{deviceId}_{date}`.
  Future<void> saveStudyAnalytics(StudyAnalyticsModel analytics) async {
    try {
      final docId = '${analytics.deviceId}_${analytics.date}';
      await _db
          .collection('study_analytics')
          .doc(docId)
          .set(analytics.toFirestore());
      AppLogger.i('Firestore', 'Study analytics saved: $docId');
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to save study analytics',
          e, stackTrace);
      rethrow;
    }
  }

  /// Fetches study analytics for [deviceId] on [date].
  ///
  /// [date] should be in `yyyy-MM-dd` format.
  /// Returns `null` if no document exists.
  Future<StudyAnalyticsModel?> getDailyAnalytics(
      String deviceId, String date) async {
    try {
      final q = await _dayQuery('study_analytics', deviceId, date).get();
      return q.docs.isEmpty ? null : StudyAnalyticsModel.fromFirestore(q.docs.first);
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to get study analytics for $deviceId on $date', e, stackTrace);
      rethrow;
    }
  }

  /// Returns study analytics for [deviceId] within the inclusive date range
  /// from [startDate] to [endDate].
  ///
  /// Dates should be in `yyyy-MM-dd` format.
  Future<List<StudyAnalyticsModel>> getAnalyticsForDateRange(
    String deviceId,
    String startDate,
    String endDate,
  ) async {
    try {
      final query = await _db
          .collection('study_analytics')
          .where('deviceId', isEqualTo: deviceId)
          .where('date', isGreaterThanOrEqualTo: startDate)
          .where('date', isLessThanOrEqualTo: endDate)
          .orderBy('date')
          .get();

      return query.docs
          .map((doc) => StudyAnalyticsModel.fromFirestore(doc))
          .toList();
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to get analytics for $deviceId ($startDate – $endDate)', e, stackTrace);
      rethrow;
    }
  }

  // ===========================================================================
  // Reports
  // ===========================================================================

  /// Saves a report document at `reports/{report.id}`.
  Future<void> saveReport(ReportModel report) async {
    try {
      await _db.collection('reports').doc(report.id).set(report.toFirestore());
      AppLogger.i('Firestore', 'Report saved: ${report.id}');
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to save report ${report.id}',
          e, stackTrace);
      rethrow;
    }
  }

  /// Returns all reports for the given [deviceId], ordered by
  /// `createdAt` descending.
  Future<List<ReportModel>> getReportsByDevice(String deviceId) async {
    try {
      final query = await _db
          .collection('reports')
          .where('deviceId', isEqualTo: deviceId)
          .orderBy('generatedAt', descending: true)
          .get();

      return query.docs
          .map((doc) => ReportModel.fromFirestore(doc))
          .toList();
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to get reports for device $deviceId',
          e, stackTrace);
      rethrow;
    }
  }

  /// Returns all reports for [deviceId] filtered by [type], ordered by
  /// `createdAt` descending.
  Future<List<ReportModel>> getReportsByType(
      String deviceId, ReportType type) async {
    try {
      final query = await _db
          .collection('reports')
          .where('deviceId', isEqualTo: deviceId)
          .where('type', isEqualTo: type.name)
          .orderBy('generatedAt', descending: true)
          .get();

      return query.docs
          .map((doc) => ReportModel.fromFirestore(doc))
          .toList();
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to get reports for device $deviceId of type ${type.name}', e, stackTrace);
      rethrow;
    }
  }

  // ===========================================================================
  // Notifications
  // ===========================================================================

  /// Saves a notification document at `notifications/{notification.id}`.
  Future<void> saveNotification(NotificationModel notification) async {
    try {
      await _db
          .collection('notifications')
          .doc(notification.id)
          .set(notification.toFirestore());
      AppLogger.i('Firestore', 'Notification saved: ${notification.id}');
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to save notification ${notification.id}', e, stackTrace);
      rethrow;
    }
  }

  /// Returns notifications for [familyId], ordered by `timestamp`
  /// descending, limited to [limit] documents (default 50).
  Future<List<NotificationModel>> getNotificationsByFamily(
    String familyId, {
    int limit = 50,
  }) async {
    try {
      final query = await _db
          .collection('notifications')
          .where('familyId', isEqualTo: familyId)
          .orderBy('timestamp', descending: true)
          .limit(limit)
          .get();

      return query.docs
          .map((doc) => NotificationModel.fromFirestore(doc))
          .toList();
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to get notifications for family $familyId', e, stackTrace);
      rethrow;
    }
  }

  /// Marks the notification with [notificationId] as read.
  ///
  /// [familyId] is accepted for API consistency but not used in the query.
  Future<void> markNotificationAsRead(String familyId, String notificationId) async {
    try {
      await _db.collection('notifications').doc(notificationId).update({
        'read': true,
      });
      AppLogger.i('Firestore', 'Notification marked as read: $notificationId');
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to mark notification $notificationId as read', e, stackTrace);
      rethrow;
    }
  }

  /// Alias for backward compatibility.
  Future<void> markAsRead(String notificationId) =>
      markNotificationAsRead('', notificationId);

  /// Returns the number of unread notifications for [familyId].
  Future<int> getUnreadCount(String familyId) async {
    try {
      final query = await _db
          .collection('notifications')
          .where('familyId', isEqualTo: familyId)
          .where('read', isEqualTo: false)
          .count()
          .get();

      return query.count ?? 0;
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to get unread notification count for family $familyId', e, stackTrace);
      rethrow;
    }
  }

  /// Returns a real-time stream of notifications for [familyId], ordered
  /// by `timestamp` descending.
  Stream<List<NotificationModel>> streamNotifications(String familyId) {
    return _db
        .collection('notifications')
        .where('familyId', isEqualTo: familyId)
        .orderBy('timestamp', descending: true)
        .snapshots()
        .map((snapshot) => snapshot.docs
            .map((doc) => NotificationModel.fromFirestore(doc))
            .toList())
        .handleError((Object e, StackTrace stackTrace) {
      AppLogger.e('Firestore', 'Error streaming notifications for family $familyId', e, stackTrace);
    });
  }

  // ===========================================================================
  // Role Management
  // ===========================================================================

  /// Updates the parent role for a user.
  Future<void> updateParentRole(String userId, String parentRoleName) async {
    try {
      await _db.collection('users').doc(userId).update({
        'parentRole': parentRoleName,
      });
      AppLogger.i('Firestore', 'Updated parent role for $userId to $parentRoleName');
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to update parent role for $userId', e, stackTrace);
      rethrow;
    }
  }

  /// Removes a secondary parent from a family.
  /// Only removes from the parentIds array — does not delete the user account.
  Future<void> removeSecondaryParent(
      String familyId, String parentId) async {
    try {
      await _db.collection('families').doc(familyId).update({
        'parentIds': FieldValue.arrayRemove([parentId]),
      });
      AppLogger.i('Firestore', 'Removed secondary parent $parentId from family $familyId');
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to remove parent $parentId from family $familyId', e, stackTrace);
      rethrow;
    }
  }

  // ===========================================================================
  // Performance Mode
  // ===========================================================================

  /// Updates the performance mode for a device.
  Future<void> updatePerformanceMode(
    String deviceId,
    String modeName, {
    DateTime? liveModeExpiresAt,
  }) async {
    try {
      final Map<String, dynamic> data = {
        'performanceMode': modeName,
      };
      if (liveModeExpiresAt != null) {
        data['liveModeExpiresAt'] =
            Timestamp.fromDate(liveModeExpiresAt);
      } else {
        data['liveModeExpiresAt'] = null;
      }
      await _db.collection('devices').doc(deviceId).update(data);
      AppLogger.i('Firestore', 'Updated performance mode for device $deviceId to $modeName');
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to update performance mode for device $deviceId', e, stackTrace);
      rethrow;
    }
  }

  // ===========================================================================
  // Single Report Fetch
  // ===========================================================================

  /// Fetches a single report by its [reportId].
  Future<ReportModel?> getReport(String deviceId, String reportId) async {
    try {
      // Device-scoped query: a missing report is an empty result, not a
      // permission error.
      final q = await _db
          .collection('reports')
          .where('deviceId', isEqualTo: deviceId)
          .where(FieldPath.documentId, isEqualTo: reportId)
          .limit(1)
          .get();
      return q.docs.isEmpty ? null : ReportModel.fromFirestore(q.docs.first);
    } catch (e, stackTrace) {
      AppLogger.e('Firestore', 'Failed to get report $reportId', e, stackTrace);
      rethrow;
    }
  }
}
