import 'dart:convert';
import 'dart:typed_data';

import '../core/redaction/redactor.dart';
import '../domain/entities/api_log_entity.dart';
import '../services/export_formats.dart';
import 'connectivity_tracker.dart';
import 'pdf_writer.dart';
import 'support_report_html.dart';
import 'support_report_pdf.dart';

/// A problem report built from the activity trail and the captured API
/// calls, ready to send to your support or development team.
///
/// Build one with `ApiStudio.buildSupportReport()` to upload it yourself,
/// or let `ApiStudio.shareSupportReport()` share it as one PDF.
class ApiStudioSupportReport {
  /// The whole report as one PDF file: the user's note, key findings, app
  /// and device details, launches, screens, timeline, crashes and every
  /// included API call with its request and response.
  final Uint8List pdf;

  /// Everything, machine-readable: context, timeline, crashes and the full
  /// (redacted) API calls.
  final String json;

  /// The same report for people: a timeline of screens, taps, API calls and
  /// crashes, followed by the details of every failure.
  final String text;

  /// The same report as one self-contained HTML page (no scripts, no
  /// external files): key findings, details, launches, screens, timeline,
  /// crashes and failed calls, laid out for reading on a phone or desktop
  /// and printable to PDF.
  final String html;

  final DateTime generatedAt;

  /// Number of API calls included.
  final int apiCalls;

  /// Number of included API calls that failed.
  final int failedApiCalls;

  /// Number of crashes and reported exceptions in the timeline.
  final int crashes;

  /// Number of timeline entries.
  final int timelineEntries;

  /// Start of the period the report covers, when it was built with
  /// `since`; `null` means everything stored.
  final DateTime? from;

  /// The main problems found, one line each, most important first:
  /// crashes, failed API calls, calls that returned no data, and app
  /// launches that stopped while in use. Handy for an email body or a
  /// ticket title.
  final List<String> findings;

  const ApiStudioSupportReport({
    required this.pdf,
    required this.json,
    required this.text,
    required this.html,
    required this.generatedAt,
    required this.apiCalls,
    required this.failedApiCalls,
    required this.crashes,
    required this.timelineEntries,
    this.from,
    this.findings = const [],
  });

  /// File name stem, e.g. `api_studio_report_20261207_104201`.
  String get fileStem {
    final t = generatedAt.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return 'api_studio_report_${t.year}${two(t.month)}${two(t.day)}_'
        '${two(t.hour)}${two(t.minute)}${two(t.second)}';
  }

  /// One line for a share sheet or email subject.
  String get summary =>
      'Problem report: $apiCalls API calls ($failedApiCalls failed), '
      '$crashes ${crashes == 1 ? 'crash' : 'crashes'}';
}

/// Pure, isolate-safe report builder. Internal.
class SupportReportBuilder {
  SupportReportBuilder._();

  static const int formatVersion = 2;

  /// Most API calls a report carries, each with its request and response.
  /// A larger `maxApiLogs` is lowered to this.
  static const int maxApiLogsLimit = 50;

  static const int _maxFindingsPerKind = 5;

  /// Size cap for each request/response body in the text report. The JSON
  /// report uses the `maxBodyChars` passed to [build].
  static const int _textBodyChars = 4000;
  static const int _textStackChars = 6000;

