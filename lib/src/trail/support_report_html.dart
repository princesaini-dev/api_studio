import 'dart:convert';

/// Renders a support report as one self-contained HTML page: no scripts,
/// no external files, readable on a phone and printable to PDF. Internal;
/// isolate-safe.
///
/// Everything from the report (the user's note, URLs, bodies, stack
/// traces) is HTML-escaped, so a response body cannot inject markup.
class SupportReportHtml {
  SupportReportHtml._();

  /// Size cap for each body and stack trace on the page. The JSON file
  /// keeps the longer version.
  static const int _maxBlockChars = 6000;

  /// [report] is the JSON report before encoding (see
  /// `SupportReportBuilder.build`); [failedIndexes] are the positions of
  /// its failed `api_logs`.
  static String render({
    required Map<String, Object?> report,
    required Set<int> failedIndexes,
  }) {
    final meta = _map(report['report']);
    final app = _map(report['app']);
    final build = _map(report['build']);
    final device = _map(report['device']);
    final user = _map(report['user']);
    final custom = _map(report['custom']);
    final summary = _map(report['summary']);
    final findings = _list(report['findings']).map((f) => '$f').toList();
    final launches = _list(report['launches']).map(_map).toList();
    final screens = _list(report['screens']).map(_map).toList();
    final timeline = _list(report['timeline']).map(_map).toList();
    final crashes = _list(report['crashes']).map(_map).toList();
    final apiLogs = _list(report['api_logs']).map(_map).toList();
    final currentSession = report['session_id'];

    final b = StringBuffer()
      ..write('<!DOCTYPE html><html lang="en"><head><meta charset="utf-8">'
          '<meta name="viewport" content="width=device-width,initial-scale=1">'
          '<title>Problem report ${_e(_appLine(app, build))}</title>'
          '<style>$_css</style></head><body><main>');

    // ── Header ──────────────────────────────────────────────────────────
    b
      ..write('<p class="eyebrow">API Studio · Problem report</p>')
      ..write('<h1>${_e(_appLine(app, build))}</h1>')
      ..write('<p class="muted">Generated ${_e(_time(meta['generated_at']))}'
          '${meta['since'] != null ? ' · since ${_e(_time(meta['since']))}' : ' · everything stored on the device'}'
          '${user.isNotEmpty ? ' · from ${_e(user.values.join(' · '))}' : ''}'
          '${device['os'] != null ? ' · ${_e(device['os'])} ${_e(device['os_version'] ?? '')}' : ''}'
          '</p>');
    final note = meta['note'];
    if (note != null) {
      b.write('<div class="note"><span class="label">User\'s note</span>'
          '<p>“${_e(note)}”</p></div>');
    }

    // ── Tiles ───────────────────────────────────────────────────────────
    b.write('<div class="tiles">');
    for (final (label, value, tone) in [
      ('App launches', summary['sessions'], ''),
      ('Screens opened', summary['screens_visited'], ''),
      ('Taps', summary['taps'], ''),
      ('API calls', summary['timeline_api_calls'], ''),
      ('Failed calls', summary['timeline_failed_api_calls'], 'bad'),
      ('Empty responses', summary['empty_responses'], 'warn'),
      ('Crashes', summary['crashes'], 'bad'),
    ]) {
      final n = value is num ? value : 0;
      b.write('<div class="tile${n > 0 && tone.isNotEmpty ? ' $tone' : ''}">'
          '<b>${_e(value ?? 0)}</b><span>${_e(label)}</span></div>');
    }
    b.write('</div>');

    // ── Findings ────────────────────────────────────────────────────────
    b.write('<h2>Key findings</h2><ul class="findings">');
    for (final f in findings) {
      final (tag, tone) = f.startsWith('Setup')
          ? ('Setup', 'info')
          : f.startsWith('No crashes')
              ? ('OK', 'ok')
              : f.startsWith('Crash') ||
                      f.startsWith('Error') ||
                      f.startsWith('Reported error') ||
                      f.startsWith('App stopped') ||
                      f.contains(' failed')
                  ? ('Problem', 'bad')
                  : ('Check', 'warn');
      b.write('<li class="$tone"><span class="tag">$tag</span>${_e(f)}</li>');
    }
    b.write('</ul>');

    // ── Details ─────────────────────────────────────────────────────────
    b.write('<div class="cols">');
    if (custom.isNotEmpty) {
      b.write('<section><h2>App details</h2>');
      _kv(b, custom);
      b.write('</section>');
    }
    b.write('<section><h2>Device &amp; build</h2>');
    _kv(b, {
      for (final e in app.entries) 'app_${e.key}': e.value,
      for (final e in build.entries) 'build_${e.key}': e.value,
      ...device,
      if (report['session_id'] != null) 'session_id': report['session_id'],
      if (_map(meta['sdk'])['version'] case final Object version)
        'api_studio': version,
    });
    b.write('</section></div>');

    // ── Launches ────────────────────────────────────────────────────────
    b.write('<h2>App launches</h2>');
    if (launches.isEmpty) {
      b.write('<p class="muted">None recorded.</p>');
    } else {
      b.write('<div class="scroll"><table><thead><tr><th>Launch</th>'
          '<th>Started → ended</th><th>Version</th><th>Events</th>'
          '<th>Crashes</th><th>Failed API</th><th>Last screen</th>'
          '<th>How it ended</th></tr></thead><tbody>');
      for (final l in launches) {
        final a = _map(l['app']);
        final (label, tone) = switch (l['ended']) {
          'current' => ('current launch', ''),
          'background' => ('went to the background', 'ok'),
          'after_crash' => ('closed right after a crash', 'bad'),
          'in_use' => (
              'stopped while in use: native crash, ANR, out-of-memory or '
                  'force stop?',
              'bad'
            ),
          _ => ('not known', 'muted'),
        };
        b.write('<tr><td class="mono">${_e(_short(l['session_id']))}</td>'
            '<td class="nowrap">${_e(_time(l['started_at']))} → '
            '${_e(_clock(l['ended_at']))}</td>'
            '<td>${a['version'] != null ? _e('${a['version']}${a['build'] != null ? ' (${a['build']})' : ''}') : '–'}</td>'
            '<td>${_e(l['events'])}</td>'
            '<td${_n(l['crashes']) > 0 ? ' class="bad"' : ''}>${_e(l['crashes'])}</td>'
            '<td${_n(l['failed_api_calls']) > 0 ? ' class="bad"' : ''}>${_e(l['failed_api_calls'])}</td>'
            '<td>${_e(l['last_screen'] ?? '')}</td>'
            '<td class="$tone">${_e(label)}</td></tr>');
      }
      b.write('</tbody></table></div>');
    }

    // ── Screens ─────────────────────────────────────────────────────────
    b.write('<h2>Screens <small>most visited first · background time not '
        'counted</small></h2>');
    if (screens.isEmpty) {
      b.write('<p class="muted">No screens recorded. Add '
          'ApiStudioNavigatorObserver and name your routes.</p>');
    } else {
      b.write('<div class="scroll"><table><thead><tr><th>Screen</th>'
          '<th>Visits</th><th>Time on screen</th><th>Taps</th>'
          '<th>API calls</th><th>Failed</th><th>Crashes</th></tr></thead>'
          '<tbody>');
      for (final s in screens) {
        b.write('<tr><td>${_e(s['screen'])}</td><td>${_e(s['visits'])}</td>'
            '<td>${_e(_duration(_n(s['time_on_screen_ms'])))}</td>'
            '<td>${_e(s['taps'])}</td><td>${_e(s['api_calls'])}</td>'
            '<td${_n(s['failed_api_calls']) > 0 ? ' class="bad"' : ''}>${_e(s['failed_api_calls'])}</td>'
            '<td${_n(s['crashes']) > 0 ? ' class="bad"' : ''}>${_e(s['crashes'])}</td></tr>');
      }
      b.write('</tbody></table></div>');
    }

    // ── Timeline ────────────────────────────────────────────────────────
    b.write('<h2>Timeline <small>oldest first · what the user did, step by '
        'step</small></h2>');
    if (timeline.isEmpty) {
      b.write('<p class="muted">No activity recorded.</p>');
    } else {
      final ended = {for (final l in launches) l['session_id']: l['ended']};
      b.write('<div class="scroll"><table class="timeline"><thead><tr>'
          '<th>Time</th><th>Event</th><th>What happened</th><th>Screen</th>'
          '</tr></thead><tbody>');
      Object? session;
      var first = true;
      void endLaunch() {
        final how = ended[session];
        if (how == 'after_crash' || how == 'in_use') {
          b.write('<tr class="stop"><td colspan="4">⚠ The app '
              '${how == 'after_crash' ? 'closed here, right after the crash' : 'stopped here while in use, with no crash caught'}'
              '.</td></tr>');
        }
      }

      for (final e in timeline) {
        if (first || e['session_id'] != session) {
          if (!first) endLaunch();
          first = false;
          session = e['session_id'];
          b.write('<tr class="launch"><td colspan="4">App launch '
              '${_e(_short(session))}'
              '${session == currentSession ? ' (current, report sent from here)' : ''}'
              '</td></tr>');
        }
        final (tag, tone, message) = _event(e);
        final bad = tone == 'bad';
        final screen = e['category'] == 'navigation' || e['category'] == 'app'
            ? null
            : e['screen'];
        b.write('<tr${bad ? ' class="row-bad"' : ''}>'
            '<td class="mono nowrap">${_e(_clock(e['timestamp']))}</td>'
            '<td><span class="ev $tone">${_e(tag)}</span></td>'
            '<td>${_e(message)}'
            '${screen != null ? '<span class="where">on ${_e(screen)}</span>' : ''}</td>'
            '<td>${_e(screen ?? '')}</td></tr>');
      }
      endLaunch();
      b.write('</tbody></table></div>');
    }

    // ── Crashes ─────────────────────────────────────────────────────────
    b.write('<h2>Crashes &amp; errors (${crashes.length})</h2>');
    if (crashes.isEmpty) b.write('<p class="muted">None.</p>');
    for (final c in crashes) {
      final d = _map(c['data']);
      final kind = d['fatal'] == true
          ? 'Fatal'
          : d['handled'] == true
              ? 'Reported'
              : 'Error';
      b.write('<div class="card bad"><p class="card-head"><span class="tag">'
          '$kind</span>${_e(_time(c['timestamp']))}'
          '${c['screen'] != null ? ' · on <b>${_e(c['screen'])}</b>' : ''}</p>'
          '<p class="crash">${_e(c['message'])}</p>');
      final stack = d['stack_trace'];
      if (stack is String && stack.isNotEmpty) _pre(b, stack);
      for (final key in const ['tags', 'extra']) {
        if (d[key] case final Object value) {
          b.write('<p class="label">$key</p>');
          _pre(b, value);
        }
      }
      b.write('</div>');
    }

    // ── API calls: list, then request and response of each ─────────────
    (String, String) outcome(int index, Map<String, Object?> log) {
      if (failedIndexes.contains(index)) return ('failed', 'bad');
      if (!log.containsKey('responseBody')) return ('–', 'muted');
      final body = log['responseBody'];
      return body == null || _isEmptyBody('$body')
          ? ('no data', 'warn')
          : ('data', 'ok');
    }

    b.write('<h2>API calls (${apiLogs.length}) <small>newest first · '
        '${failedIndexes.length} failed · tap a number for its request and '
        'response</small></h2>');
    if (apiLogs.isEmpty) {
      b.write('<p class="muted">None.</p>');
    } else {
      b.write('<div class="scroll"><table><thead><tr><th>#</th><th>Time</th>'
          '<th>Method</th><th>Status</th><th>Duration</th><th>URL</th>'
          '<th>Response</th></tr></thead><tbody>');
      for (var i = 0; i < apiLogs.length; i++) {
        final log = apiLogs[i];
        final (label, tone) = outcome(i, log);
        b.write('<tr${tone == 'bad' ? ' class="row-bad"' : ''}>'
            '<td><a href="#call-${i + 1}">${i + 1}</a></td>'
            '<td class="mono nowrap">${_e(_clock(log['timestamp']))}</td>'
            '<td>${_e(log['method'])}</td>'
            '<td class="$tone">${_e(log['statusCode'] ?? '–')}</td>'
            '<td class="nowrap">${_e(log['durationMs'] ?? '?')} ms</td>'
            '<td class="mono url">${_e(log['url'])}</td>'
            '<td class="$tone">$label</td></tr>');
      }
      b.write('</tbody></table></div>');

      b.write('<h2>Request &amp; response <small>every call above · '
          'sensitive headers and keys are redacted</small></h2>');
      for (var i = 0; i < apiLogs.length; i++) {
        final log = apiLogs[i];
        final (label, tone) = outcome(i, log);
        b.write('<div class="card${tone == 'bad' ? ' bad' : ''}" '
            'id="call-${i + 1}"><p class="card-head"><span class="tag">'
            '#${i + 1} ${_e(log['method'])} '
            '${_e(log['statusCode'] ?? 'no response')}</span>'
            '<span class="mono">${_e(log['url'])}</span></p>'
            '<p class="muted">${_e(_time(log['timestamp']))} · '
            '${_e(log['durationMs'] ?? '?')} ms · $label'
            '${log['errorMessage'] != null ? ' · ${_e(log['errorMessage'])}' : ''}'
            '</p>');
        for (final (title, key) in const [
          ('Request headers', 'requestHeaders'),
          ('Query', 'queryParams'),
          ('Request body', 'requestBody'),
          ('Response headers', 'responseHeaders'),
          ('Response body', 'responseBody'),
        ]) {
          final value = log[key];
          if (value == null || (value is Map && value.isEmpty) || value == '') {
            continue;
          }
          b.write('<p class="label">$title</p>');
          _pre(b, value);
        }
        b.write('</div>');
      }
    }

    final sdkVersion = _map(meta['sdk'])['version'];
    b.write('<footer>API Studio'
        '${sdkVersion != null ? ' ${_e(sdkVersion)}' : ''}'
        ' · times are the device\'s local time · report.json holds every '
        'detail</footer></main></body></html>');
    return b.toString();
  }

