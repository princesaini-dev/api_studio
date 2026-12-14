import 'dart:convert';

import 'package:api_studio/api_studio.dart';
import 'package:api_studio/src/core/redaction/redactor.dart';
import 'package:api_studio/src/trail/pdf_text_painter.dart';
import 'package:api_studio/src/trail/pdf_writer.dart';
import 'package:api_studio/src/trail/support_report.dart';
import 'package:api_studio/src/trail/support_report_pdf.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_helpers/pdf_text.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final at = DateTime.utc(2026, 12, 7, 10, 40);

  ApiLogEntity log(
    String path, {
    int status = 200,
    String? responseBody,
    Map<String, dynamic> headers = const {},
    Map<String, dynamic> query = const {},
  }) =>
      ApiLogEntity(
        id: path,
        url: 'https://api.example.com/$path',
        method: HttpMethod.post,
        requestHeaders: headers,
        queryParams: query,
        requestBody: '{"sku":"A1"}',
        timestamp: at,
        durationMs: 120,
        statusCode: status,
        responseBody: responseBody,
        responseHeaders: const {},
        status: status >= 400 ? LogStatus.error : LogStatus.success,
      );

  ApiStudioSupportReport build({
    String? note,
    List<ApiLogEntity>? logs,
    List<Map<String, Object?>>? trail,
    Map<String, Object?>? custom,
    Map<PdfTextRun, PdfPicture> pictures = const {},
    Set<PdfTextRun>? missing,
  }) =>
      SupportReportBuilder.build(
        trail: trail ?? const [],
        logs: logs ?? const [],
        redactor: Redactor(const RedactionConfig()),
        context: {
          'app': const {'version': '2.3.0', 'build': '45'},
          'user': const {'id': 'user-7'},
          'device': const {'os': 'android'},
          'session_id': 'session-a',
          if (custom != null) 'custom': custom,
        },
        generatedAt: DateTime.utc(2026, 12, 7, 10, 45),
        note: note,
        textPictures: pictures,
        missingPictures: missing,
      );

  Map<String, Object?> entry(String category, String message,
          {String? level, Map<String, Object?>? data}) =>
      {
        'timestamp': at.toIso8601String(),
        'session_id': 'session-a',
        'category': category,
        'message': message,
        if (level != null) 'level': level,
        'screen': 'OrderRoute',
        if (data != null) 'data': data,
      };

  test('pdf: holds the comment, details, timeline, crash and API bodies', () {
    final text = pdfText(build(
      note: 'Order (big one) did not go through',
      custom: {'pending_orders': 3},
      logs: [log('orders', status: 500, responseBody: '{"error":"no stock"}')],
      trail: [
        entry('tap', 'Tapped "Place order"'),
        entry('crash', 'StateError: no cart', level: 'fatal', data: {
          'exception_type': 'StateError',
          'fatal': true,
          'stack_trace': '#0 main (app.dart:1)',
        }),
      ],
    ).pdf);

    for (final part in [
      'Order (big one) did not go through',
      'pending_orders',
      'user-7',
      '2.3.0',
      'android',
      'Tapped "Place order"',
      'StateError (see crash #1)',
      '#0 main (app.dart:1)',
      '"sku": "A1"',
      '"error": "no stock"',
    ]) {
      expect(text, contains(part));
    }
  });

  test('pdf: sensitive request header → redacted', () {
    final text = pdfText(build(logs: [
      log('a', headers: {'Authorization': 'Bearer secret-token'})
    ]).pdf);

    expect(text, isNot(contains('secret-token')));
    expect(text, contains('Authorization'));
  });

  test('pdf: the same body twice → printed once, then referred to', () {
    final body = jsonEncode({'items': List.generate(30, (i) => 'item-$i')});

    final text = pdfText(build(logs: [
      log('a', responseBody: body),
      log('b', responseBody: body),
    ]).pdf);

    expect('"item-7"'.allMatches(text).length, 1);
    expect(
        text, contains('Response body: same as the response body of call #1'));
  });

  test('pdf: timeline API call that is included → refers to it', () {
    final text = pdfText(build(logs: [
      log('orders', status: 500)
    ], trail: [
      entry('http', 'POST https://api.example.com/orders 500',
          level: 'error',
          data: {
            'method': 'POST',
            'url': 'https://api.example.com/orders',
            'status_code': 500,
          }),
    ]).pdf);

    expect(text, contains('(see call #1)'));
  });

  test('outage → findings, summary, timeline and the failed call say so', () {
    Map<String, Object?> at(String time, String category, String message,
            Map<String, Object?> data,
            {String? level}) =>
        {
          'timestamp': '2026-12-07T$time.000Z',
          'session_id': 'session-a',
          'category': category,
          'message': message,
          if (level != null) 'level': level,
          'data': data,
        };
    Map<String, Object?> failure(String time) => at(
        time,
        'http',
        'failed',
        {
          'method': 'POST',
          'url': 'https://api.example.com/orders',
          'status_code': 0,
          'duration_ms': 50,
        },
        level: 'error');

    final report = build(logs: [
      ApiLogEntity(
        id: 'n',
        url: 'https://api.example.com/orders',
        method: HttpMethod.post,
        requestHeaders: const {},
        queryParams: const {},
        timestamp: DateTime.utc(2026, 12, 7, 10, 40),
        durationMs: 50,
        responseHeaders: const {},
        status: LogStatus.error,
      ),
    ], trail: [
      failure('10:30:00'), // before the outage
      failure('10:40:00'),
      at('10:40:00', 'network', 'No internet', {'online': false}),
      at('10:42:05', 'network', 'Internet back', {'online': true}),
      failure('10:43:00'), // after it
    ]);
    final text = pdfText(report.pdf);

    expect(
        report.findings,
        contains('No internet once, for about 2m 05s in all: '
            '1 API call failed during that time.'));
    expect(text, contains('OFFLINE'));
    expect(text, contains('ONLINE'));
    expect('no response, no internet'.allMatches(text).length, 1);
    expect(text, contains('The device had no internet during this call.'));
    expect(
        text,
        contains('once, about 2m 05s in all; '
            'API calls failed during that time: 1'));
  });

  test('network check finishing after the app was paused → normal end', () {
    final launch = SupportReportBuilder.launchStats([
      entry('app', 'App paused'),
      entry('network', 'Internet back', data: {'online': true}),
    ], lifecycleTracked: true)
        .single;

    expect(launch['ended'], 'background');
  });

  test('pdf: query already in the URL → not repeated', () {
    String textFor(String path) => pdfText(build(logs: [
          log(path, query: {'page': '2'})
        ]).pdf);

    expect(textFor('a?page=2'), isNot(contains('Query')));
    expect(textFor('a'), contains('Query'));
  });

  test('pdf: Hindi comment → drawn as a picture, not lost', () async {
    const note = 'ऑर्डर सबमिट नहीं हुआ 😕';
    final missing = <PdfTextRun>{};
    final first = build(note: note, missing: missing);

    expect(missing.map((r) => r.text), [note]);
    expect(pdfText(first.pdf), contains(r'\u' '0911'));

    final stillMissing = <PdfTextRun>{};
    final pdf = build(
      note: note,
      pictures: await paintTextRuns(missing),
      missing: stillMissing,
    ).pdf;

    expect(stillMissing, isEmpty);
    expect(pdfPictures(pdf), 1);
    expect(pdfText(pdf), isNot(contains(r'\u' '0911')));
  });

  test('pdf: one value with thousands of line breaks → continues on pages', () {
    final value = List.generate(3000, (i) => 'row-$i').join('\n');

    final text = pdfText(build(custom: {'dump': value}).pdf);

    expect(text, contains('row-0\n'));
    expect(text, contains('row-2999\n'));
  });

  test('pdf: 50 large calls → everything included, under 5 s', () {
    final watch = Stopwatch()..start();
    final pdf = build(logs: [
      for (var i = 0; i < 50; i++)
        log('c$i', responseBody: 'start-$i ${'x' * 31900} end-$i'),
    ]).pdf;
    watch.stop();

    final text = pdfText(pdf);
    expect(text, contains('start-49'));
    expect(text, contains('end-49'));
    expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
  });

  test('pdf: cross-reference table → points at every object', () {
    final raw = latin1.decode(build(note: 'x').pdf);
    final xref = int.parse(
        RegExp(r'startxref\n(\d+)\n%%EOF').firstMatch(raw)!.group(1)!);
    final offsets = RegExp(r'^(\d{10}) 00000 n ', multiLine: true)
        .allMatches(raw.substring(xref))
        .map((m) => int.parse(m.group(1)!))
        .toList();

    expect(offsets, isNotEmpty);
    for (var i = 0; i < offsets.length; i++) {
      expect(raw.substring(offsets[i]), startsWith('${i + 1} 0 obj\n'));
    }
  });
}