  /// Builds the report.
  ///
  /// [trail] is oldest first; [logs] are newest first, and at most
  /// [maxApiLogs] of them (never more than [maxApiLogsLimit]) are included,
  /// each with its request and response. [context] holds `app`, `build`,
  /// `device`, `user`, `session_id`, `sdk` and `custom` (your app's own
  /// details); `custom` and the trail are redacted with [redactor].
  ///
  /// [lifecycleTracked] says whether app pause/resume events were recorded;
  /// only then can a launch that stopped while in use be told apart.
  ///
  /// With [since], only trail entries and API calls from the last [since]
  /// before [generatedAt] are included. `null`, zero or negative means
  /// everything.
  ///
  /// [textPictures] and [missingPictures] are for PDF text the standard
  /// fonts lack; see `SupportReportPdf.render`.
  static ApiStudioSupportReport build({
    required List<Map<String, Object?>> trail,
    required List<ApiLogEntity> logs,
    required Redactor redactor,
    required Map<String, Object?> context,
    required DateTime generatedAt,
    String? note,
    int maxApiLogs = maxApiLogsLimit,
    int maxBodyChars = 32 * 1024,
    bool includeBodies = true,
    Duration? since,
    bool lifecycleTracked = false,
    Map<PdfTextRun, PdfPicture> textPictures = const {},
    Set<PdfTextRun>? missingPictures,
  }) {
    final from = (since != null && since > Duration.zero)
        ? generatedAt.toUtc().subtract(since)
        : null;
    if (from != null) {
      trail = [
        for (final e in trail)
          if (_isAtOrAfter(e['timestamp'], from)) e,
      ];
      logs = [
        for (final log in logs)
          if (!log.timestamp.toUtc().isBefore(from)) log,
      ];
    }
    trail = [for (final e in trail) _redactEntry(e, redactor)];
    final outages = offlinePeriods(trail, generatedAt: generatedAt);
    trail = [
      for (final e in trail)
        if (e['category'] == 'http' &&
            e['level'] == 'error' &&
            _hadNoInternet(outages, e['timestamp'], e['data']))
          {...e, 'no_internet': true}
        else
          e,
    ];
    final offlineFailures = trail.where((e) => e['no_internet'] == true).length;
    final offlineTime =
        outages.fold(Duration.zero, (sum, o) => sum + o.to.difference(o.from));
    final custom = _jsonSafe(context['custom']);
    final redactedCustom = custom is Map && custom.isNotEmpty
        ? redactor.redactValue(custom)
        : null;
    final included = logs.take(maxApiLogs.clamp(0, maxApiLogsLimit)).toList();
    final apiLogs = ExportFormats.toJsonList(included, redactor: redactor);
    for (final log in apiLogs) {
      for (final field in const ['requestBody', 'responseBody']) {
        final body = log[field];
        if (!includeBodies) {
          log.remove(field);
        } else if (body is String && body.length > maxBodyChars) {
          log[field] = '${body.substring(0, maxBodyChars)}\n'
              '…[cut for the report: ${body.length} characters in all]';
        }
      }
    }
    for (var i = 0; i < included.length; i++) {
      if (included[i].hasError &&
          _hadNoInternet(outages, apiLogs[i]['timestamp'], {
            'status_code': included[i].statusCode,
            'duration_ms': included[i].durationMs,
          })) {
        apiLogs[i]['noInternet'] = true;
      }
    }
    final failed = [
      for (var i = 0; i < included.length; i++)
        if (included[i].hasError) apiLogs[i],
    ];
    final crashes = [
      for (final e in trail)
        if (e['category'] == 'crash') e,
    ];
    final sessions = {for (final e in trail) e['session_id']}..remove(null);
    final screens = screenStats(trail);
    final launches = launchStats(trail,
        currentSession: context['session_id'],
        lifecycleTracked: lifecycleTracked);
    final empty = [
      for (var i = 0; i < included.length; i++)
        if (includeBodies && _isEmptySuccess(included[i])) apiLogs[i],
    ];
    final findings = _findings(
      crashes: crashes,
      failed: failed,
      empty: empty,
      launches: launches,
      context: context,
      screens: screens,
      trail: trail,
      outages: outages.length,
      offlineTime: offlineTime,
      offlineFailures: offlineFailures,
    );

    final summary = <String, Object?>{
      'api_calls': included.length,
      'failed_api_calls': failed.length,
      'crashes': crashes.length,
      'timeline_entries': trail.length,
      'sessions': sessions.length,
      'screens_visited':
          trail.where((e) => e['category'] == 'navigation').length,
      'taps': trail.where((e) => e['category'] == 'tap').length,
      'timeline_api_calls': trail.where((e) => e['category'] == 'http').length,
      'timeline_failed_api_calls': trail
          .where((e) => e['category'] == 'http' && e['level'] == 'error')
          .length,
      'empty_responses': empty.length,
      'times_without_internet': outages.length,
      'without_internet_ms': offlineTime.inMilliseconds,
      'api_calls_failed_without_internet': offlineFailures,
      'launches_stopped_while_in_use':
          launches.where((l) => l['ended'] == 'in_use').length,
      if (trail.isNotEmpty) 'from': trail.first['timestamp'],
      if (trail.isNotEmpty) 'to': trail.last['timestamp'],
    };

    final jsonReport = <String, Object?>{
      'report': {
        'format': 'api_studio_support_report',
        'version': formatVersion,
        'generated_at': generatedAt.toUtc().toIso8601String(),
        if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
        if (from != null) 'since': from.toIso8601String(),
        if (context['sdk'] != null) 'sdk': context['sdk'],
      },
      for (final key in const ['app', 'build', 'device', 'user', 'session_id'])
        if (context[key] != null) key: context[key],
      if (redactedCustom != null) 'custom': redactedCustom,
      'findings': findings,
      'summary': summary,
      'launches': launches,
      'screens': screens,
      'timeline': trail,
      'crashes': crashes,
      'api_logs': apiLogs,
    };

    return ApiStudioSupportReport(
      pdf: SupportReportPdf.render(jsonReport,
          pictures: textPictures, missing: missingPictures),
      json: const JsonEncoder.withIndent('  ').convert(jsonReport),
      text: _text(
        trail: trail,
        crashes: crashes,
        apiLogs: apiLogs,
        failed: failed,
        context: context,
        summary: summary,
        screens: screens,
        launches: launches,
        findings: findings,
        custom: redactedCustom,
        generatedAt: generatedAt,
        from: from,
        note: note,
      ),
      html: SupportReportHtml.render(report: jsonReport, failedIndexes: {
        for (var i = 0; i < included.length; i++)
          if (included[i].hasError) i,
      }),
      generatedAt: generatedAt,
      apiCalls: included.length,
      failedApiCalls: failed.length,
      crashes: crashes.length,
      timelineEntries: trail.length,
      from: from,
      findings: findings,
    );
  }