  // ── Pieces ──────────────────────────────────────────────────────────────

  static (String, String, String) _event(Map<String, Object?> e) {
    final data = _map(e['data']);
    final message = '${e['message'] ?? ''}';
    switch (e['category']) {
      case 'navigation':
        return ('Screen', 'nav', message);
      case 'tap':
        return ('Tap', '', message);
      case 'app':
        return ('App', 'muted', message);
      case 'crash':
        return (e['level'] == 'fatal' ? 'Crash' : 'Error', 'bad', message);
      case 'http':
        final status = data['status_code'];
        final failed = e['level'] == 'error';
        return (
          failed ? 'API fail' : 'API ok',
          failed ? 'bad' : 'ok',
          '${data['method'] ?? ''} ${data['url'] ?? ''} → '
              '${status == null || status == 0 ? 'no response' : status}'
              '${data['duration_ms'] != null ? ' · ${data['duration_ms']} ms' : ''}'
              '${data['error'] != null ? ' · ${data['error']}' : ''}'
              '${e['no_internet'] == true ? ' · no internet' : ''}',
        );
      case 'network':
        final offline = data['online'] == false;
        return (
          offline ? 'Offline' : 'Online',
          offline ? 'warn' : 'ok',
          message,
        );
      default:
        return ('${e['category'] ?? 'note'}', 'warn', message);
    }
  }

