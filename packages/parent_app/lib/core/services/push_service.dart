import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared/services/firestore_service.dart';
import 'package:shared/utils/logger.dart';

/// Push notifications for the parent app.
///
/// Cloud Functions (firebase/functions/src/index.ts) send alerts to every
/// token in `users/{uid}.fcmTokens` on the Android channel [channelId].
class PushService {
  PushService._();

  static const channelId = 'studyguardian_alerts';
  static const _channel = AndroidNotificationChannel(
    channelId,
    'StudyGuardian alerts',
    description: 'Battery, distraction, pairing and report alerts',
    importance: Importance.high,
  );

  static final _local = FlutterLocalNotificationsPlugin();
  static bool _foregroundListening = false;
  static StreamSubscription<String>? _tokenRefresh;

  /// Creates the Android channel and shows pushes that arrive while the app
  /// is open (Android only shows them automatically in the background).
  static Future<void> init() async {
    await _local.initialize(const InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
    ));
    await _local
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(_channel);

    if (_foregroundListening) return;
    _foregroundListening = true;
    FirebaseMessaging.onMessage.listen((message) {
      final n = message.notification;
      if (n == null) return;
      _local.show(
        message.hashCode,
        n.title,
        n.body,
        NotificationDetails(
          android: AndroidNotificationDetails(_channel.id, _channel.name,
              channelDescription: _channel.description,
              importance: Importance.high,
              priority: Priority.high),
        ),
      );
    });
  }

  /// Asks for notification permission and stores this device's token on the
  /// signed-in parent's profile. Failures (no Play services, emulator,
  /// permission denied) are logged and never block the app.
  static Future<void> registerForUser(
      String uid, FirestoreService firestore) async {
    try {
      final messaging = FirebaseMessaging.instance;
      await messaging.requestPermission();
      final token = await messaging.getToken();
      if (token != null) await firestore.addFcmToken(uid, token);
      await _tokenRefresh?.cancel(); // one listener per signed-in parent
      _tokenRefresh = messaging.onTokenRefresh.listen((t) => firestore
          .addFcmToken(uid, t)
          .catchError((Object e) => AppLogger.e('Push', 'Token refresh save failed', e)));
    } catch (e) {
      AppLogger.w('Push', 'Push registration skipped: $e');
    }
  }

  /// Call before signing out: detaches this phone's token from [uid] so the
  /// previous family's alerts stop arriving here, and drops the token.
  static Future<void> unregisterForUser(
      String uid, FirestoreService firestore) async {
    try {
      await _tokenRefresh?.cancel();
      _tokenRefresh = null;
      final messaging = FirebaseMessaging.instance;
      final token = await messaging.getToken();
      if (token != null) await firestore.removeFcmToken(uid, token);
      await messaging.deleteToken();
    } catch (e) {
      AppLogger.w('Push', 'Push unregistration skipped: $e');
    }
  }
}
