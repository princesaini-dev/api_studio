import 'dart:convert';
import 'dart:io';

import 'package:api_studio/src/analytics/analytics_tracker.dart';
import 'package:api_studio/src/api_client/core/simple_http_client.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_helpers/fake_path_provider.dart';

class _Backend extends SimpleHttpClient {
  int status = 201;
  final List<List<Map<String, dynamic>>> batches = [];
  final List<String> urls = [];
  final List<String?> auth = [];

  @override
  Future<SimpleHttpResponse> post(
    Uri url, {
    required Map<String, String> headers,
    required String body,
    Duration? timeout,
    bool gzip = false,
  }) async {
    urls.add(url.toString());
    auth.add(headers['Authorization']);
    final json = jsonDecode(body) as Map<String, dynamic>;
    batches.add((json['events'] as List).cast<Map<String, dynamic>>());
    return SimpleHttpResponse(statusCode: status, body: '{}');
  }

  @override
  void close() {}

  List<Map<String, dynamic>> get events => [for (final b in batches) ...b];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Backend backend;
  var now = DateTime.utc(2026, 12, 21, 10);

  setUp(() {
    ApiStudioAnalytics.debugReset();
    backend = _Backend();
    now = DateTime.utc(2026, 12, 21, 10);
    ApiStudioAnalytics.debugOverride(client: backend, now: () => now);
  });

  tearDown(ApiStudioAnalytics.debugReset);

  test('sends nothing without an API key', () async {
    ApiStudioAnalytics.configure(apiKey: null, enabled: true);
    ApiStudioAnalytics.trackEvent('purchase');
    await ApiStudioAnalytics.uploadNow();
    expect(ApiStudioAnalytics.isEnabled, isFalse);
    expect(backend.batches, isEmpty);
  });

  test('sends nothing when turned off', () async {
    ApiStudioAnalytics.configure(apiKey: 'key', enabled: false);
    ApiStudioAnalytics.trackEvent('purchase');
    await ApiStudioAnalytics.uploadNow();
    expect(backend.batches, isEmpty);
  });

  test('starts a session and sends events with the API key', () async {
    ApiStudioAnalytics.configure(apiKey: 'key', enabled: true);
    ApiStudioAnalytics.trackScreen('/home');
    ApiStudioAnalytics.trackEvent('purchase', parameters: {'plan': 'pro'});
    await ApiStudioAnalytics.uploadNow();

    expect(backend.urls.single, endsWith('/api/v1/analytics/events'));
    expect(backend.auth.single, 'Bearer key');
    final events = backend.events;
    expect(events.map((e) => e['event_name']),
        ['session_start', 'screen_view', 'purchase']);
    expect(events[1]['screen_name'], '/home');
    expect(events[2]['screen_name'], '/home');
    expect(events[2]['parameters'], {'plan': 'pro'});
    expect(events[0]['parameters']['sdk'], 'flutter');
    final session = events.first['session_id'];
    final user = events.first['anonymous_user_id'];
    expect(session, isNotNull);
    expect(user, isNotNull);
    for (final e in events) {
      expect(e['session_id'], session);
      expect(e['anonymous_user_id'], user);
      expect(e['id'], isNotEmpty);
      expect(e['timestamp'], '2026-12-21T10:00:00.000Z');
    }
    expect(ApiStudioAnalytics.pendingCount, 0);
  });

  test('ignores a repeat of the screen already on top', () async {
    ApiStudioAnalytics.configure(apiKey: 'key', enabled: true);
    ApiStudioAnalytics.trackScreen('/home');
    ApiStudioAnalytics.trackScreen('/home');
    ApiStudioAnalytics.trackScreen('/cart');
    ApiStudioAnalytics.trackScreen('/home');
    await ApiStudioAnalytics.uploadNow();
    expect(
      backend.events
          .where((e) => e['event_name'] == 'screen_view')
          .map((e) => e['screen_name']),
      ['/home', '/cart', '/home'],
    );
  });