  static void _kv(StringBuffer b, Map<Object?, Object?> map) {
    b.write('<table class="kv"><tbody>');
    for (final e in map.entries) {
      final v = e.value;
      final text = switch (v) {
        null => '–',
        bool() => v ? 'yes' : 'no',
        List() when v.every((x) => x is! Map && x is! List) =>
          v.isEmpty ? 'none' : v.join(', '),
        Map() || List() => jsonEncode(v),
        _ => '$v',
      };
      b.write('<tr><th>${_e(e.key)}</th><td>${_e(text)}</td></tr>');
    }
    b.write('</tbody></table>');
  }

  static void _pre(StringBuffer b, Object value) {
    var text = value is String
        ? _pretty(value)
        : const JsonEncoder.withIndent('  ').convert(value);
    if (text.length > _maxBlockChars) {
      text = '${text.substring(0, _maxBlockChars)}\n'
          '…[${text.length - _maxBlockChars} more characters in the .json]';
    }
    b.write('<pre>${_e(text)}</pre>');
  }

  /// Indents JSON bodies; leaves anything else as it is.
  static String _pretty(String value) {
    final trimmed = value.trimLeft();
    if (!trimmed.startsWith('{') && !trimmed.startsWith('[')) return value;
    try {
      return const JsonEncoder.withIndent('  ').convert(jsonDecode(value));
    } catch (_) {
      return value;
    }
  }

