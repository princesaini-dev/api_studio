import 'dart:io';

import 'package:api_studio/api_studio.dart';
import 'package:api_studio/src/core/constants/app_strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_helpers/fake_path_provider.dart';
import '../test_helpers/pdf_text.dart';

/// Runs in its own isolate: reports a problem from a host app's own screen.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  final shared = <Map<Object?, Object?>>[];

  setUpAll(() async {
    tempDir = installFakePathProvider();
    Directory('${tempDir.path}/Downloads').createSync();
    await ApiStudio.initialize(
      enabled: true,
      activityTrail: const ActivityTrailConfig(trackAppLifecycle: false),
    );
    await ApiStudio.log(
      url: 'https://api.example.com/orders',
      method: 'POST',
      statusCode: 500,
    );
  });

  tearDownAll(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  setUp(() {
    shared.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('dev.fluttercommunity.plus/share'),
            (call) async {
      shared.add(call.arguments as Map<Object?, Object?>);
      return 'ok';
    });
  });

  Future<List<bool>> openFromSettings(WidgetTester tester,
      {bool withContext = true}) async {
    final results = <bool>[];
    await tester.pumpWidget(MaterialApp(
      navigatorKey: ApiStudio.navigatorKey,
      home: Scaffold(
        body: Builder(
          builder: (context) => ListTile(
            title: const Text('Settings: report'),
            onTap: () async => results.add(await ApiStudio.reportProblem(
                context: withContext ? context : null)),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('Settings: report'));
    await tester.pumpAndSettle();
    return results;
  }

  testWidgets('reportProblem → shares one PDF with the comment, nothing else',
      (tester) async {
    final results = await openFromSettings(tester);
    expect(find.byType(ApiStudioNavigationScreen), findsNothing);

    await tester.enterText(
        find.byKey(const Key('apiStudioReportNote')), 'Order failed');
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const Key('apiStudioReportSend')));
      await tester.pump();
      expect(find.text(AppStrings.reportPreparing), findsOneWidget);
      for (var i = 0; i < 100 && shared.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle();

    final paths = shared.single['paths']! as List;
    expect(paths, hasLength(1));
    expect(paths.single, endsWith('.pdf'));
    expect(shared.single['text'], isNull);
    final text = pdfText(File('${paths.single}').readAsBytesSync());
    expect(text, contains('Order failed'));
    expect(text, contains('https://api.example.com/orders'));
    expect(find.text(AppStrings.reportDialogTitle), findsNothing);
    expect(results, [true]);
  });

  testWidgets('Download → PDF saved to Downloads, nothing shared',
      (tester) async {
    final results = await openFromSettings(tester);

    await tester.runAsync(() async {
      await tester.tap(find.byKey(const Key('apiStudioReportDownload')));
      for (var i = 0;
          i < 100 &&
              find.byKey(const Key('apiStudioReportSaved')).evaluate().isEmpty;
          i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('apiStudioReportSaved')), findsOneWidget);
    expect(Directory('${tempDir.path}/Downloads').listSync().single.path,
        endsWith('.pdf'));
    expect(shared, isEmpty);

    // In real time, so that the trail finishes writing this tap to disk and
    // the next test's report does not wait for it.
    await tester.runAsync(() async {
      await tester.tap(find.text(AppStrings.close));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpAndSettle();
    expect(results, [true]);
  });

  testWidgets('Download where Downloads is not writable → share sheet',
      (tester) async {
    Directory('${tempDir.path}/Downloads').deleteSync(recursive: true);
    final results = await openFromSettings(tester);

    await tester.runAsync(() async {
      await tester.tap(find.byKey(const Key('apiStudioReportDownload')));
      for (var i = 0; i < 100 && shared.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle();

    expect(shared, hasLength(1));
    expect(results, [true]);
  });

  testWidgets('reportProblem without a context → uses navigatorKey',
      (tester) async {
    await openFromSettings(tester, withContext: false);

    expect(find.text(AppStrings.reportDialogTitle), findsOneWidget);
  });

  testWidgets('cancel → nothing shared, returns false', (tester) async {
    final results = await openFromSettings(tester);

    await tester.tap(find.text(AppStrings.cancel));
    await tester.pumpAndSettle();

    expect(shared, isEmpty);
    expect(results, [false]);
  });
}
