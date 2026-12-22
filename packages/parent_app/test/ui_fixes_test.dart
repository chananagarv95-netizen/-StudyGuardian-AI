import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:parent_app/core/di/providers.dart';
import 'package:parent_app/presentation/screens/device_info/device_info_screen.dart';
import 'package:parent_app/presentation/screens/pairing/device_list_screen.dart';
import 'package:parent_app/presentation/screens/settings/settings_screen.dart';
import 'package:shared/models/device_model.dart';
import 'package:shared/models/device_status_model.dart';
import 'package:shared/models/user_model.dart';
import 'package:shared/services/firestore_service.dart';
import 'package:shared/theme/app_theme.dart';

/// Records unpairs; never touches Firebase.
class _FakeFirestore implements FirestoreService {
  final unpaired = <String>[];
  @override
  Future<void> unpairDevice(DeviceModel device) async => unpaired.add(device.id);
  @override
  Stream<DeviceStatusModel?> streamDeviceStatus(String deviceId) =>
      Stream.value(null);
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

DeviceModel _device(String id, String name) => DeviceModel(
      id: id, userId: 'kid-$id', familyId: 'fam', deviceName: name,
      model: 'Pixel 8', manufacturer: 'Google', androidVersion: '15',
      serialNumber: '', role: 'child', lastSeen: DateTime(2026, 12, 20),
      createdAt: DateTime(2026, 12, 1),
    );

/// Real fonts so the saved screenshots are readable.
Future<void> _loadFonts() async {
  final flutterRoot = Platform.environment['FLUTTER_ROOT']!;
  final dir = '$flutterRoot/bin/cache/artifacts/material_fonts';
  Future<void> load(String family, List<String> files) async {
    final loader = FontLoader(family);
    for (final f in files) {
      final bytes = File('$dir/$f').readAsBytesSync();
      loader.addFont(Future.value(ByteData.sublistView(bytes)));
    }
    await loader.load();
  }

  await load('Roboto', ['Roboto-Regular.ttf', 'Roboto-Medium.ttf', 'Roboto-Bold.ttf']);
  await load('MaterialIcons', ['MaterialIcons-Regular.otf']);
}

final _shots = Platform.environment['UI_SHOTS_DIR'];

/// The theme fetches Outfit/Inter from Google Fonts at runtime; tests have no
/// network, so build it in a zone that drops those font-download errors
/// (text falls back to Roboto) instead of failing the test.
late final ThemeData _theme;
void _buildTheme() => runZonedGuarded(() => _theme = AppTheme.darkTheme,
    (e, _) {
      if (!'$e'.contains('font')) throw e;
    });

Future<void> _shot(WidgetTester tester, String name) async {
  if (_shots == null) return;
  await expectLater(find.byType(MaterialApp),
      matchesGoldenFile('file://$_shots/$name.png'));
}

void main() {
  setUpAll(() async {
    await _loadFonts();
    _buildTheme();
  });

  testWidgets('Add Device FAB is a pill, not a squeezed circle', (tester) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    final devices = [_device('a', "Riya's phone")];
    await tester.pumpWidget(ProviderScope(
      overrides: [
        allDevicesProvider.overrideWith((ref) => Stream.value(devices)),
      ],
      child: MaterialApp(
          theme: _theme, home: const DeviceListScreen()),
    ));
    await tester.pumpAndSettle();
    final fab = tester.getSize(find.byType(FloatingActionButton));
    expect(fab.width, greaterThan(fab.height * 2));
    expect(find.text('Add Device'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _shot(tester, 'fab');
  });

  testWidgets('"Theme" label stays on one line', (tester) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    final user = UserModel(
        id: 'p1', email: 'parent@example.com', displayName: 'Parent',
        role: 'parent', createdAt: DateTime(2026, 12, 1));
    await tester.pumpWidget(ProviderScope(
      overrides: [
        currentUserProvider.overrideWith((ref) => Stream.value(user)),
        hasPinProvider.overrideWithValue(false),
        isBiometricEnabledProvider.overrideWithValue(false),
      ],
      child: MaterialApp(
          theme: _theme, home: const SettingsScreen()),
    ));
    await tester.pumpAndSettle();
    final label = tester.renderObject<RenderParagraph>(find.text('Theme'));
    final lines = label.getBoxesForSelection(
        const TextSelection(baseOffset: 0, extentOffset: 5));
    expect(lines.map((b) => b.top).toSet(), hasLength(1));
    expect(tester.takeException(), isNull);
    await _shot(tester, 'settings');
  });

  testWidgets('unpairing the selected device moves selection to a live one',
      (tester) async {
    final fake = _FakeFirestore();
    var devices = [_device('a', "Riya's phone"), _device('b', "Riya's tablet")];
    final container = ProviderContainer(overrides: [
      firestoreServiceProvider.overrideWithValue(fake),
      allDevicesProvider.overrideWith((ref) => Stream.value(devices)),
      isPrimaryParentProvider.overrideWithValue(true),
    ]);
    addTearDown(container.dispose);
    container.read(selectedDeviceIdProvider.notifier).state = 'b';

    final router = GoRouter(initialLocation: '/devices', routes: [
      GoRoute(path: '/devices', builder: (_, __) => const DeviceListScreen()),
      GoRoute(
          path: '/device-info/:id',
          builder: (_, s) => DeviceInfoScreen(deviceId: s.pathParameters['id']!)),
    ]);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(theme: _theme, routerConfig: router),
    ));
    await tester.pumpAndSettle();
    router.push('/device-info/b');
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Unpair device'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Unpair'));
    // The backend would now flag b as unpaired.
    devices = [devices[0], devices[1].copyWith(unpaired: true)];
    container.invalidate(allDevicesProvider);
    await tester.pumpAndSettle();

    expect(fake.unpaired, ['b']);
    expect(container.read(selectedDeviceIdProvider), isNull);
    expect(container.read(activeDeviceProvider), 'a');
    expect(find.text('Archived devices'), findsOneWidget);
    await _shot(tester, 'after_unpair');
  });
}
