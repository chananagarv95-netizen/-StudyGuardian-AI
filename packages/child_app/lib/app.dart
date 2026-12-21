import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared/theme/app_theme.dart';
import 'core/router/app_router.dart';
import 'core/di/providers.dart';

/// Root widget for the StudyGuardian AI Child App.
class StudyGuardianChildApp extends ConsumerStatefulWidget {
  const StudyGuardianChildApp({super.key});

  @override
  ConsumerState<StudyGuardianChildApp> createState() =>
      _StudyGuardianChildAppState();
}

class _StudyGuardianChildAppState extends ConsumerState<StudyGuardianChildApp>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    ref.invalidate(pairingReconciliationProvider);
    ref.invalidate(usagePermissionProvider);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final router = ref.watch(appRouterProvider);
    final themeMode = ref.watch(themeModeProvider);

    return MaterialApp.router(
      title: 'StudyGuardian Child',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: themeMode,
      routerConfig: router,
    );
  }
}
