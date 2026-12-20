import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared/theme/app_theme.dart';
import 'core/router/app_router.dart';
import 'core/di/providers.dart';
import 'presentation/screens/security/auth_gate_screen.dart';
import 'core/services/push_service.dart';

/// Root widget for the StudyGuardian AI Parent App.
class StudyGuardianParentApp extends ConsumerWidget {
  const StudyGuardianParentApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(appRouterProvider);

    // Register this device for push alerts once the signed-in parent's
    // profile document exists (the token is stored on it; right after
    // sign-up the document is written a moment after the auth change).
    ref.listen(currentUserProvider, (prev, next) {
      final uid = next.valueOrNull?.id;
      if (uid != null && uid != prev?.valueOrNull?.id) {
        PushService.registerForUser(uid, ref.read(firestoreServiceProvider));
      }
    });
    final themeMode = ref.watch(themeModeProvider);

    return MaterialApp.router(
      title: 'StudyGuardian AI',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: themeMode,
      routerConfig: router,
      // Parent PIN lock: shown over everything at launch when a PIN is set.
      builder: (context, child) {
        final signedIn = ref.watch(authStateProvider).valueOrNull != null;
        final locked = signedIn &&
            ref.watch(hasPinProvider) &&
            !ref.watch(appUnlockedProvider);
        if (!locked) return child ?? const SizedBox.shrink();
        return AuthGateScreen(
          onAuthenticated: () =>
              ref.read(appUnlockedProvider.notifier).state = true,
        );
      },
    );
  }
}
