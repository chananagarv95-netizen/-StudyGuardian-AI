import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:shared/services/firebase_service.dart';
import 'package:shared/services/hive_service.dart';
import 'app.dart';
import 'core/services/alert_check_service.dart';
import 'core/services/push_service.dart';
import 'package:workmanager/workmanager.dart';

/// Background pushes with a `notification` payload are displayed by Android
/// itself; this handler only has to exist (and be an entry point).
@pragma('vm:entry-point')
Future<void> _onBackgroundMessage(RemoteMessage message) async {}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Initialize Firebase
  await FirebaseService.instance.initialize();

  // Initialize Hive for local caching
  await Hive.initFlutter();
  await HiveService().initialize();

  // Notification channel + foreground display of pushes
  FirebaseMessaging.onBackgroundMessage(_onBackgroundMessage);
  try {
    await PushService.init();
  } catch (e) {
    debugPrint('Push init failed: $e');
  }

  // Free-plan background alert check (started on sign-in, see PushService)
  try {
    await Workmanager().initialize(alertCheckDispatcher);
  } catch (e) {
    debugPrint('WorkManager init failed: $e');
  }

  // Global error handling
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    debugPrint('FlutterError: ${details.exceptionAsString()}');
  };

  runApp(const ProviderScope(child: StudyGuardianParentApp()));
}