  /// [value] in a form JSON can always encode: `DateTime`s become ISO
  /// strings, anything else unknown its `toString()`. Your app's details
  /// can hold any value without breaking the report.
  static Object? _jsonSafe(Object? value) {
    if (value == null) return null;
    try {
      return jsonDecode(jsonEncode(value, toEncodable: (Object? o) {
        if (o is DateTime) return o.toIso8601String();
        if (o is Duration) return o.toString();
        if (o is Enum) return o.name;
        return o.toString();
      }));
    } catch (_) {
      return value.toString();
    }
  }

  /// Re-applies redaction to a stored trail entry: free text, `data`
  /// (crash `extra`, tags, breadcrumb data) and crash messages and stacks.
  static Map<String, Object?> _redactEntry(
      Map<String, Object?> e, Redactor redactor) {
    final message = e['message'];
    final data = e['data'];
    Object? redactedData = data;
    if (data is Map) {
      final value = redactor.redactValue(data);
      redactedData = value is Map
          ? {
              for (final d in value.entries)
                '${d.key}': d.value is String
                    ? redactor.redactText(d.value as String)
                    : d.value,
            }
          : value;
    }
    return {
      ...e,
      if (message is String) 'message': redactor.redactText(message),
      if (data != null) 'data': redactedData,
    };
  }

  /// A successful call whose response carried no data: no body, or an
  /// empty JSON object or list. Often why a user "sees nothing".
  static bool _isEmptySuccess(ApiLogEntity log) {
    final status = log.statusCode;
    if (status == null || status < 200 || status >= 300 || status == 204) {
      return false;
    }
    final body = log.responseBody?.trim();
    return body == null ||
        body.isEmpty ||
        body == '[]' ||
        body == '{}' ||
        body == 'null' ||
        body == '""';
  }

  // ── Internet ───────────────────────────────────────────────────────────

  /// When the internet was missing, from the `network` entries of [trail]
  /// (oldest first). An outage still open at the end of a launch ends with
  /// that launch's last entry, or at [generatedAt] for the last launch.
  static List<({DateTime from, DateTime to})> offlinePeriods(
    List<Map<String, Object?>> trail, {
    required DateTime generatedAt,
  }) {
    final out = <({DateTime from, DateTime to})>[];
    DateTime? from;
    DateTime? last;
    Object? session;
    void close(DateTime? to) {
      final start = from;
      if (start != null) {
        out.add((
          from: start,
          to: to == null || to.isBefore(start) ? start : to,
        ));
      }
      from = null;
    }

    for (final e in trail) {
      final time = DateTime.tryParse('${e['timestamp']}');
      if (e['session_id'] != session) {
        close(last);
        session = e['session_id'];
      }
      final data = e['data'];
      if (e['category'] == 'network' && data is Map) {
        if (data['online'] == false) from ??= time;
        if (data['online'] == true) close(time);
      }
      last = time ?? last;
    }
    close(generatedAt);
    return out;
  }

  /// Whether a call that got no response ran, at least partly, during one
  /// of [outages].
  static bool _hadNoInternet(List<({DateTime from, DateTime to})> outages,
      Object? timestamp, Object? data) {
    if (outages.isEmpty || data is! Map) return false;
    final status = data['status_code'];
    if (status != null && status != 0) return false;
    final start = DateTime.tryParse('$timestamp');
    if (start == null) return false;
    final ms = data['duration_ms'];
    final end = start.add(Duration(milliseconds: ms is int ? ms : 0));
    return outages.any((o) => !end.isBefore(o.from) && !start.isAfter(o.to));
  }

  // ── Launches ───────────────────────────────────────────────────────────

