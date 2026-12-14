import 'dart:convert';
import 'dart:typed_data';

import 'pdf_writer.dart';

/// Text the standard PDF fonts cannot draw (Hindi, emoji, …), to be drawn
/// by Flutter and placed in the PDF as a picture. [width] is the widest a
/// line may be, in points.
typedef PdfTextRun = ({
  String text,
  PdfFont font,
  double size,
  int color,
  double width,
});

/// Lays out a support report as one PDF. Internal; isolate-safe.
///
/// Everything is printed once: a timeline entry points to its crash or API
/// call instead of repeating it, and a header block or body identical to an
/// earlier one is replaced by a link to that one.
class SupportReportPdf {
  SupportReportPdf._(this._report, this._pictures, this._missing);

  /// Pictures are large compared to text, so a report holds at most this
  /// many; text beyond it is printed as `\uXXXX`, which stays valid JSON.
  static const int maxPictures = 600;

  /// Most characters drawn as one picture.
  static const int _maxRunChars = 200;

  static const double _left = 40;
  static const double _width = PdfWriter.pageWidth - 2 * _left;
  static const double _bottom = PdfWriter.pageHeight - 44;

  static const int _ink = 0x1F2328;
  static const int _muted = 0x5B6470;
  static const int _line = 0xD8DEE4;
  static const int _panel = 0xF6F8FA;
  static const int _brand = 0x3B5BDB;
  static const int _bad = 0xC92A2A;
  static const int _badBg = 0xFFF0F0;
  static const int _warn = 0xB35C00;
  static const int _warnBg = 0xFFF6E5;
  static const int _ok = 0x2B8A3E;

  final Map<String, Object?> _report;
  final Map<PdfTextRun, PdfPicture> _pictures;
  final Set<PdfTextRun>? _missing;

  final PdfWriter _pdf = PdfWriter();
  double _y = 0;

  /// Long blocks already printed → where (label, anchor).
  final Map<String, (String, String)> _printed = {};

  /// [report] is the JSON report (see `SupportReportBuilder.build`).
  ///
  /// Text that needs a picture is taken from [pictures]. What is not there
  /// is printed as `\uXXXX` and added to [missing], so the caller can draw
  /// it and render again.
  static Uint8List render(
    Map<String, Object?> report, {
    Map<PdfTextRun, PdfPicture> pictures = const {},
    Set<PdfTextRun>? missing,
  }) =>
      SupportReportPdf._(report, pictures, missing)._render();

  Uint8List _render() {
    final meta = _map(_report['report']);
    final app = _map(_report['app']);
    final summary = _map(_report['summary']);
    final custom = _map(_report['custom']);
    final launches = _maps(_report['launches']);
    final screens = _maps(_report['screens']);
    final crashes = _maps(_report['crashes']);
    final calls = _maps(_report['api_logs']);

    _newPage();
    _text('Problem report', font: PdfFont.bold, size: 20);
    _text(
        'Generated ${_time(meta['generated_at'])} · '
        '${meta['since'] != null ? 'activity since ${_time(meta['since'])}' : 'everything stored on the device'}'
        ' · times are the device\'s local time',
        color: _muted);

    if (meta['note'] case final Object note) {
      _section('What the user said');
      _text('$note', size: 12, indent: 10, bar: _brand);
    }

    _section('Key findings');
    for (final f in _list(_report['findings'])) {
      final text = '$f';
      final color = text.startsWith('Setup')
          ? _muted
          : text.startsWith('No crashes')
              ? _ok
              : text.contains('returned no data')
                  ? _warn
                  : _bad;
      _text(text, indent: 10, bar: color);
      _y += 3;
    }

    _section('Summary');
    _keyValues({
      'App launches': summary['sessions'],
      'Screens opened': summary['screens_visited'],
      'Taps': summary['taps'],
      'API calls': '${summary['timeline_api_calls']} in the timeline '
          '(${summary['timeline_failed_api_calls']} failed); the newest '
          '${summary['api_calls']} are included with request and response',
      'Empty responses': summary['empty_responses'],
      'Without internet': switch (summary['times_without_internet']) {
        final int n when n > 0 => '${n == 1 ? 'once' : '$n times'}, about '
            '${_duration(summary['without_internet_ms'])} in all; '
            'API calls failed during that time: '
            '${summary['api_calls_failed_without_internet']}',
        _ => 'not noticed',
      },
      'Crashes and errors': summary['crashes'],
    });

    if (custom.isNotEmpty) {
      _section('App details');
      _keyValues(custom);
    }

    _section('User, app and device');
    _keyValues({
      for (final e in _map(_report['user']).entries) 'user_${e.key}': e.value,
      for (final e in app.entries) 'app_${e.key}': e.value,
      for (final e in _map(_report['build']).entries) 'build_${e.key}': e.value,
      ..._map(_report['device']),
      if (_report['session_id'] != null) 'session_id': _report['session_id'],
      if (_map(meta['sdk'])['version'] case final Object version)
        'api_studio': version,
    });

    _launches(launches);
    _screens(screens);
    _timeline(launches, crashes, calls);
    _crashes(crashes);
    _calls(calls);

    final version = app['version'];
    return _pdf.save(
      title: 'Problem report${version != null ? ' $version' : ''}',
      footer: 'API Studio problem report',
    );
  }

