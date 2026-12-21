import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:shared/models/device_model.dart';
import 'package:shared/models/device_status_model.dart';
import 'package:shared/models/performance_mode.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/di/providers.dart';
import '../../../core/utils/extensions.dart';
import '../../widgets/glass_card.dart';
import '../../widgets/battery_indicator.dart';

/// Device info screen showing hardware, battery, storage, RAM, network.
class DeviceInfoScreen extends ConsumerWidget {
  final String deviceId;
  const DeviceInfoScreen({super.key, required this.deviceId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final statusAsync = ref.watch(deviceStatusByIdProvider(deviceId));
    final device = ref
        .watch(allDevicesProvider)
        .valueOrNull
        ?.where((d) => d.id == deviceId)
        .firstOrNull;
    // Only the primary parent may change a live device (the rules enforce
    // this; the controls are hidden for everyone else and for history).
    final canAdmin = device != null &&
        !device.unpaired &&
        ref.watch(isPrimaryParentProvider);

    return Scaffold(
      appBar: AppBar(
        title: Text(device?.deviceName ?? 'Device Info'),
        centerTitle: true,
        actions: [
          if (canAdmin)
            IconButton(
              tooltip: 'Unpair device',
              icon: const Icon(Icons.link_off),
              onPressed: () => _confirmUnpair(context, ref, device),
            ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            _section(context, Icons.phone_android, 'Device', [
              _row(context, 'Name', device?.deviceName ?? 'Unknown'),
              _row(context, 'Model', device?.model ?? 'Unknown'),
              _row(context, 'Manufacturer', device?.manufacturer ?? 'Unknown'),
              _row(context, 'Android', device?.androidVersion ?? 'Unknown'),
              _row(context, 'Last seen', device?.lastSeen.timeAgo ?? 'Never'),
              if (device?.unpaired == true)
                _row(context, 'Status', 'Unpaired (history only)'),
            ]),
            const SizedBox(height: 12),
            if (canAdmin) _syncModeSection(context, ref, device),
            const SizedBox(height: 12),
            statusAsync.when(
              loading: () => const Padding(
                padding: EdgeInsets.all(24),
                child: CircularProgressIndicator(),
              ),
              error: (e, _) => Text('Error: $e'),
              data: (status) => status == null
                  ? const Padding(
                      padding: EdgeInsets.all(24),
                      child: Text('No status synced from this device yet.'),
                    )
                  : _statusSections(context, status),
            ),
          ],
        ),
      ),
    );
  }

  /// Lets the parent choose how often the child device syncs. Live mode is
  /// temporary and expires automatically.
  Widget _syncModeSection(
      BuildContext context, WidgetRef ref, DeviceModel device) {
    final current = device.performanceMode;
    final expires = device.liveModeExpiresAt;
    final liveExpired = current == PerformanceMode.live &&
        expires != null &&
        expires.isBefore(DateTime.now());
    final effective = liveExpired ? PerformanceMode.balanced : current;
    return _section(context, Icons.sync, 'Sync mode', [
      SegmentedButton<PerformanceMode>(
        segments: [
          for (final m in PerformanceMode.values)
            ButtonSegment(value: m, label: Text(m.displayName)),
        ],
        selected: {effective},
        onSelectionChanged: (sel) async {
          final mode = sel.first;
          try {
            await ref.read(firestoreServiceProvider).updatePerformanceMode(
                  device.id,
                  mode.name,
                  liveModeExpiresAt: mode.isTemporary
                      ? DateTime.now().add(mode.autoDisableAfter)
                      : null,
                );
          } catch (e) {
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text('Could not change sync mode: $e')),
              );
            }
          }
        },
      ),
      const SizedBox(height: 8),
      Text(
        effective == PerformanceMode.live && expires != null
            ? '${effective.description} Ends ${DateFormat.jm().format(expires)}.'
            : effective.description,
        style: Theme.of(context).textTheme.bodySmall,
      ),
    ]);
  }

  Future<void> _confirmUnpair(
      BuildContext context, WidgetRef ref, DeviceModel device) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Unpair device?'),
        content: Text('${device.deviceName} will lose access to your family '
            'and stop syncing. Its history stays viewable under Archived '
            'devices.\n\nYour family code will change, so pairing a device '
            'again needs the new code.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Unpair')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      // Keeps the record (history stays readable) and removes the child from
      // the family, which revokes its access.
      await ref.read(firestoreServiceProvider).unpairDevice(device);
      // Don't stay on the now-archived device: fall back to a live one.
      if (ref.read(selectedDeviceIdProvider) == device.id) {
        ref.read(selectedDeviceIdProvider.notifier).state = null;
      }
      if (context.mounted) context.pop();
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not unpair: $e')),
        );
      }
    }
  }

  Widget _statusSections(BuildContext context, DeviceStatusModel status) {
    return Column(
      children: [
        // Battery
        _section(context, Icons.battery_std, 'Battery', [
          Row(children: [
            const Text('Level'),
            const Spacer(),
            BatteryIndicator(
                percentage: status.battery, isCharging: status.isCharging),
          ]),
          _row(context, 'Health', status.batteryHealth),
          if (status.temperature > 0)
            _row(context, 'Temperature',
                '${status.temperature.toStringAsFixed(1)}°C'),
          _row(context, 'Charging', status.isCharging ? 'Yes' : 'No'),
        ]),
        const SizedBox(height: 12),

        // Storage
        _section(context, Icons.storage, 'Storage', [
          _row(context, 'Used', status.storageUsed.formatBytes),
          _row(context, 'Total', status.storageTotal.formatBytes),
          _row(context, 'Free',
              (status.storageTotal - status.storageUsed).formatBytes),
          _progressBar(
              context,
              status.storageUsed /
                  status.storageTotal.clamp(1, double.infinity),
              const Color(0xFF6366F1)),
        ]),
        const SizedBox(height: 12),

        // RAM
        _section(context, Icons.memory, 'RAM', [
          _row(context, 'Used', status.ramUsed.formatBytes),
          _row(context, 'Total', status.ramTotal.formatBytes),
          _progressBar(
              context,
              status.ramUsed / status.ramTotal.clamp(1, double.infinity),
              const Color(0xFF8B5CF6)),
        ]),
        const SizedBox(height: 12),

        // Network
        _section(context, Icons.wifi, 'Network', [
          _row(context, 'WiFi',
              status.wifiConnected ? 'Connected' : 'Disconnected'),
          _row(context, 'SSID', _ssid(status.wifiSSID)),
          _row(context, 'Type', status.networkType),
          if (status.signalStrength != 0)
            _row(context, 'Signal', '${status.signalStrength} dBm'),
        ]),
        const SizedBox(height: 12),

        // Status
        _section(context, Icons.info, 'Status', [
          _row(context, 'Screen', status.screenOn ? 'On' : 'Off'),
          _row(context, 'Foreground App',
              status.foregroundApp.isEmpty ? 'None' : status.foregroundApp),
          _row(context, 'Updated', status.updatedAt.timeAgo),
          _row(context, 'Uptime',
              '${(status.deviceUptime / 3600).toStringAsFixed(1)} hours'),
          if (status.lastUnlockTime != null)
            _row(context, 'Last Unlock', status.lastUnlockTime!.timeAgo),
        ]),
      ],
    );
  }

  String _ssid(String raw) {
    final s = raw.replaceAll('"', '');
    return s.isEmpty || s == '<unknown ssid>' ? 'N/A' : s;
  }

  Widget _section(BuildContext context, IconData icon, String title,
      List<Widget> children) {
    return GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(icon, color: const Color(0xFF6366F1), size: 20),
            const SizedBox(width: 8),
            Text(title,
                style: Theme.of(context)
                    .textTheme
                    .titleSmall
                    ?.copyWith(fontWeight: FontWeight.bold)),
          ]),
          const Divider(height: 20),
          ...children,
        ],
      ),
    );
  }

  Widget _row(BuildContext context, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context)
                      .colorScheme
                      .onSurface
                      .withValues(alpha: 0.6))),
          Text(value,
              style: Theme.of(context)
                  .textTheme
                  .bodyMedium
                  ?.copyWith(fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }

  Widget _progressBar(BuildContext context, double value, Color color) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: LinearProgressIndicator(
          value: value.clamp(0, 1),
          backgroundColor: color.withValues(alpha: 0.15),
          valueColor: AlwaysStoppedAnimation(color),
          minHeight: 6,
        ),
      ),
    );
  }
}
