import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:api_studio/api_studio.dart';
import 'package:api_studio/src/api_client/core/api_studio_remote_logger.dart';
import 'package:api_studio/src/crash/crash_breadcrumbs.dart';
import 'package:api_studio/src/crash/crash_reporter.dart';
import 'package:api_studio/src/data/datasources/hive_storage.dart';
import 'package:api_studio/src/trail/activity_trail.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_helpers/fake_path_provider.dart';
import '../test_helpers/fake_simple_http_client.dart';

/// Runs in its own isolate: it enables API Studio with the activity trail
/// and no API key.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late RecordingSimpleHttpClient network;
  late FlutterExceptionHandler? originalFlutterHandler;
  late ErrorCallback? originalPlatformHandler;

  setUpAll(() async {
    tempDir = installFakePathProvider();
    network = RecordingSimpleHttpClient();
    ApiStudioRemoteLogger.debugOverride(client: network);
    ApiStudioCrashReporter.debugOverride(client: network);
    originalFlutterHandler = FlutterError.onError;
    originalPlatformHandler = PlatformDispatcher.instance.onError;
    await ApiStudio.initialize(
      enabled: true,
      activityTrail: const ActivityTrailConfig(
        maxEntries: 20,
        trackAppLifecycle: false,
      ),
    );
  });

  tearDownAll(() {
    FlutterError.onError = originalFlutterHandler;
    PlatformDispatcher.instance.onError = originalPlatformHandler;
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  setUp(() async {
    await ApiStudio.clearActivityTrail();
    ActivityTrail.currentScreen = null;
    CrashBreadcrumbs.debugReset();
  });

  Future<List<Map<String, Object?>>> entries() async {
    await ActivityTrail.settle();
    return ActivityTrail.entries();
  }

  Route<void> named(String name) => MaterialPageRoute<void>(
        settings: RouteSettings(name: name),
        builder: (_) => const SizedBox(),
      );

  test('initialize: activity trail without an API key → trail is recording',
      () {
    expect(ApiStudio.isActivityTrailEnabled, isTrue);
  });

  test('navigator observer: push → navigation entry with the route name',
      () async {
    ApiStudioNavigatorObserver().didPush(named('OrderRoute'), null);

    final trail = await entries();

    expect(trail.map((e) => e['category']), ['navigation']);
    expect(trail.single['message'], 'push → OrderRoute');
  });

  test('API call after a screen change → http entry tagged with that screen',
      () async {
    ApiStudioNavigatorObserver().didPush(named('OrderRoute'), null);

    await ApiStudio.log(
      url: 'https://api.example.com/orders?token=abc',
      method: 'POST',
      statusCode: 500,
      durationMs: 812,
      errorMessage: 'Internal Server Error',
    );
    final http = (await entries()).last;

    expect(http['category'], 'http');
    expect(http['level'], 'error');
    expect(http['screen'], 'OrderRoute');
    // the query string never reaches the trail
    expect(http['message'], 'POST https://api.example.com/orders 500');
  });

  test('addBreadcrumb: note → stored in the trail', () async {
    ApiStudio.addBreadcrumb('Order 42 saved offline', category: 'sync');

    final trail = await entries();

    expect(trail.single['category'], 'sync');
    expect(trail.single['message'], 'Order 42 saved offline');
  });

  test('uncaught Flutter error without an API key → crash entry, no upload',
      () async {
    final before = network.requests.length;

    FlutterError.onError!(FlutterErrorDetails(
      exception: StateError('cart is empty'),
      stack: StackTrace.current,
    ));
    final crash = (await entries()).single;

    expect(crash['category'], 'crash');
    expect(crash['message'], 'StateError: Bad state: cart is empty');
    expect((crash['data']! as Map)['stack_trace'],
        contains('activity_trail_test.dart'));
    expect(network.requests.length, before, reason: 'no API key: no upload');
  });

  test('captureException → recorded as a handled error', () async {
    ApiStudio.captureException(const FormatException('bad date'));

    final crash = (await entries()).single;

    expect(crash['level'], 'error');
    expect((crash['data']! as Map)['handled'], isTrue);
  });

  test('more than maxEntries recorded → only the newest are kept', () async {
    for (var i = 0; i < 100; i++) {
      ApiStudio.addBreadcrumb('note $i');
    }

    final trail = await entries();

    // trimming leaves at most maxEntries plus the trim slack
    expect(trail.length, lessThanOrEqualTo(20 + 50));
    expect(trail.last['message'], 'note 99');
  });

  test('stored trail → read back from disk after the in-memory state resets',
      () async {
    ApiStudio.addBreadcrumb('before restart');
    await ActivityTrail.settle();

    ActivityTrail.debugReset();
    ActivityTrail.configure(const ActivityTrailConfig(
      maxEntries: 20,
      trackAppLifecycle: false,
    ));
    await ActivityTrail.attachStorage();

    expect((await entries()).map((e) => e['message']), ['before restart']);
  });

  test('entry older than maxAge → dropped when storage is attached', () async {
    final box =
        await ApiStudioHive.openBox<String>(HiveConstants.activityTrailBoxName);
    final old = DateTime.now().toUtc().subtract(const Duration(days: 8));
    await box.add('{"timestamp":"${old.toIso8601String()}",'
        '"category":"log","message":"stale"}');

    ActivityTrail.debugReset();
    ActivityTrail.configure(const ActivityTrailConfig(
      maxEntries: 20,
      trackAppLifecycle: false,
    ));
    await ActivityTrail.attachStorage();

    expect(
        (await entries()).map((e) => e['message']), isNot(contains('stale')));
  });

  test('buildSupportReport → timeline holds the screen, call and crash',
      () async {
    ApiStudioNavigatorObserver().didPush(named('CheckoutRoute'), null);
    await ApiStudio.log(
      url: 'https://api.example.com/pay',
      method: 'POST',
      statusCode: 502,
    );
    ApiStudio.captureException(StateError('payment declined'));

    final report = await ApiStudio.buildSupportReport(note: 'Pay failed');

    expect(report!.failedApiCalls, greaterThanOrEqualTo(1));
    expect(report.crashes, 1);
    expect(report.text, contains('Note      : Pay failed'));
    expect(report.text, contains('push → CheckoutRoute'));
    expect(report.text, contains('POST https://api.example.com/pay 502'));
  });

  test('buildSupportReport → app, build, device and custom details included',
      () async {
    ActivityTrail.configure(ActivityTrailConfig(
      maxEntries: 20,
      trackAppLifecycle: false,
      reportContext: () async => {'last_sync': '2026-12-07T09:00', 'pin': '1'},
    ));
    addTearDown(() => ActivityTrail.configure(const ActivityTrailConfig(
          maxEntries: 20,
          trackAppLifecycle: false,
        )));

    final report =
        await ApiStudio.buildSupportReport(extra: {'pending_orders': 3});
    final data = jsonDecode(report!.json) as Map<String, dynamic>;

    expect(data['custom'],
        {'last_sync': '2026-12-07T09:00', 'pin': '1', 'pending_orders': 3});
    expect(data['build']['mode'], 'debug');
    expect((data['device'] as Map).keys,
        containsAll(['os', 'time_zone', 'text_scale', 'locales']));
    expect(report.text, contains('=== APP DETAILS ==='));
    expect(report.text, contains('pending_orders: 3'));
  });

  test('reportContext throws → report still built, error noted', () async {
    ActivityTrail.configure(ActivityTrailConfig(
      maxEntries: 20,
      trackAppLifecycle: false,
      reportContext: () => throw StateError('db closed'),
    ));
    addTearDown(() => ActivityTrail.configure(const ActivityTrailConfig(
          maxEntries: 20,
          trackAppLifecycle: false,
        )));

    final report = await ApiStudio.buildSupportReport();
    final data = jsonDecode(report!.json) as Map<String, dynamic>;

    expect('${data['custom']['report_context_error']}', contains('db closed'));
  });
}
