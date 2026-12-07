import 'dart:convert';

import 'package:api_studio/api_studio.dart';
import 'package:api_studio/src/core/redaction/redactor.dart';
import 'package:api_studio/src/trail/support_report.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final generatedAt = DateTime.utc(2026, 12, 7, 10, 45);

  ApiLogEntity log({
    required String id,
    required int status,
    String? responseBody,
    Map<String, dynamic> headers = const {},
  }) =>
      ApiLogEntity(
        id: id,
        url: 'https://api.example.com/$id',
        method: HttpMethod.post,
        requestHeaders: headers,
        queryParams: const {},
        requestBody: '{"sku":"A1"}',
        timestamp: DateTime.utc(2026, 12, 7, 10, 40),
        durationMs: 120,
        statusCode: status,
        responseBody: responseBody,
        responseHeaders: const {},
        status: status >= 400 ? LogStatus.error : LogStatus.success,
      );

  Map<String, Object?> entry(String time, String category, String message,
          {String session = 'session-a',
          String? level,
          String? screen,
          Map<String, Object?>? data}) =>
      {
        'timestamp': '2026-12-07T$time.000Z',
        'session_id': session,
        'category': category,
        'message': message,
        if (level != null) 'level': level,
        if (screen != null) 'screen': screen,
        if (data != null) 'data': data,
      };

  final trail = [
    entry('10:39:00', 'app', 'App started', session: 'session-old'),
    entry('10:40:00', 'navigation', 'push → OrderRoute'),
    entry('10:40:01', 'tap', 'Tapped "Place order" (ElevatedButton)',
        screen: 'OrderRoute'),
    entry('10:40:02', 'http', 'POST https://api.example.com/b 500',
        level: 'error',
        screen: 'OrderRoute',
        data: {
          'method': 'POST',
          'url': 'https://api.example.com/b',
          'status_code': 500,
          'duration_ms': 120,
        }),
    entry('10:40:03', 'crash', 'StateError: Bad state: no cart',
        level: 'fatal',
        screen: 'OrderRoute',
        data: {'fatal': true, 'stack_trace': '#0 main (app.dart:1)'}),
  ];

  ApiStudioSupportReport build({
    List<ApiLogEntity>? logs,
    int maxBodyChars = 32 * 1024,
    bool includeBodies = true,
    int maxApiLogs = 50,
    Duration? since,
    List<Map<String, Object?>>? trailOverride,
    Map<String, Object?>? custom,
    RedactionConfig redaction = const RedactionConfig(),
    bool lifecycleTracked = false,
  }) =>
      SupportReportBuilder.build(
        trail: trailOverride ?? trail,
        logs: logs ??
            [
              log(id: 'b', status: 500, headers: {'Authorization': 'Bearer t'}),
              log(id: 'a', status: 200),
            ],
        redactor: Redactor(redaction),
        context: {
          'app': const {'version': '2.3.0', 'build': '45'},
          'device': const {'os': 'android'},
          'session_id': 'session-a',
          if (custom != null) 'custom': custom,
        },
        lifecycleTracked: lifecycleTracked,
        generatedAt: generatedAt,
        note: 'Order did not go through',
        maxBodyChars: maxBodyChars,
        includeBodies: includeBodies,
        maxApiLogs: maxApiLogs,
        since: since,
      );

  Map<String, dynamic> json(ApiStudioSupportReport r) =>
      jsonDecode(r.json) as Map<String, dynamic>;

  test('summary: one failed call and one crash → counted', () {
    final report = build();

    expect(
      [report.apiCalls, report.failedApiCalls, report.crashes],
      [2, 1, 1],
    );
  });

  test('json: sections → report, context, timeline, crashes, api_logs', () {
    final data = json(build());

    expect(data.keys, [
      'report',
      'app',
      'device',
      'session_id',
      'findings',
      'summary',
      'launches',
      'screens',
      'timeline',
      'crashes',
      'api_logs',
    ]);
    expect(data['report']['note'], 'Order did not go through');
  });

  test('json: sensitive request header → redacted', () {
    final logs = json(build())['api_logs'] as List;

    expect(logs.first['requestHeaders']['Authorization'],
        RedactionConfig.placeholder);
  });

  test('json: body over maxBodyChars → cut with a marker', () {
    final report = build(
        logs: [log(id: 'a', status: 200, responseBody: 'x' * 100)],
        maxBodyChars: 10);

    final body = (json(report)['api_logs'] as List).single['responseBody'];

    expect(body, startsWith('${'x' * 10}\n…[cut for the report'));
  });

  test('json: includeBodies false → no bodies', () {
    final report = build(includeBodies: false);

    final first = (json(report)['api_logs'] as List).first as Map;

    expect(first.containsKey('requestBody'), isFalse);
  });

  test('maxApiLogs 1 → only the newest call is included', () {
    final report = build(maxApiLogs: 1);

    expect((json(report)['api_logs'] as List).map((l) => l['id']), ['b']);
  });

  test('text: timeline → one tagged line per event, screen appended', () {
    final text = build().text;

    expect(text, contains('SCREEN  push → OrderRoute'));
    expect(text,
        contains('TAP     Tapped "Place order" (ElevatedButton)  @OrderRoute'));
    expect(
        text, contains('API ✗   POST https://api.example.com/b 500 · 120 ms'));
    expect(text, contains('CRASH   StateError: Bad state: no cart'));
  });

  test('text: two launches → a separator per launch, current one marked', () {
    final text = build().text;

    expect(text, contains('--- App launch session- ---'));
    expect(text, contains('(current) ---'));
    expect('--- App launch'.allMatches(text).length, 2);
  });

  test('text: failed call → marked, details with the redacted header', () {
    final text = build().text;

    final details = text.substring(text.indexOf('=== API CALL DETAILS'));

    expect(text, contains('=== API CALLS (2, newest first, 1 failed) ==='));
    expect(details, contains('#1 ✗ FAILED'));
    expect(details, contains('Status: 500 · 120 ms'));
    expect(details, contains(RedactionConfig.placeholder));
  });

  test('text: successful call → request and response shown too', () {
    final report =
        build(logs: [log(id: 'a', status: 200, responseBody: '{"outlets":3}')]);

    final details =
        report.text.substring(report.text.indexOf('=== API CALL DETAILS'));

    expect(details, contains('Request body:'));
    expect(details, contains('{"sku":"A1"}'));
    expect(details, contains('{"outlets":3}'));
  });

  group('API call limit', () {
    List<ApiLogEntity> many(int n) =>
        [for (var i = 0; i < n; i++) log(id: 'c$i', status: 200)];

    test('80 stored calls, default → newest 50 shared', () {
      final report = build(logs: many(80));

      expect(report.apiCalls, 50);
      expect((json(report)['api_logs'] as List).first['id'], 'c0');
    });

    test('maxApiLogs 500 → still capped at 50', () {
      final report = build(logs: many(80), maxApiLogs: 500);

      expect(report.apiCalls, SupportReportBuilder.maxApiLogsLimit);
    });

    test('every shared call keeps its request and response body', () {
      final logs = (json(build(logs: many(3)))['api_logs'] as List)
          .cast<Map<String, dynamic>>();

      expect(logs.every((l) => l.containsKey('requestBody')), isTrue);
      expect(logs.every((l) => l.containsKey('responseBody')), isTrue);
    });
  });

  test('fileStem: generatedAt → timestamped name', () {
    final report = build();

    expect(report.fileStem, startsWith('api_studio_report_2026120'));
  });

  test('json screens: one visit with a tap, a failed call and a crash', () {
    final screens = json(build())['screens'] as List;

    expect(screens, [
      {
        'screen': 'OrderRoute',
        'visits': 1,
        'time_on_screen_ms': 3000,
        'taps': 1,
        'api_calls': 1,
        'failed_api_calls': 1,
        'crashes': 1,
      },
    ]);
  });

  test('text: screens section → one row per screen', () {
    final text = build().text;

    final screens = text.substring(text.indexOf('=== SCREENS (1'));

    expect(screens, contains('OrderRoute'));
    expect(screens, contains('3s'));
    expect(screens, contains('1 (1)'));
  });

  group('screenStats', () {
    Map<String, Object?> nav(String time, String to, {String session = 's1'}) =>
        entry(time, 'navigation', 'push → $to',
            session: session, data: {'action': 'push', 'to': to});

    Map<String, Object?> statsFor(
            List<Map<String, Object?>> trail, String screen) =>
        SupportReportBuilder.screenStats(trail)
            .firstWhere((s) => s['screen'] == screen);

    test('time on screen: runs until the next navigation', () {
      final trail = [nav('10:00:00', 'Home'), nav('10:00:30', 'Order')];

      expect(statsFor(trail, 'Home')['time_on_screen_ms'], 30000);
    });

    test('time on screen: background time is left out', () {
      final trail = [
        nav('10:00:00', 'Home'),
        entry('10:00:10', 'app', 'App paused', session: 's1'),
        entry('10:05:00', 'app', 'App resumed', session: 's1'),
        nav('10:05:20', 'Order'),
      ];

      expect(statsFor(trail, 'Home')['time_on_screen_ms'], 30000);
    });

    test('new launch → previous screen ends at that launch\'s last event', () {
      final trail = [
        nav('10:00:00', 'Home'),
        entry('10:00:05', 'tap', 'Tapped "Sync"',
            screen: 'Home', session: 's1'),
        nav('11:00:00', 'Home', session: 's2'),
        entry('11:00:02', 'tap', 'Tapped "Sync"',
            screen: 'Home', session: 's2'),
      ];

      final home = statsFor(trail, 'Home');

      expect(home['visits'], 2);
      expect(home['taps'], 2);
      expect(home['time_on_screen_ms'], 7000);
    });

    test('order: most visited first', () {
      final trail = [
        nav('10:00:00', 'Order'),
        nav('10:00:01', 'Home'),
        nav('10:00:02', 'Order'),
      ];

      expect(SupportReportBuilder.screenStats(trail).map((s) => s['screen']),
          ['Order', 'Home']);
    });
  });

  group('since', () {
    test('5 minutes → older trail entries left out, period recorded', () {
      final report = build(since: const Duration(minutes: 5));

      final data = json(report);

      expect((data['timeline'] as List).map((e) => e['message']),
          isNot(contains('App started')));
      expect(data['report']['since'], '2026-12-07T10:40:00.000Z');
      expect(report.from, DateTime.utc(2026, 12, 7, 10, 40));
      expect(report.text, contains('Period    : since'));
    });

    test('2 minutes → nothing that old is included', () {
      final report = build(since: const Duration(minutes: 2));

      expect([report.timelineEntries, report.apiCalls], [0, 0]);
    });

    test('null → everything, period says so', () {
      final report = build();

      expect(report.timelineEntries, trail.length);
      expect(report.text, contains('everything stored on the device'));
    });
  });

  group('findings', () {
    test('crash and failed call → both listed, crash first', () {
      final findings = build().findings;

      expect(findings.first, startsWith('Crash: StateError'));
      expect(findings.first, contains('on OrderRoute'));
      expect(findings,
          contains(startsWith('POST https://api.example.com/b → 500 failed')));
    });

    test('same endpoint failing in two launches → one line with ×2', () {
      Map<String, Object?> failedCall(String time, String session) =>
          entry(time, 'http', 'POST /b 500',
              session: session,
              level: 'error',
              data: {
                'method': 'POST',
                'url': 'https://api.example.com/b',
                'status_code': 500,
              });
      final report = build(trailOverride: [
        failedCall('09:00:00', 'old'),
        failedCall('10:40:00', 'session-a'),
      ], logs: []);

      expect(
          report.findings,
          contains(
              startsWith('POST https://api.example.com/b → 500 failed ×2')));
    });

    test('no API calls in the timeline → failures taken from stored calls', () {
      final report = build(
          trailOverride: [entry('10:40:00', 'navigation', 'push → Home')],
          logs: [log(id: 'b', status: 500), log(id: 'b', status: 500)]);

      expect(
          report.findings,
          contains(
              startsWith('POST https://api.example.com/b → 500 failed ×2')));
    });

    test('200 with an empty list → "returned no data"', () {
      final report =
          build(logs: [log(id: 'a', status: 200, responseBody: '[]')]);

      expect(
          report.findings,
          contains(startsWith(
              'POST https://api.example.com/a → 200 returned no data')));
    });

    test('nothing wrong → says so', () {
      final report = build(
          trailOverride: [entry('10:40:00', 'navigation', 'push → Home')],
          logs: [log(id: 'a', status: 200, responseBody: '{"x":1}')]);

      expect(report.findings.first, startsWith('No crashes'));
    });

    test('text: key findings section comes before the timeline', () {
      final text = build().text;

      expect(text.indexOf('=== KEY FINDINGS ==='),
          lessThan(text.indexOf('=== TIMELINE')));
    });
  });

  group('launches', () {
    final twoLaunches = [
      entry('09:00:00', 'app', 'App started',
          session: 'old', data: {'version': '2.2.0'}),
      entry('09:00:05', 'navigation', 'push → Cart',
          session: 'old', data: {'to': 'Cart'}),
      entry('09:00:09', 'tap', 'Tapped "Pay"', session: 'old', screen: 'Cart'),
      entry('10:40:00', 'app', 'App started', session: 'session-a'),
    ];

    test('previous launch ends without a pause → stopped while in use', () {
      final report = build(trailOverride: twoLaunches, lifecycleTracked: true);

      final launches = json(report)['launches'] as List;

      expect(launches.map((l) => l['ended']), ['in_use', 'current']);
      expect(launches.first['last_screen'], 'Cart');
      expect(launches.first['app'], {'version': '2.2.0'});
      expect(report.findings, contains(startsWith('App stopped while in use')));
      expect(report.text, contains('⚠ App stopped here while in use'));
    });

    test('previous launch ends with a pause → went to the background', () {
      final report = build(trailOverride: [
        ...twoLaunches.take(3),
        entry('09:00:10', 'app', 'App paused', session: 'old'),
        twoLaunches.last,
      ], lifecycleTracked: true);

      expect((json(report)['launches'] as List).first['ended'], 'background');
    });

    test('previous launch ends with a crash → closed after a crash', () {
      final report = build(trailOverride: [
        ...twoLaunches.take(3),
        entry('09:00:10', 'crash', 'StateError: boom',
            session: 'old', level: 'fatal', data: {'fatal': true}),
        twoLaunches.last,
      ], lifecycleTracked: true);

      expect((json(report)['launches'] as List).first['ended'], 'after_crash');
      expect(report.findings,
          isNot(contains(startsWith('App stopped while in use'))));
    });

    test('lifecycle not tracked → end not known, no warning', () {
      final report = build(trailOverride: twoLaunches);

      expect((json(report)['launches'] as List).first['ended'], 'unknown');
      expect(report.findings,
          isNot(contains(startsWith('App stopped while in use'))));
    });
  });

  group('redaction', () {
    const redaction = RedactionConfig(redactBodyKeys: ['pin']);

    test('crash extra and message with a sensitive key → redacted', () {
      final report = build(redaction: redaction, trailOverride: [
        entry('10:40:03', 'crash', 'FormatException: {"pin": "1234"}',
            level: 'error',
            data: {
              'message': '{"pin": "1234"}',
              'extra': {'pin': '1234', 'outlet': 'A1'},
            }),
      ]);

      expect(report.json, isNot(contains('1234')));
      expect(report.text, isNot(contains('1234')));
      expect(report.json, contains('A1'));
    });

    test('custom details holding a DateTime → report still built', () {
      final report = build(custom: {
        'last_sync': DateTime.utc(2026, 12, 6, 13, 32),
        'state': Object(),
      });

      expect(json(report)['custom']['last_sync'], '2026-12-06T13:32:00.000Z');
      expect(report.html, contains('2026-12-06T13:32:00.000Z'));
    });

    test('custom details with a sensitive key → redacted', () {
      final report =
          build(redaction: redaction, custom: {'pin': '9999', 'route': 'R7'});

      expect(json(report)['custom'],
          {'pin': RedactionConfig.placeholder, 'route': 'R7'});
    });
  });

  group('html', () {
    test('sections → findings, launches, screens, timeline, crashes, calls',
        () {
      final html = build().html;

      for (final heading in [
        'Key findings',
        'App launches',
        'Screens',
        'Timeline',
        'Crashes &amp; errors (1)',
        'API calls (2)',
        'Request &amp; response',
        'id="call-1"',
        'id="call-2"',
      ]) {
        expect(html, contains(heading));
      }
      expect(html, startsWith('<!DOCTYPE html>'));
      expect(html, contains('Order did not go through'));
    });

    test('markup in a response body or note → escaped, never live', () {
      final report = build(logs: [
        log(
            id: 'b',
            status: 500,
            responseBody: '<script>alert(1)</script><img src=x onerror=y>'),
      ]);

      final html = report.html;

      expect(html, isNot(contains('<script')));
      expect(html, isNot(contains('<img')));
      expect(html, contains('&lt;script&gt;'));
    });

    test('failed call → its row and card marked failed', () {
      final html = build().html;

      expect(html, contains('<tr class="row-bad"><td><a href="#call-1">1</a>'));
      expect(html, contains('<div class="card bad" id="call-1">'));
      expect(html, contains('<div class="card" id="call-2">'));
    });

    test('sensitive header → redacted on the page too', () {
      final html = build().html;

      expect(html, isNot(contains('Bearer t')));
      expect(html, contains(RedactionConfig.placeholder));
    });

    test('no external resources or scripts → self-contained', () {
      final html = build().html;

      expect(html, isNot(contains('http://')));
      expect(html, isNot(contains('<link')));
      expect(html, isNot(contains('src=')));
    });
  });
}
