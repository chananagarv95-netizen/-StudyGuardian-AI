import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../di/providers.dart';
import '../../presentation/screens/login_screen.dart';
import '../../presentation/screens/join_family_screen.dart';
import '../../presentation/screens/home_screen.dart';
import '../../presentation/screens/permissions_screen.dart';
import '../../presentation/screens/settings_screen.dart';

/// Placeholder screens — these will be replaced by full implementations
/// in a future feature build. They exist now so the router compiles.

/// Shown while auth / permission state loads; the router redirects away.
class _SplashScreen extends StatelessWidget {
  const _SplashScreen();

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.shield_outlined, size: 72, color: Color(0xFF6366F1)),
            SizedBox(height: 16),
            Text(
              'StudyGuardian',
              style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold),
            ),
            Text(
              'Child',
              style: TextStyle(fontSize: 16, color: Color(0xFF10B981)),
            ),
            SizedBox(height: 32),
            CircularProgressIndicator(),
          ],
        ),
      ),
    );
  }
}

/// GoRouter provider with auth-aware redirect logic for the child app.
/// Setup order: sign in → join a family → grant usage access → home.
///
/// One router for the app's lifetime; auth, pairing and permission changes
/// re-run [GoRouter.redirect] through [GoRouter.refreshListenable].
final appRouterProvider = Provider<GoRouter>((ref) {
  final refresh = ValueNotifier<int>(0);
  void bump(_, __) => refresh.value++;
  ref.listen(authStateProvider, bump);
  ref.listen(pairedDeviceIdProvider, bump);
  ref.listen(pairingReconciliationProvider, bump);
  ref.listen(usagePermissionProvider, bump);
  ref.onDispose(refresh.dispose);

  return GoRouter(
    initialLocation: '/splash',
    refreshListenable: refresh,
    redirect: (context, state) {
      final loc = state.matchedLocation;
      String? goTo(String target) => loc == target ? null : target;

      final auth = ref.read(authStateProvider);
      if (!auth.hasValue) return goTo('/splash');
      if (auth.value == null) return goTo('/login');

      if (ref.read(pairedDeviceIdProvider) == null) return goTo('/join-family');

      final pairing = ref.read(pairingReconciliationProvider);
      if (!pairing.hasValue) return goTo('/splash');

      final permission = ref.read(usagePermissionProvider);
      if (!permission.hasValue) return goTo('/splash');
      if (permission.value == false) return goTo('/permissions');

      const setupRoutes = {'/splash', '/login', '/join-family', '/permissions'};
      return setupRoutes.contains(loc) ? '/home' : null;
    },
    routes: [
      GoRoute(
        path: '/splash',
        builder: (context, state) => const _SplashScreen(),
      ),
      GoRoute(
        path: '/login',
        builder: (context, state) => const LoginScreen(),
      ),
      GoRoute(
        path: '/join-family',
        builder: (context, state) => const JoinFamilyScreen(),
      ),
      GoRoute(
        path: '/home',
        builder: (context, state) => const HomeScreen(),
      ),
      GoRoute(
        path: '/permissions',
        builder: (context, state) => const PermissionsScreen(),
      ),
      GoRoute(
        path: '/settings',
        builder: (context, state) => const SettingsScreen(),
      ),
    ],
  );
});
