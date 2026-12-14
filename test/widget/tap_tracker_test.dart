import 'package:api_studio/api_studio.dart';
import 'package:api_studio/src/core/runtime/api_studio_runtime.dart';
import 'package:api_studio/src/trail/activity_trail.dart';
import 'package:api_studio/src/trail/tap_tracker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  setUp(() {
    ApiStudioRuntime.enabled = true;
    ActivityTrail.configure(
        const ActivityTrailConfig(trackAppLifecycle: false));
  });

  tearDown(() {
    ActivityTrail.debugReset();
    ApiStudioRuntime.debugReset();
  });

  List<Map<String, Object?>> taps() => [
        for (final e in ActivityTrail.entries())
          if (e['category'] == 'tap') e,
      ];

  Future<void> pumpScreen(WidgetTester tester, Widget body) =>
      tester.pumpWidget(MaterialApp(
        navigatorObservers: [ApiStudioNavigatorObserver()],
        onGenerateRoute: (settings) => MaterialPageRoute<void>(
          settings: const RouteSettings(name: 'OrderRoute'),
          builder: (_) => Scaffold(body: body),
        ),
      ));

  testWidgets('button with visible text → labelled by its text and screen',
      (tester) async {
    await pumpScreen(
      tester,
      Center(
        child:
            ElevatedButton(onPressed: () {}, child: const Text('Place order')),
      ),
    );

    await tester.tap(find.text('Place order'));

    final tap = taps().single;
    expect(tap['message'], 'Tapped "Place order" (ElevatedButton)');
    expect(tap['screen'], 'OrderRoute');
  });

  testWidgets('Semantics identifier around a button → recorded',
      (tester) async {
    await pumpScreen(
      tester,
      Center(
        child: Semantics(
          identifier: 'order_submit',
          child: FilledButton(onPressed: () {}, child: const Text('Submit')),
        ),
      ),
    );

    await tester.tap(find.text('Submit'));

    expect((taps().single['data']! as Map)['identifier'], 'order_submit');
  });

  // Slides, transforms and the like pass a tap on to their child without
  // being part of the hit-test path themselves. iOS page transitions (and
  // Android's since newer Flutter versions) put one above every screen.
  testWidgets('every platform\'s page transition → tap recorded',
      (tester) async {
    await pumpScreen(
      tester,
      Center(
        child: ElevatedButton(onPressed: () {}, child: const Text('Pay')),
      ),
    );

    await tester.tap(find.text('Pay'));

    expect(taps().single['message'], 'Tapped "Pay" (ElevatedButton)');
  }, variant: TargetPlatformVariant.all());

  testWidgets('button inside transforms → tap recorded', (tester) async {
    await pumpScreen(
      tester,
      Center(
        child: Transform.scale(
          scale: 1.2,
          child: FractionalTranslation(
            translation: const Offset(0.1, 0),
            child: ElevatedButton(onPressed: () {}, child: const Text('Pay')),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Pay'));

    expect(taps().single['message'], 'Tapped "Pay" (ElevatedButton)');
  });

  testWidgets('icon button → labelled by its tooltip', (tester) async {
    await pumpScreen(
      tester,
      Center(
        child: IconButton(
          tooltip: 'Refresh',
          icon: const Icon(Icons.refresh),
          onPressed: () {},
        ),
      ),
    );

    await tester.tap(find.byIcon(Icons.refresh));

    expect(taps().single['message'], 'Tapped "Refresh" (IconButton)');
  });

  testWidgets('trailing button inside a list tile → the button, not the tile',
      (tester) async {
    await pumpScreen(
      tester,
      ListTile(
        title: const Text('Ramesh Stores'),
        onTap: () {},
        trailing: IconButton(
          tooltip: 'Call',
          icon: const Icon(Icons.call),
          onPressed: () {},
        ),
      ),
    );

    await tester.tap(find.byIcon(Icons.call));

    expect(taps().single['message'], 'Tapped "Call" (IconButton)');
  });

  testWidgets('text field → its label, never the typed value', (tester) async {
    await pumpScreen(
      tester,
      TextField(
        controller: TextEditingController(text: 'secret-coupon'),
        decoration: const InputDecoration(labelText: 'Coupon'),
      ),
    );

    await tester.tap(find.byType(TextField));

    final tap = taps().single;
    expect(tap['message'], 'Tapped "Coupon" (TextField)');
    expect(tap.toString(), isNot(contains('secret-coupon')));
  });

  testWidgets('recordTapText false → visible text not used as the label',
      (tester) async {
    ActivityTrail.configure(const ActivityTrailConfig(
        trackAppLifecycle: false, recordTapText: false));
    await pumpScreen(
      tester,
      Center(
        child:
            ElevatedButton(onPressed: () {}, child: const Text('Priya Sharma')),
      ),
    );

    await tester.tap(find.text('Priya Sharma'));

    expect(taps().single['message'], 'Tapped ElevatedButton');
  });

  test('entry with a non-JSON value before storage → stored as its string', () {
    ActivityTrail.record(
        category: 'log', message: 'note', data: {'when': const Duration()});

    final data = ActivityTrail.entries().single['data']! as Map;

    expect(data['when'], '0:00:00.000000');
  });

  testWidgets('tap on empty space → nothing recorded', (tester) async {
    await pumpScreen(tester, const Center(child: Text('Nothing to tap')));

    await tester.tap(find.text('Nothing to tap'));

    expect(taps(), isEmpty);
  });

  testWidgets('drag across a button → not a tap', (tester) async {
    await pumpScreen(
      tester,
      Center(
        child: ElevatedButton(onPressed: () {}, child: const Text('Pay')),
      ),
    );

    await tester.drag(find.text('Pay'), const Offset(0, 80));

    expect(taps(), isEmpty);
  });

  testWidgets('trail off → taps not recorded', (tester) async {
    ActivityTrail.configure(null);
    await pumpScreen(
      tester,
      Center(
        child: ElevatedButton(onPressed: () {}, child: const Text('Pay')),
      ),
    );

    await tester.tap(find.text('Pay'));

    expect(taps(), isEmpty);
    expect(TapTracker.isActive, isFalse);
  });

  testWidgets('tap that opens a screen → tap ordered before the navigation',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      navigatorObservers: [ApiStudioNavigatorObserver()],
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  settings: const RouteSettings(name: 'DetailRoute'),
                  builder: (_) => const Scaffold(),
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    ));

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    final trail = ActivityTrail.entries()
        .where(
            (e) => e['category'] != 'navigation' || e['message'] != 'push → /')
        .map((e) => e['category']);
    expect(trail, ['tap', 'navigation']);
  });
}
