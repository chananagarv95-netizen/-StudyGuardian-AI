import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:shared/models/daily_usage_model.dart';
import 'package:shared/utils/duration_utils.dart';
import '../../../core/di/providers.dart';
import '../../widgets/glass_card.dart';
import '../../widgets/category_badge.dart';
import '../../widgets/charts/weekly_bar_chart.dart';

/// Detailed view for a single app's usage.
class AppDetailScreen extends ConsumerWidget {
  final String packageName;

  /// Day to show (`yyyy-MM-dd`); defaults to today.
  final String? date;
  const AppDetailScreen({super.key, required this.packageName, this.date});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final day = date ?? DateFormat('yyyy-MM-dd').format(DateTime.now());
    final usageAsync = ref.watch(dailyUsageProvider(day));

    return Scaffold(
      appBar: AppBar(title: const Text('App Details'), centerTitle: true),
      body: usageAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Error: $e')),
        data: (usage) {
          final app = usage?.apps.where((a) => a.packageName == packageName).firstOrNull;
          if (app == null) return const Center(child: Text('No usage of this app on that day'));

          return SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // App header
                GlassCard(
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: app.category.color.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Icon(app.category.icon, color: app.category.color, size: 32),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(app.appName, style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold)),
                            const SizedBox(height: 6),
                            CategoryBadge(category: app.category),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),

                // Today's stats
                Row(
                  children: [
                    Expanded(child: _statCard(context, DurationUtils.formatDuration(app.foregroundTime), 'Usage Time', app.category.color)),
                    const SizedBox(width: 10),
                    Expanded(child: _statCard(context, '${app.openCount}', 'Opens', const Color(0xFF8B5CF6))),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(child: _statCard(context, DurationUtils.formatDuration(app.longestSession), 'Longest', const Color(0xFFF59E0B))),
                    const SizedBox(width: 10),
                    Expanded(child: _statCard(context, DurationUtils.formatDuration(app.backgroundTime), 'Background', const Color(0xFF14B8A6))),
                  ],
                ),
                const SizedBox(height: 20),

                // Last 7 days, from the synced daily_usage documents.
                Text('Last 7 Days', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
                const SizedBox(height: 12),
                GlassCard(
                  child: ref.watch(usageRangeProvider(_last7)).when(
                        loading: () => const SizedBox(
                            height: 180, child: Center(child: CircularProgressIndicator())),
                        error: (e, _) => SizedBox(height: 180, child: Center(child: Text('Error: $e'))),
                        data: (days) => WeeklyBarChart(
                          data: _minutesPerDay(days),
                          color: app.category.color,
                          label: 'min',
                          height: 180,
                        ),
                      ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  /// The inclusive 7-day window ending today (stable value for the provider key).
  static ({String startDate, String endDate}) get _last7 {
    final now = DateTime.now();
    final fmt = DateFormat('yyyy-MM-dd');
    return (
      startDate: fmt.format(now.subtract(const Duration(days: 6))),
      endDate: fmt.format(now),
    );
  }

  /// Minutes this app was used on each of the last 7 days (0 for days
  /// without data), keyed by weekday label, oldest first.
  Map<String, double> _minutesPerDay(List<DailyUsageModel> days) {
    final byDate = {for (final d in days) d.date: d};
    final now = DateTime.now();
    final result = <String, double>{};
    for (var i = 6; i >= 0; i--) {
      final day = now.subtract(Duration(days: i));
      final usage = byDate[DateFormat('yyyy-MM-dd').format(day)];
      final minutes = usage?.apps
              .where((a) => a.packageName == packageName)
              .fold<int>(0, (sum, a) => sum + a.foregroundTime) ??
          0;
      result[DateFormat('E').format(day)] = minutes.toDouble();
    }
    return result;
  }

  Widget _statCard(BuildContext context, String value, String label, Color color) {
    return GlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          Text(value, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold, color: color)),
          const SizedBox(height: 4),
          Text(label, style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.5))),
        ],
      ),
    );
  }
}
