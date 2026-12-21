import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/di/providers.dart';

class PermissionsScreen extends ConsumerStatefulWidget {
  const PermissionsScreen({super.key});

  @override
  ConsumerState<PermissionsScreen> createState() => _PermissionsScreenState();
}

class _PermissionsScreenState extends ConsumerState<PermissionsScreen>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Coming back from the system Settings page: re-check. The router leaves
  /// this screen by itself once Usage Access is granted.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _recheck();
  }

  void _recheck() {
    ref.invalidate(usagePermissionProvider);
    ref.invalidate(batteryOptimizationProvider);
  }

  Future<void> _continue() async {
    _recheck();
    final hasUsage = await ref.read(usagePermissionProvider.future);
    if (!hasUsage && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Usage Access is required to share study time')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasUsage = ref.watch(usagePermissionProvider).valueOrNull ?? false;
    final hasBattery = ref.watch(batteryOptimizationProvider).valueOrNull ?? false;
    final platformService = ref.read(platformChannelServiceProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('Required Permissions')),
      body: ListView(
        padding: const EdgeInsets.all(24.0),
        children: [
          const Icon(Icons.security, size: 64, color: Color(0xFF6366F1)),
          const SizedBox(height: 24),
          const Text(
            'StudyGuardian needs Usage Access to share how this device is used for study. Battery optimization should be turned off so syncing keeps working in the background.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 16),
          ),
          const SizedBox(height: 32),
          
          _PermissionTile(
            title: 'Usage Access',
            description: 'Allows tracking screen time and apps used.',
            isGranted: hasUsage,
            onTap: hasUsage ? null : () => platformService.requestUsagePermission(),
          ),
          const SizedBox(height: 16),
          
          _PermissionTile(
            title: 'Disable Battery Optimization (recommended)',
            description: 'Lets background sync run on time.',
            isGranted: hasBattery,
            onTap: hasBattery ? null : () => platformService.requestDisableBatteryOptimization(),
          ),
          
          const SizedBox(height: 48),
          ElevatedButton(
              onPressed: _continue,
              style: ElevatedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 16),
                backgroundColor: const Color(0xFF6366F1),
                foregroundColor: Colors.white,
              ),
              child: const Text('Continue'),
            ),
        ],
      ),
    );
  }
}

class _PermissionTile extends StatelessWidget {
  final String title;
  final String description;
  final bool isGranted;
  final VoidCallback? onTap;

  const _PermissionTile({
    required this.title,
    required this.description,
    required this.isGranted,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      elevation: 0,
      color: isGranted ? Colors.green.withValues(alpha: 0.1) : Colors.grey[900],
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: isGranted ? Colors.green : Colors.grey[800]!,
          width: 1,
        ),
      ),
      child: ListTile(
        contentPadding: const EdgeInsets.all(16),
        leading: Icon(
          isGranted ? Icons.check_circle : Icons.error_outline,
          color: isGranted ? Colors.green : Colors.amber,
          size: 32,
        ),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
        subtitle: Text(description),
        trailing: isGranted
            ? null
            : TextButton(
                onPressed: onTap,
                child: const Text('GRANT'),
              ),
      ),
    );
  }
}
