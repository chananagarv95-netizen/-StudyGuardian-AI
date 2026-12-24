import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared/utils/report_builder.dart';

/// The fixture's `expected` values come from the Cloud Functions code
/// (firebase/functions/test/reports.test.js checks them there too).
void main() {
  final cases = (jsonDecode(
          File('test/fixtures/report_vectors.json').readAsStringSync()) as List)
      .cast<Map<String, dynamic>>();

  for (final c in cases) {
    test('same report as the server: ${c['name']}', () {
      final got = summarizeReport(
        c['type'] as String,
        (c['days'] as List).cast<Map<String, dynamic>>(),
        (c['usage'] as List).cast<Map<String, dynamic>>(),
      );
      // Compare as JSON so 2 and 2.0 count as equal, as in Firestore.
      expect(jsonDecode(jsonEncode(got)), equals(c['expected']));
    });
  }

  test('report periods match the server job', () {
    // Monday 2026-12-21: yesterday back 7 days, last week, last month.
    final p = reportPeriods('2026-12-21');
    expect(p.first, (type: 'daily', start: '2026-12-20', end: '2026-12-20'));
    expect(p[6], (type: 'daily', start: '2026-12-14', end: '2026-12-14'));
    expect(p[7], (type: 'weekly', start: '2026-12-14', end: '2026-12-20'));
    expect(p[8], (type: 'monthly', start: '2026-11-01', end: '2026-11-30'));
    // Sunday, and a year boundary.
    final s = reportPeriods('2027-01-03');
    expect(s[7], (type: 'weekly', start: '2026-12-21', end: '2026-12-27'));
    expect(s[8], (type: 'monthly', start: '2026-12-01', end: '2026-12-31'));
  });
}