  // ── Sections ────────────────────────────────────────────────────────────

  void _launches(List<Map<String, Object?>> launches) {
    _section('App launches', 'oldest first');
    if (launches.isEmpty) return _text('None recorded.', color: _muted);
    const widths = [52.0, 150.0, 60.0, 40.0, 42.0, 44.0, 127.0];
    _header(const [
      'Launch', 'Started - last event', 'Version', 'Events', 'Crashes', //
      'Failed API', 'How it ended',
    ], widths);
    for (final l in launches) {
      final a = _map(l['app']);
      final (label, color) = switch (l['ended']) {
        'current' => ('current launch', _ink),
        'background' => ('went to the background', _ok),
        'after_crash' => ('closed right after a crash', _bad),
        'in_use' => ('stopped while in use, no crash caught', _bad),
        _ => ('not known', _muted),
      };
      _row([
        _Cell(_short(l['session_id'])),
        _Cell('${_time(l['started_at'])} - ${_clock(l['ended_at'])}'),
        _Cell(a['version'] == null
            ? '-'
            : '${a['version']}${a['build'] != null ? ' (${a['build']})' : ''}'),
        _Cell('${l['events']}'),
        _count(l['crashes']),
        _count(l['failed_api_calls']),
        _Cell(
            '$label${l['last_screen'] != null ? ', on ${l['last_screen']}' : ''}',
            color: color),
      ], widths);
    }
  }

  void _screens(List<Map<String, Object?>> screens) {
    _section('Screens', 'most visited first, background time not counted');
    if (screens.isEmpty) return _text('No screens recorded.', color: _muted);
    const widths = [205.0, 45.0, 75.0, 40.0, 50.0, 50.0, 50.0];
    _header(const [
      'Screen', 'Visits', 'Time on screen', 'Taps', 'API calls', 'Failed', //
      'Crashes',
    ], widths);
    for (final s in screens) {
      _row([
        _Cell('${s['screen']}'),
        _Cell('${s['visits']}'),
        _Cell(_duration(s['time_on_screen_ms'])),
        _Cell('${s['taps']}'),
        _Cell('${s['api_calls']}'),
        _count(s['failed_api_calls']),
        _count(s['crashes']),
      ], widths);
    }
  }