  test('starts a new session only after 30 minutes in the background',
      () async {
    ApiStudioAnalytics.configure(apiKey: 'key', enabled: true);
    final first = ApiStudioAnalytics.sessionId;

    ApiStudioAnalytics.onBackground();
    now = now.add(const Duration(minutes: 10));
    ApiStudioAnalytics.onForeground();
    expect(ApiStudioAnalytics.sessionId, first);

    ApiStudioAnalytics.onBackground();
    now = now.add(const Duration(minutes: 30));
    ApiStudioAnalytics.onForeground();
    expect(ApiStudioAnalytics.sessionId, isNot(first));

    await ApiStudioAnalytics.uploadNow();
    expect(backend.events.where((e) => e['event_name'] == 'session_start'),
        hasLength(2));
  });

  test('cleans parameters', () {
    final long = 'x' * 600;
    final params = ApiStudioAnalytics.cleanParameters({
      'n': 3,
      'b': true,
      'nil': null,
      'inf': double.infinity,
      'long': long,
      'list': [1, 2],
      '  ': 'dropped',
      for (var i = 0; i < 30; i++) 'k$i': i,
    });
    expect(params, hasLength(ApiStudioAnalytics.maxParameters));
    expect(params['n'], 3);
    expect(params['b'], true);
    expect(params.containsKey('nil'), isTrue);
    expect(params['inf'], isNull);
    expect((params['long']! as String).length, 500);
    expect(params['list'], '[1, 2]');
    expect(params.containsKey('  '), isFalse);
  });

  test('ignores empty names and cuts long ones', () async {
    ApiStudioAnalytics.configure(apiKey: 'key', enabled: true);
    ApiStudioAnalytics.trackEvent('   ');
    ApiStudioAnalytics.trackEvent('e' * 150);
    await ApiStudioAnalytics.uploadNow();
    final names = backend.events.map((e) => e['event_name'] as String).toList();
    expect(names, ['session_start', 'e' * 100]);
  });

  test('keeps events after a server error and drops rejected ones', () async {
    ApiStudioAnalytics.configure(apiKey: 'key', enabled: true);
    backend.status = 503;
    await ApiStudioAnalytics.uploadNow();
    expect(ApiStudioAnalytics.pendingCount, 1);

    backend.status = 422;
    await ApiStudioAnalytics.uploadNow();
    expect(ApiStudioAnalytics.pendingCount, 0);
  });

  test('sends in batches of 50 and on the 30 second timer', () {
    fakeAsync((async) {
      ApiStudioAnalytics.configure(apiKey: 'key', enabled: true);
      for (var i = 0; i < 59; i++) {
        ApiStudioAnalytics.trackEvent('e$i');
      }
      async.flushMicrotasks();
      expect(backend.batches.map((b) => b.length), [50]);

      async.elapse(ApiStudioAnalytics.flushInterval);
      expect(backend.batches.map((b) => b.length), [50, 10]);
      expect(ApiStudioAnalytics.pendingCount, 0);
    });
  });

  group('on disk', () {
    late Directory tempDir;

    setUpAll(() => tempDir = installFakePathProvider());
    tearDownAll(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test('keeps the anonymous id across launches and empties the queue',
        () async {
      ApiStudioAnalytics.configure(apiKey: 'key', enabled: true);
      await ApiStudioAnalytics.attachStorage();
      final user = ApiStudioAnalytics.anonymousId;
      ApiStudioAnalytics.trackEvent('purchase');
      await ApiStudioAnalytics.uploadNow();
      // The stored anonymous id is not an event: nothing is left to send,
      // and an empty queue sends no request.
      expect(ApiStudioAnalytics.pendingCount, 0);
      final requests = backend.batches.length;
      await ApiStudioAnalytics.uploadNow();
      expect(backend.batches.length, requests);
      expect(
          backend.events.every((e) => e['anonymous_user_id'] == user), isTrue);

      // Next launch.
      ApiStudioAnalytics.debugReset();
      ApiStudioAnalytics.debugOverride(client: backend, now: () => now);
      ApiStudioAnalytics.configure(apiKey: 'key', enabled: true);
      await ApiStudioAnalytics.attachStorage();
      expect(ApiStudioAnalytics.anonymousId, user);
      await ApiStudioAnalytics.uploadNow();
      expect(backend.events.last['anonymous_user_id'], user);
      expect(ApiStudioAnalytics.pendingCount, 0);
    });
  });
}