  static bool _isEmptyBody(String body) {
    final t = body.trim();
    return t.isEmpty || t == '[]' || t == '{}' || t == 'null' || t == '""';
  }

  static String _appLine(Map<String, Object?> app, Map<String, Object?> build) {
    final parts = <String>[
      if (app['version'] != null)
        '${app['version']}${app['build'] != null ? ' (${app['build']})' : ''}'
      else
        'App version unknown',
      if (app['flavor'] != null) '${app['flavor']}',
      if (build['mode'] != null) '${build['mode']} build',
    ];
    return parts.join(' · ');
  }

  static Map<String, Object?> _map(Object? value) => value is Map
      ? {for (final e in value.entries) '${e.key}': e.value}
      : const {};

  static List<Object?> _list(Object? value) => value is List ? value : const [];

  static num _n(Object? value) => value is num ? value : 0;

  static String _short(Object? session) {
    final s = '${session ?? '?'}';
    return s.length > 8 ? s.substring(0, 8) : s;
  }

  static String _two(int v) => v.toString().padLeft(2, '0');

  /// `07 Dec 2026, 09:12:21`, local time.
  static String _time(Object? iso) {
    final t = DateTime.tryParse('$iso')?.toLocal();
    if (t == null) return '${iso ?? ''}';
    final clock = '${_two(t.hour)}:${_two(t.minute)}:${_two(t.second)}';
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    return '${_two(t.day)} ${months[t.month - 1]} ${t.year}, $clock';
  }

