import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared/models/device_model.dart';
import 'package:go_router/go_router.dart';
import '../../../core/di/providers.dart';
import '../../widgets/status_indicator.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/glass_card.dart';

/// List of paired child devices.
class DeviceListScreen extends ConsumerWidget {
  const DeviceListScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final devicesAsync = ref.watch(devicesProvider);
    final selectedId = ref.watch(activeDeviceProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('Paired Devices'), centerTitle: true),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => context.push('/pairing'),
        icon: const Icon(Icons.add),
        label: const Text('Add Device'),
      ),
      body: devicesAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Error: $e')),
        data: (devices) {
          final archived = ref.watch(archivedDevicesProvider);
          if (devices.isEmpty && archived.isEmpty) {
            return const EmptyState(
              icon: Icons.devices,
              title: 'No Devices Paired',
              subtitle: 'Tap Add Device to pair a child device',
            );
          }
          Widget tile(DeviceModel device) {
            final isSelected = device.id == selectedId;
            return GlassCard(
              onTap: () =>
                  ref.read(selectedDeviceIdProvider.notifier).state = device.id,
              gradientColors: isSelected
                  ? [const Color(0xFF6366F1).withValues(alpha: 0.2), const Color(0xFF8B5CF6).withValues(alpha: 0.1)]
                  : null,
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFF6366F1).withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Icon(device.unpaired ? Icons.history : Icons.tablet_android,
                        color: const Color(0xFF6366F1), size: 28),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(device.deviceName, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
                        const SizedBox(height: 4),
                        Text(device.unpaired ? 'Unpaired · history only' : device.model,
                            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.5))),
                      ],
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      if (!device.unpaired) StatusIndicator(isOnline: device.isOnline),
                      const SizedBox(height: 8),
                      IconButton(
                        tooltip: 'Device details',
                        icon: const Icon(Icons.info_outline, size: 20),
                        onPressed: () => context.push('/device-info/${device.id}'),
                      ),
                      if (isSelected)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: const Color(0xFF6366F1),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Text('Active', style: TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold)),
                        ),
                    ],
                  ),
                ],
              ),
            );
          }

          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              ...devices.map(tile),
              if (archived.isNotEmpty) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
                  child: Text('Archived devices',
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold)),
                ),
                ...archived.map(tile),
              ],
            ],
          );
        },
      ),
    );
  }
}