  /// One entry per app launch in [trail] (oldest first): when it started
  /// and stopped, the app version, what happened, and how it ended:
  ///
  /// * `current`: the launch this report was made from.
  /// * `background`: last seen going to the background (normal).
  /// * `after_crash`: the last thing recorded was a crash or error.
  /// * `in_use`: stopped while the app was in use, with no background
  ///   event: a native crash, ANR, out-of-memory kill or force stop.
  ///   Only reported when [lifecycleTracked].
  /// * `unknown`: no lifecycle events to tell.
  static List<Map<String, Object?>> launchStats(
    List<Map<String, Object?>> trail, {
    Object? currentSession,
    bool lifecycleTracked = false,
  }) {
    final launches = <Map<String, Object?>>[];
    List<Map<String, Object?>> group = [];
    void flush() {
      if (group.isEmpty) return;
      final session = group.first['session_id'];
      // A network check can finish just after the app was paused; it says
      // nothing about how the launch ended.
      final last = group.lastWhere((e) => e['category'] != 'network',
          orElse: () => group.last);
      Object? app;
      String? lastScreen;
      for (final e in group) {
        if (e['category'] == 'app' && e['message'] == 'App started') {
          final data = e['data'];
          if (data is Map && data.isNotEmpty) app = data;
        }
        if (e['category'] == 'navigation') {
          final data = e['data'];
          lastScreen = data is Map && data['to'] != null
              ? '${data['to']}'
              : _navigationTarget('${e['message']}');
        }
      }
      final String ended;
      if (session != null && session == currentSession) {
        ended = 'current';
      } else if (last['category'] == 'app' && last['message'] == 'App paused') {
        ended = 'background';
      } else if (last['category'] == 'crash') {
        ended = 'after_crash';
      } else if (lifecycleTracked) {
        ended = 'in_use';
      } else {
        ended = 'unknown';
      }
      launches.add({
        'session_id': session,
        'started_at': group.first['timestamp'],
        'ended_at': last['timestamp'],
        if (app != null) 'app': app,
        'events': group.length,
        'crashes': group.where((e) => e['category'] == 'crash').length,
        'failed_api_calls': group
            .where((e) => e['category'] == 'http' && e['level'] == 'error')
            .length,
        if (lastScreen != null) 'last_screen': lastScreen,
        'ended': ended,
      });
      group = [];
    }

    Object? session;
    for (final e in trail) {
      if (group.isNotEmpty && e['session_id'] != session) flush();
      session = e['session_id'];
      group.add(e);
    }
    flush();
    return launches;
  }

  // ── Findings ───────────────────────────────────────────────────────────

