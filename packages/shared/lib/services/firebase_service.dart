/// Firebase initialization service for StudyGuardian AI.
///
/// Provides a singleton instance that ensures Firebase is initialized
/// exactly once across the application lifecycle.
library;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';

import '../utils/logger.dart';

/// Singleton service responsible for initializing Firebase.
///
/// Usage:
/// ```dart
/// await FirebaseService.instance.initialize();
/// ```
class FirebaseService {
  /// The single shared instance of [FirebaseService].
  static final FirebaseService instance = FirebaseService._internal();

  /// Factory constructor that always returns the singleton [instance].
  factory FirebaseService() => instance;

  FirebaseService._internal();

  /// Connect to the local Firebase emulators instead of the live project.
  static const bool useEmulator =
      bool.fromEnvironment('USE_FIREBASE_EMULATOR');

  /// Emulator host as seen from the device (10.0.2.2 = the dev machine from
  /// an Android emulator).
  static const String emulatorHost =
      String.fromEnvironment('FIREBASE_EMULATOR_HOST', defaultValue: '10.0.2.2');

  /// Whether Firebase has already been initialized.
  bool _initialized = false;

  /// Returns `true` if Firebase has been successfully initialized.
  bool get isInitialized => _initialized;

  /// Initializes Firebase if it has not already been initialized.
  ///
  /// This method is idempotent — calling it multiple times is safe.
  /// On success, sets [_initialized] to `true` so subsequent calls
  /// return immediately.
  ///
  /// Throws any exception raised by [Firebase.initializeApp] after
  /// logging the error.
  Future<void> initialize() async {
    if (_initialized) {
      AppLogger.i('FirebaseService', 'Firebase already initialized, skipping.');
      return;
    }

    try {
      await Firebase.initializeApp();
      if (useEmulator) {
        // Local testing only: build with
        //   --dart-define=USE_FIREBASE_EMULATOR=true [--dart-define=FIREBASE_EMULATOR_HOST=10.0.2.2]
        await FirebaseAuth.instance.useAuthEmulator(emulatorHost, 9099);
        FirebaseFirestore.instance.useFirestoreEmulator(emulatorHost, 8080);
        AppLogger.w('FirebaseService', 'Using Firebase emulators at $emulatorHost');
      }
      _initialized = true;
      AppLogger.i('FirebaseService', 'Firebase initialized successfully.');
    } catch (e, stackTrace) {
      AppLogger.e(
        'FirebaseService',
        'Failed to initialize Firebase',
        e,
        stackTrace,
      );
      rethrow;
    }
  }
}
