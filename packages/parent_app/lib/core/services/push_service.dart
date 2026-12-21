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

  /// Bumped on every sign-out. A registration that started in an earlier
  /// session sees a different value after its awaits and stops, so it can
  /// neither write the old user's token nor install a listener for them.
  static int _generation = 0;

  /// Asks for notification permission and stores this device's token on the
  /// signed-in parent's profile. Failures (no Play services, emulator,
  /// permission denied) are logged and never block the app.
  static Future<void> registerForUser(
      String uid, FirestoreService firestore) async {
    final gen = _generation;
    try {
      final messaging = FirebaseMessaging.instance;
      await messaging.requestPermission();
      if (gen != _generation) return;
      final token = await messaging.getToken();
      if (gen != _generation) return;
      if (token != null) await firestore.addFcmToken(uid, token);
      if (gen != _generation) return;
      await _tokenRefresh?.cancel(); // one listener per signed-in parent
      _tokenRefresh = messaging.onTokenRefresh.listen((t) {
        if (gen != _generation) return;
        firestore.addFcmToken(uid, t).catchError(
            (Object e) => AppLogger.e('Push', 'Token refresh save failed', e));
      });
    } catch (e) {
      AppLogger.w('Push', 'Push registration skipped: $e');
    }
  }

  /// Call before signing out. Synchronously ends the session for push (any
  /// in-flight registration becomes a no-op), then — each step independent
  /// and bounded so an offline phone never blocks sign-out — detaches this
  /// phone's token from [uid] and deletes the token at FCM, which stops
  /// pushes even if the profile write is still queued.
  static Future<void> unregisterForUser(
      String uid, FirestoreService firestore) async {
    _generation++;
    final sub = _tokenRefresh;
    _tokenRefresh = null;
    const limit = Duration(seconds: 5);
    final messaging = FirebaseMessaging.instance;
    Future<void> bounded(String what, Future<void> Function() step) =>
        step().timeout(limit).catchError(
            (Object e) => AppLogger.w('Push', '$what skipped: $e'));
    await bounded('Refresh listener cancel', () async => sub?.cancel());
    final token = await messaging
        .getToken()
        .timeout(limit)
        .catchError((Object _) => null);
    await Future.wait([
      if (token != null)
        bounded('Token removal', () => firestore.removeFcmToken(uid, token)),
      bounded('Token deletion', messaging.deleteToken),
    ]);
  }
}