  static List<String> _findings({
    required List<Map<String, Object?>> crashes,
    required List<Map<String, Object?>> failed,
    required List<Map<String, Object?>> empty,
    required List<Map<String, Object?>> launches,
    required Map<String, Object?> context,
    required List<Map<String, Object?>> screens,
    required List<Map<String, Object?>> trail,
    required int outages,
    required Duration offlineTime,
    required int offlineFailures,
  }) {
    final hasTrail = trail.isNotEmpty;
    final out = <String>[];

    // Crashes, newest first.
    for (final e in crashes.reversed.take(_maxFindingsPerKind)) {
      final data =
          e['data'] is Map ? e['data']! as Map : const <Object?, Object?>{};
      final kind = data['fatal'] == true
          ? 'Crash'
          : data['handled'] == true
              ? 'Reported error'
              : 'Error';
      out.add('$kind: ${e['message']}'
          '${e['screen'] != null ? ' on ${e['screen']}' : ''}'
          ' at ${_isoTime(e['timestamp'])}');
    }
    if (crashes.length > _maxFindingsPerKind) {
      out.add('…and ${crashes.length - _maxFindingsPerKind} more '
          'crashes/errors (see CRASHES).');
    }

    for (final l in launches.where((l) => l['ended'] == 'in_use')) {
      out.add('App stopped while in use at ${_isoTime(l['ended_at'])}'
          '${l['last_screen'] != null ? ' on ${l['last_screen']}' : ''}'
          ' (launch ${_short(l['session_id'])}): no crash was caught, so '
          'likely a native crash, ANR, out-of-memory kill or force stop.');
    }

    if (outages > 0) {
      out.add('No internet ${outages == 1 ? 'once' : '$outages times'}, for '
          'about ${ConnectivityTracker.formatDuration(offlineTime)} in all'
          '${offlineFailures > 0 ? ': $offlineFailures API '
              '${offlineFailures == 1 ? 'call' : 'calls'} failed during '
              'that time' : ''}.');
    }

    void grouped(List<Map<String, Object?>> logs, String Function(int) what) {
      final groups = <String, List<Map<String, Object?>>>{};
      for (final log in logs) {
        final url = '${log['url']}'.split('?').first;
        final key = '${log['method']} $url → '
            '${log['statusCode'] ?? 'no response'}';
        groups.putIfAbsent(key, () => []).add(log);
      }
      final keys = groups.keys.toList()
        ..sort((a, b) => groups[b]!.length.compareTo(groups[a]!.length));
      for (final key in keys.take(_maxFindingsPerKind)) {
        final list = groups[key]!; // newest first
        final error = list.first['errorMessage'];
        out.add('$key ${what(list.length)}, last at '
            '${_isoTime(list.first['timestamp'])}'
            '${error != null ? ': ${_cap('$error', 200)}' : ''}');
      }
      if (keys.length > _maxFindingsPerKind) {
        out.add('…and ${keys.length - _maxFindingsPerKind} more endpoints.');
      }
    }

    // The timeline reaches further back than the stored API calls, so
    // failures are counted from it when it has any API calls.
    final trailFailed = [
      for (final e in trail.reversed) // newest first, like the logs
        if (e['category'] == 'http' && e['level'] == 'error')
          {
            'method': (e['data'] as Map?)?['method'],
            'url': (e['data'] as Map?)?['url'],
            'statusCode': switch ((e['data'] as Map?)?['status_code']) {
              0 || null => null,
              final Object code => code,
            },
            'timestamp': e['timestamp'],
            'errorMessage': (e['data'] as Map?)?['error'],
          },
    ];
    final trailHasApiCalls = trail.any((e) => e['category'] == 'http');
    grouped(trailHasApiCalls ? trailFailed : failed,
        (n) => 'failed${n > 1 ? ' ×$n' : ''}');
    grouped(empty, (n) => 'returned no data${n > 1 ? ' ×$n' : ''}');

    if (out.isEmpty) {
      out.add('No crashes, failed API calls, empty responses or unexpected '
          'stops in this period.');
    }

    // Gaps in what was recorded, so nobody hunts for missing data.
    if (context['app'] == null) {
      out.add('Setup: app version unknown. Pass appVersion and appBuild to '
          'ApiStudio.initialize.');
    }
    if (!hasTrail) {
      out.add('Setup: no activity recorded. Pass activityTrail to '
          'ApiStudio.initialize.');
    } else if (screens.every((s) => s['visits'] == 0)) {
      out.add('Setup: no screens recorded. Add ApiStudioNavigatorObserver '
          'and give routes a RouteSettings.name.');
    }
    return out;
  }

  static bool _isAtOrAfter(Object? iso, DateTime from) {
    final t = DateTime.tryParse('$iso');
    return t != null && !t.isBefore(from);
  }

  // ── Screen analytics ───────────────────────────────────────────────────

  /// Per-screen numbers from a trail (oldest first): visits, time on
  /// screen, taps, API calls, failed API calls and crashes. Most visited
  /// first.
  ///
  /// Time on a screen runs from the navigation to it until the next
  /// navigation, the app going to the background, or the last event of
  /// that launch. Time in the background is not counted.
  static List<Map<String, Object?>> screenStats(
      List<Map<String, Object?>> trail) {
    final stats = <String, _ScreenStats>{};
    _ScreenStats of(String name) => stats.putIfAbsent(name, _ScreenStats.new);

    String? current;
    DateTime? enteredAt; // null while in the background
    DateTime? lastTime;
    Object? session;
    var first = true;

    void close(DateTime? at) {
      final start = enteredAt;
      final screen = current;
      if (screen != null && start != null && at != null && at.isAfter(start)) {
        of(screen).time += at.difference(start);
      }
      enteredAt = null;
    }

    for (final e in trail) {
      final time = DateTime.tryParse('${e['timestamp']}');
      if (first || e['session_id'] != session) {
        // A new launch: the previous one ended with its last event.
        close(lastTime);
        current = null;
        session = e['session_id'];
        first = false;
      }
      final category = e['category'];
      final data =
          e['data'] is Map ? e['data']! as Map : const <Object?, Object?>{};
      final screen = e['screen'];

      if (category == 'navigation') {
        final to = data['to'] ?? _navigationTarget('${e['message']}');
        if (to != null) {
          close(time);
          final name = '$to';
          current = name;
          enteredAt = time;
          of(name).visits++;
        }
      } else if (category == 'app') {
        final message = e['message'];
        if (message == 'App paused') close(time);
        if (message == 'App resumed' && current != null) enteredAt = time;
      } else if (screen is String) {
        final s = of(screen);
        if (category == 'tap') s.taps++;
        if (category == 'http') {
          s.apiCalls++;
          if (e['level'] == 'error') s.failedApiCalls++;
        }
        if (category == 'crash') s.crashes++;
      }
      if (time != null) lastTime = time;
    }
    close(lastTime);

    final names = stats.keys.toList()
      ..sort((a, b) {
        final byVisits = stats[b]!.visits.compareTo(stats[a]!.visits);
        return byVisits != 0
            ? byVisits
            : stats[b]!.time.compareTo(stats[a]!.time);
      });
    return [
      for (final name in names)
        {
          'screen': name,
          'visits': stats[name]!.visits,
          'time_on_screen_ms': stats[name]!.time.inMilliseconds,
          'taps': stats[name]!.taps,
          'api_calls': stats[name]!.apiCalls,
          'failed_api_calls': stats[name]!.failedApiCalls,
          'crashes': stats[name]!.crashes,
        },
    ];
  }

