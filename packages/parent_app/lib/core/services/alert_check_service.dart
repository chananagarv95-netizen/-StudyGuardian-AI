import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/widgets.dart';
import 'package:shared/services/firebase_service.dart';
import 'package:shared/utils/alert_ledger.dart';
import 'package:shared/utils/logger.dart';
import 'package:workmanager/workmanager.dart';

import 'push_service.dart';

/// Free plan: without Cloud Functions nothing sends pushes, so the parent
/// app checks for new alerts in the background (Android allows every 15
/// minutes at most) and shows them as local notifications.
///
/// Alerts written by Cloud Functions carry `pushed` and arrive by FCM; they
/// are skipped here, so deploying the functions later needs no app change.
class AlertCheckService {
  AlertCheckService._();

  static const task = 'studyguardian_alert_check';

  /// Starts the periodic check for the signed-in parent. One check runs
  /// now, so the alerts that already exist are recorded as seen and only
  /// later ones are shown.
  static Future<void> start() async {
    await Workmanager().registerPeriodicTask(
      task,
      task,
      frequency: const Duration(minutes: 15),
      constraints: Constraints(networkType: NetworkType.connected),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
    );
    await check();
  }

  /// Stops it (on sign-out).
  static Future<void> stop() => Workmanager().cancelByUniqueName(task);

  /// One check: shows the family's new alerts that FCM does not deliver.
  static Future<void> check() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    final db = FirebaseFirestore.instance;
    final families = await db
        .collection('families')
        .where('parentIds', arrayContains: uid)
        .get();
    final since = Timestamp.fromDate(
        DateTime.now().subtract(const Duration(days: 2)));
    final docs = <QueryDocumentSnapshot<Map<String, dynamic>>>[];
    for (final family in families.docs) {
      final q = await db
          .collection('notifications')
          .where('familyId', isEqualTo: family.id)
          .where('timestamp', isGreaterThan: since)
          .orderBy('timestamp', descending: true)
          .get();
      docs.addAll(q.docs);
    }
    final ledger = await AlertLedger.open('shown_alerts_$uid');
    final byId = {for (final d in docs.reversed) d.id: d.data()};
    for (final id in alertsToShow(byId, ledger)) {
      await PushService.showLocal(id, byId[id]!['title'] as String? ?? '',
          byId[id]!['body'] as String? ?? '');
    }
  }
}

/// Ids of the alerts in [alerts] (id → data, oldest first) to show now,
/// recording all of them in [ledger]. Alerts with `pushed` come by FCM. On
/// the first check after sign-in nothing is shown: older alerts are already
/// in the app's list and would arrive as a burst.
List<String> alertsToShow(
    Map<String, Map<String, dynamic>> alerts, AlertLedger ledger) {
  final firstRun = !ledger.exists;
  final fresh = [
    for (final e in alerts.entries)
      if (!e.value.containsKey('pushed') && !ledger.contains(e.key)) e.key
  ];
  ledger.add(alerts.keys);
  return firstRun ? const [] : fresh;
}

/// WorkManager entry point (registered in main.dart).
@pragma('vm:entry-point')
void alertCheckDispatcher() {
  Workmanager().executeTask((taskName, _) async {
    try {
      WidgetsFlutterBinding.ensureInitialized();
      await FirebaseService.instance.initialize();
      await AlertCheckService.check();
      return true;
    } catch (e, st) {
      AppLogger.e('AlertCheck', 'Background alert check failed', e, st);
      return false;
    }
  });
}