  void _timeline(List<Map<String, Object?>> launches,
      List<Map<String, Object?>> crashes, List<Map<String, Object?>> calls) {
    _section('Timeline', 'oldest first, what the user did step by step');
    final timeline = _maps(_report['timeline']);
    if (timeline.isEmpty) {
      return _text('No activity recorded.', color: _muted);
    }
    final callNumbers = <String, List<int>>{};
    for (var i = calls.length - 1; i >= 0; i--) {
      final log = calls[i];
      callNumbers
          .putIfAbsent(
              _callKey(log['method'], log['url'], log['timestamp']), () => [])
          .add(i + 1);
    }
    final ended = {for (final l in launches) l['session_id']: l['ended']};
    const widths = [62.0, 48.0, 305.0, 100.0];
    _header(const ['Time', 'Event', 'What happened', 'Screen'], widths);

    Object? session;
    var first = true;
    var crash = 0;
    void endLaunch() {
      final how = ended[session];
      if (how != 'after_crash' && how != 'in_use') return;
      _text(
          how == 'after_crash'
              ? 'The app closed here, right after the crash.'
              : 'The app stopped here while in use, with no crash caught.',
          font: PdfFont.bold,
          size: 8,
          color: _bad,
          indent: 4);
      _y += 4;
    }

    for (final e in timeline) {
      if (first || e['session_id'] != session) {
        if (!first) endLaunch();
        first = false;
        session = e['session_id'];
        _y += 6;
        _ensure(30);
        _text(
            'App launch ${_short(session)}, ${_time(e['timestamp'])}'
            '${session == _report['session_id'] ? ' (current)' : ''}',
            font: PdfFont.bold,
            color: _brand,
            indent: 4);
        _y += 2;
      }
      final data = _map(e['data']);
      final failed = e['level'] == 'error';
      var message = '${e['message'] ?? ''}';
      String? anchor;
      final (String tag, int color) = switch (e['category']) {
        'navigation' => ('SCREEN', _brand),
        'tap' => ('TAP', _ink),
        'app' => ('APP', _muted),
        'crash' => (e['level'] == 'fatal' ? 'CRASH' : 'ERROR', _bad),
        'network' =>
          data['online'] == false ? ('OFFLINE', _warn) : ('ONLINE', _ok),
        'http' => failed ? ('API FAIL', _bad) : ('API OK', _ok),
        _ => ('${e['category'] ?? 'note'}'.toUpperCase(), _warn),
      };
      if (e['category'] == 'crash') {
        crash++;
        // The message and stack are printed once, under "Crashes".
        message = '${data['exception_type'] ?? 'Crash'} (see crash #$crash)';
        anchor = 'crash-$crash';
      } else if (e['category'] == 'http') {
        final status = data['status_code'];
        final numbers =
            callNumbers[_callKey(data['method'], data['url'], e['timestamp'])];
        final number =
            numbers == null || numbers.isEmpty ? null : numbers.removeAt(0);
        message = '${data['method'] ?? ''} ${data['url'] ?? ''} → '
            '${status == null || status == 0 ? 'no response' : status}'
            '${e['no_internet'] == true ? ', no internet' : ''}'
            '${number != null ? ' (see call #$number)' : [
                if (data['duration_ms'] != null) ' · ${data['duration_ms']} ms',
                if (data['error'] != null) ' · ${data['error']}',
              ].join()}';
        if (number != null) anchor = 'call-$number';
      }
      _row([
        _Cell(_clock(e['timestamp'])),
        _Cell(tag, color: color, bold: true),
        _Cell(message),
        _Cell(e['category'] == 'navigation' || e['category'] == 'app'
            ? ''
            : '${e['screen'] ?? ''}'),
      ], widths,
          background: color == _bad
              ? _badBg
              : color == _warn && e['category'] == 'network'
                  ? _warnBg
                  : null,
          link: anchor);
    }
    endLaunch();
  }

  void _crashes(List<Map<String, Object?>> crashes) {
    _section('Crashes and errors (${crashes.length})', 'oldest first');
    if (crashes.isEmpty) return _text('None.', color: _muted);
    for (var i = 0; i < crashes.length; i++) {
      final c = crashes[i];
      final d = _map(c['data']);
      _ensure(50);
      _pdf.anchor('crash-${i + 1}', _y);
      final kind = d['fatal'] == true
          ? 'fatal'
          : d['handled'] == true
              ? 'reported by the app'
              : 'error';
      _text(
          '#${i + 1} · $kind · ${_time(c['timestamp'])}'
          '${c['screen'] != null ? ' · on ${c['screen']}' : ''}',
          font: PdfFont.bold,
          color: _bad);
      _text('${c['message']}', size: 10);
      _block(
          'Stack trace', d['stack_trace'], 'crash #${i + 1}', 'crash-${i + 1}');
      _block('Tags', d['tags'], 'crash #${i + 1}', 'crash-${i + 1}');
      _block('Extra', d['extra'], 'crash #${i + 1}', 'crash-${i + 1}');
      _y += 8;
    }
  }

  void _calls(List<Map<String, Object?>> calls) {
    _section('API calls (${calls.length})',
        'newest first, sensitive values are redacted');
    if (calls.isEmpty) return _text('None.', color: _muted);
    for (var i = 0; i < calls.length; i++) {
      final log = calls[i];
      final name = 'call #${i + 1}';
      final anchor = 'call-${i + 1}';
      final failed = log['status'] == 'error';
      _ensure(60);
      _rule();
      _pdf.anchor(anchor, _y);
      _text(
          '#${i + 1} · ${log['method']} · '
          '${log['statusCode'] ?? 'no response'}${failed ? ' · FAILED' : ''}'
          ' · ${log['durationMs'] ?? '?'} ms · ${_time(log['timestamp'])}',
          font: PdfFont.bold,
          color: failed ? _bad : _ink);
      _text('${log['url']}', font: PdfFont.mono, size: 8);
      if (log['errorMessage'] case final Object error) {
        _text('Error: $error', color: _bad);
      }
      if (log['noInternet'] == true) {
        _text('The device had no internet during this call.', color: _warn);
      }
      _block('Request headers', log['requestHeaders'], name, anchor);
      if (!_isInUrl(log['queryParams'], '${log['url']}')) {
        _block('Query', log['queryParams'], name, anchor);
      }
      _block('Request body', log['requestBody'], name, anchor);
      _block('Form data', log['formData'], name, anchor);
      _block('Response headers', log['responseHeaders'], name, anchor);
      _block('Response body', log['responseBody'], name, anchor);
      if (log.containsKey('responseBody') &&
          (log['responseBody'] == null || log['responseBody'] == '')) {
        _text('Response body: empty', size: 8, color: _muted);
      }
      if (log['isTruncated'] == true) {
        _text('A body was cut when the call was recorded.',
            size: 8, color: _muted);
      }
      _y += 8;
    }
  }

  // ── Building blocks ─────────────────────────────────────────────────────

  void _newPage() {
    _pdf.addPage();
    _y = 40;
  }

  /// Starts a new page unless [height] more points fit on this one.
  void _ensure(double height) {
    if (_y + height > _bottom) _newPage();
  }

  void _rule() {
    _pdf.rect(_left, _y, _width, 0.7, _line);
    _y += 6;
  }

  void _section(String title, [String? hint]) {
    _y += 16;
    _ensure(60);
    _pdf.bookmark(title, _y);
    _text(title, font: PdfFont.bold, size: 13);
    if (hint != null) _text(hint, size: 8, color: _muted);
    _y += 4;
  }

  /// Wrapped text over the full width; [bar] adds a coloured bar on the
  /// left, [background] a fill. [link] makes it jump to an anchor.
  void _text(
    String value, {
    PdfFont font = PdfFont.regular,
    double size = 9,
    int color = _ink,
    double indent = 0,
    int? bar,
    int? background,
    String? link,
  }) {
    for (final line in _wrap(value, font, size, color, _width - indent)) {
      _ensure(line.height);
      if (background != null) {
        _pdf.rect(_left, _y, _width, line.height, background);
      }
      if (bar != null) _pdf.rect(_left, _y, 3, line.height, bar);
      _draw(line, _left + indent, _y, font, size, color);
      if (link != null) _pdf.link(_left, _y, _width, line.height, link);
      _y += line.height;
    }
  }

  void _draw(
      _Line line, double x, double y, PdfFont font, double size, int color) {
    final picture = line.picture;
    if (picture == null) {
      _pdf.text(line.codes, x, y + size, font: font, size: size, color: color);
    } else {
      _pdf.picture(picture, x, y, picture.width / pictureScale,
          picture.height / pictureScale);
    }
  }

  /// A monospaced block: headers, a body or a stack trace. An identical
  /// block printed before is linked to instead.
  void _block(String label, Object? value, String owner, String anchor) {
    if (value == null ||
        value == '' ||
        value is Map && value.isEmpty ||
        value is List && value.isEmpty) {
      return;
    }
    final text = value is String
        ? _pretty(value)
        : const JsonEncoder.withIndent('  ').convert(value);
    if (text.length > 120) {
      if (_printed[text] case (final String where, final String target)) {
        _y += 3;
        _text('$label: same as the $where',
            size: 8, color: _brand, link: target);
        return;
      }
      _printed[text] = ('${label.toLowerCase()} of $owner', anchor);
    }
    _y += 3;
    _ensure(30);
    _text(label, font: PdfFont.bold, size: 8, color: _muted);
    _text(text, font: PdfFont.mono, size: 7.5, indent: 6, background: _panel);
  }

  void _keyValues(Map<String, Object?> values) {
    for (final e in values.entries) {
      final v = e.value;
      _row([
        _Cell(e.key, color: _muted),
        _Cell(switch (v) {
          null => '-',
          bool() => v ? 'yes' : 'no',
          List() when v.every((x) => x is! Map && x is! List) =>
            v.isEmpty ? 'none' : v.join(', '),
          Map() || List() => jsonEncode(v),
          _ => '$v',
        }),
      ], const [
        140,
        _width - 140
      ]);
    }
  }

  void _header(List<String> titles, List<double> widths) => _row([
        for (final t in titles) _Cell(t, color: _muted, bold: true),
      ], widths, background: _panel);

  /// One table row. A row too tall for a page continues on the next.
  void _row(List<_Cell> cells, List<double> widths,
      {int? background, String? link}) {
    const size = 8.0, pad = 3.0;
    final columns = [
      for (var i = 0; i < cells.length; i++)
        _wrap(cells[i].text, cells[i].font, size, cells[i].color,
            widths[i] - 2 * pad),
    ];
    final next = List.filled(cells.length, 0);
    double heightOf(List<_Line> lines) =>
        lines.fold(0, (sum, l) => sum + l.height);
    final full = columns.map(heightOf).reduce((a, b) => a > b ? a : b);
    if (full < _bottom - 40) _ensure(full + 2 * pad);
    do {
      final room = _bottom - _y - 2 * pad;
      final parts = <List<_Line>>[];
      for (var i = 0; i < columns.length; i++) {
        final part = <_Line>[];
        var height = 0.0;
        while (next[i] < columns[i].length &&
            (height + columns[i][next[i]].height <= room ||
                part.isEmpty && _y <= 40)) {
          final line = columns[i][next[i]++];
          part.add(line);
          height += line.height;
        }
        parts.add(part);
      }
      final height = parts.map(heightOf).reduce((a, b) => a > b ? a : b);
      if (height > 0) {
        if (background != null) {
          _pdf.rect(_left, _y, _width, height + 2 * pad, background);
        }
        var x = _left;
        for (var i = 0; i < parts.length; i++) {
          var y = _y + pad;
          for (final line in parts[i]) {
            _draw(line, x + pad, y, cells[i].font, size, cells[i].color);
            y += line.height;
          }
          x += widths[i];
        }
        if (link != null) {
          _pdf.link(_left, _y, _width, height + 2 * pad, link);
        }
        _y += height + 2 * pad;
        _pdf.rect(_left, _y, _width, 0.4, _line);
      }
      if ([for (var i = 0; i < columns.length; i++) next[i] < columns[i].length]
          .contains(true)) {
        _newPage();
      } else {
        return;
      }
    } while (true);
  }

  static _Cell _count(Object? n) =>
      _Cell('$n', color: n is num && n > 0 ? _bad : _ink);

  // ── Text ────────────────────────────────────────────────────────────────

  /// Pixels per point of the pictures in [PdfTextRun]s.
  static const double pictureScale = 2;

  List<_Line> _wrap(
      String value, PdfFont font, double size, int color, double width) {
    final height = size * 1.35;
    final out = <_Line>[];
    for (final source in const LineSplitter().convert(value)) {
      final codes = PdfWriter.encode(source);
      if (codes != null) {
        _wrapCodes(codes, font, size, width, height, out);
        continue;
      }
      for (final part in _chunks(source)) {
        final plain = PdfWriter.encode(part);
        if (plain != null) {
          _wrapCodes(plain, font, size, width, height, out);
          continue;
        }
        final run =
            (text: part, font: font, size: size, color: color, width: width);
        final picture = _pictures[run];
        if (picture != null) {
          out.add(_Line(const [], picture.height / pictureScale, picture));
          continue;
        }
        final missing = _missing;
        if (missing != null && missing.length < maxPictures) missing.add(run);
        _wrapCodes(_escaped(part), font, size, width, height, out);
      }
    }
    return out;
  }

  static void _wrapCodes(List<int> codes, PdfFont font, double size,
      double width, double height, List<_Line> out) {
    final limit = width * 1000 / size;
    var start = 0;
    var space = -1; // last space a proportional line can break at
    var used = 0;
    for (var i = 0; i < codes.length; i++) {
      final w = font.widthOf(codes[i]);
      if (used + w > limit && i > start) {
        final end = font != PdfFont.mono && space > start ? space : i;
        out.add(_Line(codes.sublist(start, end), height));
        start = end == space ? end + 1 : end;
        space = -1;
        used = 0;
        for (var j = start; j < i; j++) {
          used += font.widthOf(codes[j]);
        }
      }
      if (codes[i] == 0x20) space = i;
      used += w;
    }
    out.add(_Line(codes.sublist(start.clamp(0, codes.length)), height));
  }

  /// [value] in parts of at most [_maxRunChars], cut at a space when there
  /// is one and never inside a surrogate pair.
  static Iterable<String> _chunks(String value) sync* {
    var rest = value;
    while (rest.length > _maxRunChars) {
      var cut = rest.lastIndexOf(' ', _maxRunChars);
      if (cut < _maxRunChars ~/ 2) {
        cut = _maxRunChars;
        if (rest.codeUnitAt(cut) & 0xFC00 == 0xDC00) cut--;
      }
      yield rest.substring(0, cut);
      rest = rest.substring(cut);
    }
    yield rest;
  }

  static List<int> _escaped(String value) => [
        for (final c in value.split(''))
          ...PdfWriter.encode(c) ??
              '\\u${c.codeUnitAt(0).toRadixString(16).padLeft(4, '0')}'
                  .codeUnits,
      ];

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

  // ── Values ──────────────────────────────────────────────────────────────

  /// Identifies a call in both the timeline (URL without query) and the
  /// API logs.
  static String _callKey(Object? method, Object? url, Object? timestamp) =>
      '$method ${'$url'.split('?').first} '
      '${DateTime.tryParse('$timestamp')?.microsecondsSinceEpoch}';

  /// Whether every query parameter can already be read in [url].
  static bool _isInUrl(Object? query, String url) {
    if (query is! Map) return false;
    try {
      final inUrl = Uri.parse(url).queryParametersAll;
      return query.entries.every((e) {
        final values = e.value is List ? e.value as List : [e.value];
        final shown = inUrl['${e.key}'] ?? const <String>[];
        return values.every((v) => shown.contains('$v'));
      });
    } catch (_) {
      return false;
    }
  }

  static Map<String, Object?> _map(Object? value) => value is Map
      ? {for (final e in value.entries) '${e.key}': e.value}
      : const {};

  static List<Object?> _list(Object? value) => value is List ? value : const [];

  static List<Map<String, Object?>> _maps(Object? value) =>
      _list(value).map(_map).toList();

  static String _short(Object? session) {
    final s = '${session ?? '?'}';
    return s.length > 8 ? s.substring(0, 8) : s;
  }

  static String _two(int v) => v.toString().padLeft(2, '0');

  /// `07 Dec 2026, 09:12:21`, local time.
  static String _time(Object? iso) {
    final t = DateTime.tryParse('$iso')?.toLocal();
    if (t == null) return '${iso ?? ''}';
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    return '${_two(t.day)} ${months[t.month - 1]} ${t.year}, '
        '${_two(t.hour)}:${_two(t.minute)}:${_two(t.second)}';
  }

  /// `09:12:21.090`, local time.
  static String _clock(Object? iso) {
    final t = DateTime.tryParse('$iso')?.toLocal();
    if (t == null) return '${iso ?? ''}';
    return '${_two(t.hour)}:${_two(t.minute)}:${_two(t.second)}.'
        '${t.millisecond.toString().padLeft(3, '0')}';
  }

  static String _duration(Object? ms) {
    final d = Duration(milliseconds: ms is num ? ms.toInt() : 0);
    if (d.inHours > 0) return '${d.inHours}h ${_two(d.inMinutes % 60)}m';
    if (d.inMinutes > 0) return '${d.inMinutes}m ${_two(d.inSeconds % 60)}s';
    if (d.inSeconds > 0) return '${d.inSeconds}s';
    return '<1s';
  }
}

class _Cell {
  final String text;
  final int color;
  final bool bold;

  const _Cell(this.text,
      {this.color = SupportReportPdf._ink, this.bold = false});

  PdfFont get font => bold ? PdfFont.bold : PdfFont.regular;
}

class _Line {
  final List<int> codes;
  final double height;
  final PdfPicture? picture;

  const _Line(this.codes, this.height, [this.picture]);
}