  /// `09:12:21.090`, local time.
  static String _clock(Object? iso) {
    final t = DateTime.tryParse('$iso')?.toLocal();
    if (t == null) return '${iso ?? ''}';
    return '${_two(t.hour)}:${_two(t.minute)}:${_two(t.second)}.'
        '${t.millisecond.toString().padLeft(3, '0')}';
  }

  static String _duration(num ms) {
    final d = Duration(milliseconds: ms.toInt());
    if (d.inHours > 0) return '${d.inHours}h ${_two(d.inMinutes % 60)}m';
    if (d.inMinutes > 0) return '${d.inMinutes}m ${_two(d.inSeconds % 60)}s';
    if (d.inSeconds > 0) return '${d.inSeconds}s';
    return '<1s';
  }

  static const HtmlEscape _escape = HtmlEscape();

  static String _e(Object? value) => _escape.convert('${value ?? ''}');

  static const String _css = '''
:root{--ink:#1f2328;--muted:#5b6470;--line:#d8dee4;--panel:#f6f8fa;--brand:#3b5bdb;--bad:#c92a2a;--bad-bg:#fff0f0;--warn:#b35c00;--warn-bg:#fff6e5;--ok:#2b8a3e;--ok-bg:#ebfbee}
*{box-sizing:border-box}
body{margin:0;background:#fff;color:var(--ink);font:14px/1.5 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,"Noto Sans",Arial,sans-serif}
main{max-width:1040px;margin:0 auto;padding:24px 16px 40px}
.mono,pre,.ev,.tag{font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace}
.eyebrow{margin:0;color:var(--brand);font:700 12px ui-monospace,Menlo,monospace;letter-spacing:.06em;text-transform:uppercase}
h1{margin:4px 0 2px;font-size:26px;line-height:1.2}
h2{margin:28px 0 8px;font-size:17px}
h2 small{color:var(--muted);font-size:12px;font-weight:400;margin-left:6px}
.muted{color:var(--muted)}
p{margin:4px 0}
.note{margin:16px 0;padding:10px 14px;background:var(--panel);border-left:4px solid var(--brand);border-radius:6px}
.note p{font-size:16px}
.label{display:block;color:var(--muted);font-size:11px;font-weight:600;text-transform:uppercase;letter-spacing:.05em;margin-top:8px}
.tiles{display:flex;flex-wrap:wrap;gap:1px;background:var(--line);border:1px solid var(--line);border-radius:8px;overflow:hidden;margin:16px 0}
.tile{flex:1 1 105px;padding:10px 12px;background:#fff}
.tile b{display:block;font:700 22px ui-monospace,Menlo,monospace}
.tile span{color:var(--muted);font-size:12px}
.tile.bad b{color:var(--bad)}.tile.warn b{color:var(--warn)}
.findings{list-style:none;padding:0;margin:0}
.findings li{margin:4px 0;padding:8px 12px;border-left:4px solid;border-radius:6px}
.findings .bad{background:var(--bad-bg);border-color:var(--bad)}
.findings .warn{background:var(--warn-bg);border-color:var(--warn)}
.findings .ok{background:var(--ok-bg);border-color:var(--ok)}
.findings .info{background:var(--panel);border-color:var(--muted)}
.tag{font-size:11px;font-weight:700;text-transform:uppercase;margin-right:8px}
.findings .bad .tag,.card.bad .tag{color:var(--bad)}.findings .warn .tag{color:var(--warn)}.findings .ok .tag{color:var(--ok)}.findings .info .tag{color:var(--muted)}
.cols{display:grid;grid-template-columns:repeat(auto-fit,minmax(300px,1fr));gap:0 24px}
.scroll{overflow-x:auto}
table{width:100%;border-collapse:collapse;font-size:13px}
th,td{text-align:left;vertical-align:top;padding:6px 8px;border-bottom:1px solid var(--line)}
thead th{background:var(--panel);color:var(--muted);font-size:12px;font-weight:600}
.kv th{width:40%;color:var(--muted);font-weight:400}
.kv td{word-break:break-word}
td.bad,.bad>b{color:var(--bad)}td.warn{color:var(--warn)}td.ok{color:var(--ok)}td.muted{color:var(--muted)}
.nowrap{white-space:nowrap}
.url{word-break:break-all}
.ev{font-size:11px;font-weight:700;text-transform:uppercase;white-space:nowrap}
.ev.nav{color:var(--brand)}.ev.ok{color:var(--ok)}.ev.bad{color:var(--bad)}.ev.warn{color:var(--warn)}.ev.muted{color:var(--muted)}
tr.launch td{background:#eef2ff;color:var(--brand);font:700 12px ui-monospace,Menlo,monospace}
tr.row-bad td{background:var(--bad-bg)}
tr.stop td{color:var(--bad);font-weight:600}
.card{margin:8px 0;padding:10px 14px;background:var(--panel);border-left:4px solid var(--line);border-radius:6px}
.card.bad{border-color:var(--bad)}
.card-head{word-break:break-all}
.card .tag{color:var(--muted)}
.card.bad .tag{color:var(--bad)}
a{color:var(--brand)}
.crash{font:700 15px ui-monospace,Menlo,monospace;margin:6px 0}
pre{margin:4px 0;padding:8px 10px;background:#fff;border:1px solid var(--line);border-radius:6px;font-size:12px;line-height:1.45;white-space:pre-wrap;word-break:break-word}
footer{margin-top:32px;padding-top:12px;border-top:1px solid var(--line);color:var(--muted);font-size:12px}
.where{display:none;color:var(--muted);font-size:12px}
.timeline td:nth-child(3){word-break:break-word}
@media (max-width:600px){.timeline th:nth-child(4),.timeline td:nth-child(4){display:none}.where{display:block}h1{font-size:22px}}
@media print{body{-webkit-print-color-adjust:exact;print-color-adjust:exact}main{max-width:none;padding:0}.scroll{overflow:visible}.card,.findings li,tr{break-inside:avoid}h2{break-after:avoid}}
''';
}
