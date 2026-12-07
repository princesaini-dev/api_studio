import 'dart:io';

import 'package:api_studio/api_studio.dart';
import 'package:api_studio/src/core/constants/app_strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_helpers/fake_path_provider.dart';

/// Runs in its own isolate: API Studio is initialized for end users.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late String logId;

  setUpAll(() async {
    tempDir = installFakePathProvider();
    ApiStudio.debugLogListener = (log) => logId = log.id;
    await ApiStudio.initialize(
      enabled: true,
      audience: ApiStudioAudience.endUser,
      features: {ApiStudioFeature.fileExplorer, ApiStudioFeature.performance},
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

  Widget wrap(Widget child) => MaterialApp(
        home: ApiInspectorTheme(
          data: const ApiInspectorThemeData(),
          child: child,
        ),
      );

  Future<void> pumpNavigation(WidgetTester tester) async {
    await tester.pumpWidget(wrap(const ApiStudioNavigationScreen()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('fileExplorer feature for end users → no Files tab',
      (tester) async {
    await pumpNavigation(tester);

    expect(find.text(AppStrings.navFiles), findsNothing);
  });

  testWidgets('end users → no cloud dashboard link', (tester) async {
    await pumpNavigation(tester);

    expect(find.byKey(const Key('apiStudioDashboardStrip')), findsNothing);
  });

  testWidgets('logs list → Send report instead of export and clear',
      (tester) async {
    await pumpNavigation(tester);

    expect(find.byKey(const Key('apiStudioSendReport')), findsOneWidget);
    expect(find.byTooltip(AppStrings.exportLogs), findsNothing);
    expect(find.byTooltip(AppStrings.clearAllLogs), findsNothing);
  });

  testWidgets('Send report → asks for a description; cancel shares nothing',
      (tester) async {
    await pumpNavigation(tester);

    await tester.tap(find.byKey(const Key('apiStudioSendReport')));
    await tester.pumpAndSettle();

    expect(find.text(AppStrings.reportDialogTitle), findsOneWidget);
    await tester.tap(find.text(AppStrings.cancel));
    await tester.pumpAndSettle();
    expect(find.text(AppStrings.reportDialogTitle), findsNothing);
  });

  testWidgets('log detail → no Edit & Run, cURL or delete', (tester) async {
    await tester.pumpWidget(wrap(InspectorDetailScreen(logId: logId)));
    await tester.pumpAndSettle();

    expect(find.text(AppStrings.tabOverview), findsOneWidget);
    expect(find.text(AppStrings.editAndRun), findsNothing);
    expect(find.byTooltip(AppStrings.copyCurl), findsNothing);
    expect(find.byTooltip(AppStrings.deleteLog), findsNothing);
  });
}