  /// `push → OrderRoute` → `OrderRoute`, for entries without `data.to`.
  static String? _navigationTarget(String message) {
    final i = message.indexOf('→ ');
    if (i < 0) return null;
    final name = message.substring(i + 2).trim();
    return name.isEmpty ? null : name;
  }

  // ── Text report ────────────────────────────────────────────────────────

  static String _text({
    required List<Map<String, Object?>> trail,
    required List<Map<String, Object?>> crashes,
    required List<Map<String, Object?>> apiLogs,
    required List<Map<String, Object?>> failed,
    required Map<String, Object?> context,
    required Map<String, Object?> summary,
    required List<Map<String, Object?>> screens,
    required List<Map<String, Object?>> launches,
    required List<String> findings,
    required Object? custom,
    required DateTime generatedAt,
    DateTime? from,
    String? note,
  }) {
    final b = StringBuffer()
      ..writeln('API Studio — Problem report')
      ..writeln('=' * 60)
      ..writeln('Generated : ${_time(generatedAt)}')
      ..writeln(
          'Period    : ${from == null ? 'everything stored on the device' : 'since ${_time(from)} (${_duration(generatedAt.difference(from))})'}');
    if (note != null && note.trim().isNotEmpty) {
      b.writeln('Note      : ${note.trim()}');
    }
    final app = context['app'];
    final build = context['build'];
    b.writeln('App       : ${[
      if (app is Map) ...[
        app['version'],
        if (app['build'] != null) '(${app['build']})',
        if (app['flavor'] != null) '· ${app['flavor']}',
      ] else
        'version unknown',
      if (build is Map && build['mode'] != null) '· ${build['mode']} build',
    ].whereType<Object>().join(' ')}');
    final device = context['device'];
    if (device is Map && device.isNotEmpty) {
      b.writeln('Device    : ${[
        device['os'],
        device['os_version'],
        device['locale'],
      ].whereType<Object>().join(' · ')}');
    }
    final user = context['user'];
    if (user is Map && user.isNotEmpty) {
      b.writeln('User      : ${user.values.join(' · ')}');
    }
    b
      ..writeln('Session   : ${context['session_id']} (current launch)')
      ..writeln('Summary   : ${summary['screens_visited']} screen changes · '
          '${summary['taps']} taps · '
          '${summary['timeline_api_calls']} API calls in the timeline '
          '(${summary['timeline_failed_api_calls']} failed) · '
          '${_count(summary['crashes'], 'crash/error', 'crashes/errors')}')
      ..writeln('Details   : the newest ${summary['api_calls']} API calls '
          '(${summary['failed_api_calls']} failed) with headers and bodies');

    _section(b, 'KEY FINDINGS');
    for (final f in findings) {
      b.writeln('• $f');
    }

    if (custom is Map && custom.isNotEmpty) {
      _section(b, 'APP DETAILS');
      _keyValues(b, custom);
    }

    _section(b, 'DEVICE & BUILD');
    for (final (label, value) in [
      ('App', app),
      ('Build', build),
      ('Device', device),
      ('SDK', context['sdk']),
    ]) {
      if (value is Map && value.isNotEmpty) {
        b.writeln('$label:');
        _keyValues(b, value, indent: '  ');
      }
    }

    _section(b, 'LAUNCHES (${launches.length}, oldest first)');
    if (launches.isEmpty) b.writeln('None recorded.');
    for (final l in launches) {
      final launchApp = l['app'];
      b.writeln('${_short(l['session_id'])}  '
          '${_isoTime(l['started_at'])} → ${_isoTime(l['ended_at'])}'
          '${launchApp is Map && launchApp['version'] != null ? '  v${launchApp['version']}${launchApp['build'] != null ? ' (${launchApp['build']})' : ''}' : ''}'
          '  · ${l['events']} events · '
          '${_count(l['crashes'], 'crash', 'crashes')} · '
          '${_count(l['failed_api_calls'], 'failed API call', 'failed API calls')}'
          '${l['last_screen'] != null ? ' · last screen ${l['last_screen']}' : ''}'
          '  · ${_endedLabel(l['ended'])}');
    }

    _section(b, 'SCREENS (${screens.length}, most visited first)');
    if (screens.isEmpty) {
      b.writeln('No screens recorded. Is ApiStudioNavigatorObserver added '
          'to your MaterialApp?');
    } else {
      final width = screens
          .map((s) => '${s['screen']}'.length)
          .fold(6, (a, b) => a > b ? a : b)
          .clamp(6, 40);
      b.writeln('${'Screen'.padRight(width)}  Visits  Time      Taps  '
          'API calls (failed)  Crashes');
      for (final s in screens) {
        var name = '${s['screen']}';
        if (name.length > width) name = '${name.substring(0, width - 1)}…';
        final api = '${s['api_calls']} (${s['failed_api_calls']})';
        b.writeln('${name.padRight(width)}  '
            '${'${s['visits']}'.padLeft(6)}  '
            '${_duration(Duration(milliseconds: s['time_on_screen_ms']! as int)).padRight(8)}  '
            '${'${s['taps']}'.padLeft(4)}  '
            '${api.padRight(18)}  '
            '${s['crashes']}');
      }
    }

    _section(b, 'TIMELINE (oldest first)');
    if (trail.isEmpty) {
      b.writeln('No activity recorded. Is the activity trail turned on?');
    }
    final stoppedInUse = {
      for (final l in launches)
        if (l['ended'] == 'in_use') l['session_id'],
    };
    Object? session;
    void endLaunch() {
      if (stoppedInUse.contains(session)) {
        b.writeln('    ⚠ App stopped here while in use (no crash caught: '
            'native crash, ANR, out-of-memory or force stop?)');
      }
    }

    for (final e in trail) {
      if (e['session_id'] != session) {
        if (session != null) endLaunch();
        session = e['session_id'];
        final current = session == context['session_id'];
        b.writeln('--- App launch ${_short(session)}'
            '${current ? ' (current)' : ''} ---');
      }
      b.writeln(_timelineLine(e));
    }
    endLaunch();

    _section(b, 'CRASHES (${crashes.length})');
    if (crashes.isEmpty) b.writeln('None.');
    for (var i = 0; i < crashes.length; i++) {
      final e = crashes[i];
      final data =
          e['data'] is Map ? e['data']! as Map : const <String, Object?>{};
      b
        ..writeln('#${i + 1} ${_entryTime(e)} · '
            '${data['fatal'] == true ? 'fatal' : data['handled'] == true ? 'reported' : 'error'}'
            '${e['screen'] != null ? ' · on ${e['screen']}' : ''}')
        ..writeln(e['message']);
      final stack = data['stack_trace'];
      if (stack is String && stack.isNotEmpty) {
        b.writeln(_cap(stack, _textStackChars));
      }
      b.writeln('-' * 60);
    }

    final failedSet = Set<Map<String, Object?>>.identity()..addAll(failed);
    bool isFailed(Map<String, Object?> log) => failedSet.contains(log);

    _section(
        b,
        'API CALLS (${apiLogs.length}, newest first, '
        '${failed.length} failed)');
    if (apiLogs.isEmpty) b.writeln('None.');
    for (var i = 0; i < apiLogs.length; i++) {
      final log = apiLogs[i];
      b.writeln('${'#${i + 1}'.padRight(4)}${isFailed(log) ? '✗' : '✓'} '
          '${_isoTime(log['timestamp'])}  ${log['method']} '
          '${log['statusCode'] ?? '---'}  ${log['durationMs'] ?? '?'} ms  '
          '${log['url']}');
    }

    _section(b, 'API CALL DETAILS (request and response, newest first)');
    for (var i = 0; i < apiLogs.length; i++) {
      final log = apiLogs[i];
      b
        ..writeln('#${i + 1}${isFailed(log) ? ' ✗ FAILED' : ''} · '
            '${_isoTime(log['timestamp'])} · '
            '${log['method']} ${log['url']}')
        ..writeln('Status: ${log['statusCode'] ?? 'no response'} · '
            '${log['durationMs'] ?? '?'} ms');
      if (log['errorMessage'] != null) {
        b.writeln('Error: ${log['errorMessage']}');
      }
      _block(b, 'Request headers', log['requestHeaders']);
      _block(b, 'Query', log['queryParams']);
      _block(b, 'Request body', log['requestBody']);
      _block(b, 'Response headers', log['responseHeaders']);
      _block(b, 'Response body', log['responseBody']);
      b.writeln('-' * 60);
    }
    return b.toString();
  }

  static String _timelineLine(Map<String, Object?> e) {
    final category = '${e['category']}';
    final data =
        e['data'] is Map ? e['data']! as Map : const <String, Object?>{};
    final String tag;
    var message = '${e['message']}';
    switch (category) {
      case 'navigation':
        tag = 'SCREEN';
      case 'tap':
        tag = 'TAP';
      case 'http':
        tag = e['level'] == 'error' ? 'API ✗' : 'API ✓';
        final status = data['status_code'];
        message = '${data['method'] ?? ''} ${data['url'] ?? ''} '
                '${status == null || status == 0 ? 'failed' : status}'
                '${data['duration_ms'] != null ? ' · ${data['duration_ms']} ms' : ''}'
                '${data['error'] != null ? ' · ${data['error']}' : ''}'
                '${e['no_internet'] == true ? ' · no internet' : ''}'
            .trim();
      case 'crash':
        tag = e['level'] == 'fatal' ? 'CRASH' : 'ERROR';
      case 'app':
        tag = 'APP';
      default:
        tag = category.toUpperCase();
    }
    final screen = e['screen'];
    return '${_entryTime(e)}  ${tag.padRight(7)} $message'
        '${screen != null && category != 'app' ? '  @$screen' : ''}';
  }

  static String _count(Object? n, String one, String many) =>
      '$n ${n == 1 ? one : many}';

  static String _endedLabel(Object? ended) => switch (ended) {
        'current' => 'current launch',
        'background' => 'went to the background',
        'in_use' => '⚠ stopped while in use',
        'after_crash' => '⚠ closed right after a crash',
        _ => 'end not known',
      };

  static void _keyValues(StringBuffer b, Map<dynamic, dynamic> map,
      {String indent = ''}) {
    for (final e in map.entries) {
      final value = e.value;
      final String text;
      if (value is List && value.every((v) => v is! Map && v is! List)) {
        text = value.isEmpty ? 'none' : value.join(', ');
      } else if (value is Map || value is List) {
        text = const JsonEncoder.withIndent('  ').convert(value);
      } else {
        text = '$value';
      }
      b.writeln('$indent${e.key}: ${_cap(text, _textBodyChars)}');
    }
  }

  static void _section(StringBuffer b, String title) => b
    ..writeln()
    ..writeln('=== $title ===');

  static void _block(StringBuffer b, String label, Object? value) {
    if (value == null) return;
    if (value is Map && value.isEmpty) return;
    if (value is String && value.isEmpty) return;
    final text = value is String
        ? value
        : const JsonEncoder.withIndent('  ').convert(value);
    b
      ..writeln('$label:')
      ..writeln(_cap(text, _textBodyChars));
  }

  static String _cap(String value, int max) => value.length <= max
      ? value
      : '${value.substring(0, max)}\n…[${value.length - max} more characters]';

  /// `1h 02m`, `3m 05s`, `12s`, `<1s`.
  static String _duration(Duration d) {
    String two(int v) => v.toString().padLeft(2, '0');
    if (d.inDays > 0) return '${d.inDays}d ${two(d.inHours % 24)}h';
    if (d.inHours > 0) return '${d.inHours}h ${two(d.inMinutes % 60)}m';
    if (d.inMinutes > 0) return '${d.inMinutes}m ${two(d.inSeconds % 60)}s';
    if (d.inSeconds > 0) return '${d.inSeconds}s';
    return '<1s';
  }

  static String _short(Object? session) {
    final s = '${session ?? '?'}';
    return s.length > 8 ? s.substring(0, 8) : s;
  }

  static String _entryTime(Map<String, Object?> e) => _isoTime(e['timestamp']);

  static String _isoTime(Object? iso) {
    final t = DateTime.tryParse('$iso');
    return t == null ? '$iso' : _time(t);
  }

  /// Local time, `2026-12-07 10:42:01.123`.
  static String _time(DateTime t) {
    final l = t.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${l.year}-${two(l.month)}-${two(l.day)} '
        '${two(l.hour)}:${two(l.minute)}:${two(l.second)}.'
        '${l.millisecond.toString().padLeft(3, '0')}';
  }
}

class _ScreenStats {
  int visits = 0;
  Duration time = Duration.zero;
  int taps = 0;
  int apiCalls = 0;
  int failedApiCalls = 0;
  int crashes = 0;
}
