import 'dart:async';

import 'package:flutter/widgets.dart';

import '../domain/entities/api_log_entity.dart';
import '../services/connectivity_service.dart';
import 'activity_trail.dart';
import 'network_probe_stub.dart' if (dart.library.io) 'network_probe_io.dart';

/// Notes in the activity trail when the internet was missing. Internal.
///
/// It does not watch the network all the time. It looks only when it
/// matters:
///
/// * an API call got no response: was it the internet or the server?
/// * the app started, came back to the foreground, or (at most every
///   [activityInterval]) the user did something: is there any network at
///   all? This needs no traffic.
/// * while offline and in the foreground, until the internet is back.
///
/// So an outage nobody ran into can be missed, and times are when it was
/// noticed.
class ConnectivityTracker {
  ConnectivityTracker._();

  static const Duration activityInterval = Duration(seconds: 15);

  /// "The internet works, the server did not answer" is noted at most this
  /// often.
  static const Duration _workingNoteInterval = Duration(minutes: 1);

  /// Waits between checks while offline; the last one repeats.
  static const List<int> _offlineDelays = [10, 20, 30, 60];

  static bool _running = false;
  static bool? _online;
  static DateTime? _lastOnlineAt;
  static DateTime? _offlineSince;
  static DateTime? _lastActivityCheck;
  static DateTime? _lastWorkingNote;
  static (String, int)? _apiHost;
  static bool _checking = false;
  static bool _foreground = true;
  static int _offlineChecks = 0;
  static int _generation = 0;
  static Timer? _timer;
  static AppLifecycleListener? _lifecycle;
  static StreamSubscription<bool>? _service;

  /// Replaced in tests, which must not use the real network.
  @visibleForTesting
  static Future<bool?> Function(List<(String, int)> targets) reach =
      canReachAny;
  @visibleForTesting
  static Future<String?> Function() readConnection = connectionType;

  static bool get _active => _running && ActivityTrail.isEnabled;

  static void start() {
    if (_running) return;
    _running = true;
    _foreground = true;
    try {
      _lifecycle = AppLifecycleListener(
        onPause: () {
          _foreground = false;
          _timer?.cancel();
        },
        onResume: () {
          _foreground = true;
          _offlineChecks = 0;
          unawaited(_online == false ? _check() : _checkForNetwork());
        },
      );
    } catch (_) {
      // No binding (pure Dart tests).
    }
    // Only emits when the app turned on `enableConnectivityStream`. Its
    // short timeout can mistake a slow network for none, so check again.
    _service = ConnectivityService.instance.stream
        .listen((online) => online == _online ? null : unawaited(_check()));
  }

  static void stop() {
    _running = false;
    _generation++;
    _checking = false;
    _timer?.cancel();
    _timer = null;
    _lifecycle?.dispose();
    _lifecycle = null;
    unawaited(_service?.cancel());
    _service = null;
    _online = null;
    _lastOnlineAt = null;
    _offlineSince = null;
    _lastActivityCheck = null;
    _lastWorkingNote = null;
    _apiHost = null;
    _offlineChecks = 0;
  }

  /// The connection now and, if known, whether the internet worked when
  /// last seen. For the report's device details.
  static Future<Map<String, Object?>> describe() async {
    if (!_active) return const {};
    final connection = await readConnection();
    return {
      if (connection != null) 'connection': connection,
      if (_online != null)
        'internet': _online! ? 'working when last used' : 'not working',
    };
  }

  /// The user did something, or the app started.
  static void onActivity() {
    if (!_active || _online == false) return;
    final now = DateTime.now();
    final last = _lastActivityCheck;
    if (last != null && now.difference(last) < activityInterval) return;
    _lastActivityCheck = now;
    unawaited(_checkForNetwork());
  }

  /// Every captured API call.
  static void onApiCall(ApiLogEntity log) {
    if (!_active) return;
    final uri = Uri.tryParse(log.url);
    if (uri != null &&
        uri.host.isNotEmpty &&
        (uri.isScheme('http') || uri.isScheme('https'))) {
      _apiHost = (uri.host, uri.port);
    }
    if (log.statusCode != null) {
      if (_online == false) {
        // Not proof by itself: it may come from the app's own cache.
        unawaited(_check());
      } else {
        _online = true;
        _lastOnlineAt = DateTime.now();
      }
    } else if (log.hasError && _online != false) {
      unawaited(_check(failedCall: log));
    }
  }

  static Future<void> _checkForNetwork() async {
    final generation = _generation;
    final connection = await readConnection();
    if (generation != _generation || !_active) return;
    if (connection == 'none') _setOffline(DateTime.now(), connection);
  }

  static Future<void> _check({ApiLogEntity? failedCall}) async {
    if (!_active || _checking) return;
    _checking = true;
    _timer?.cancel();
    final generation = _generation;
    bool? online;
    String? connection;
    try {
      connection = await readConnection();
      online = connection == 'none'
          ? false
          : await reach([
              if (_apiHost case final host?) host,
              ('cloudflare.com', 443),
              ('8.8.8.8', 53),
            ]);
    } catch (_) {
      // Unknown: note nothing.
    }
    if (generation != _generation) return;
    _checking = false;
    if (!_active) return;
    final now = DateTime.now();
    if (online == false) {
      _setOffline(failedCall?.timestamp ?? now, connection);
    } else if (online == true) {
      _setOnline(now, connection, failedCall);
    } else if (_online == false) {
      _scheduleCheck();
    }
  }

  static void _setOffline(DateTime noticedAt, String? connection) {
    if (_online != false) {
      _online = false;
      _offlineChecks = 0;
      // Not before the last call that got through.
      final last = _lastOnlineAt;
      final since = last != null && last.isAfter(noticedAt) ? last : noticedAt;
      _offlineSince = since;
      ActivityTrail.record(
        category: 'network',
        level: 'warning',
        timestamp: since,
        message: connection == null || connection == 'none'
            ? 'No internet: the device had no network'
            : 'No internet, although connected to $connection',
        data: {
          'online': false,
          if (connection != null) 'connection': connection,
        },
      );
    }
    _scheduleCheck();
  }

  static void _setOnline(
      DateTime now, String? connection, ApiLogEntity? failedCall) {
    final since = _offlineSince;
    final wasOffline = _online == false;
    _online = true;
    _lastOnlineAt = now;
    _offlineSince = null;
    final via =
        connection == null || connection == 'other' ? '' : ' ($connection)';
    if (wasOffline) {
      final away = since == null ? Duration.zero : now.difference(since);
      ActivityTrail.record(
        category: 'network',
        message: 'Internet back$via after about ${formatDuration(away)}',
        data: {
          'online': true,
          'offline_ms': away.inMilliseconds,
          if (connection != null) 'connection': connection,
        },
      );
    } else if (failedCall != null) {
      final last = _lastWorkingNote;
      if (last != null && now.difference(last) < _workingNoteInterval) return;
      _lastWorkingNote = now;
      final host = Uri.tryParse(failedCall.url)?.host ?? '';
      ActivityTrail.record(
        category: 'network',
        message: 'Internet was working$via when the call to '
            '${host.isEmpty ? 'the server' : host} got no response',
        data: {
          'online': true,
          if (connection != null) 'connection': connection,
        },
      );
    }
  }

  static void _scheduleCheck() {
    _timer?.cancel();
    if (!_active || !_foreground) return;
    final delay = _offlineDelays[_offlineChecks < _offlineDelays.length
        ? _offlineChecks
        : _offlineDelays.length - 1];
    _offlineChecks++;
    _timer = Timer(Duration(seconds: delay), () => unawaited(_check()));
  }

  /// `2h 05m`, `3m 10s`, `12s`.
  static String formatDuration(Duration d) {
    String two(int v) => v.toString().padLeft(2, '0');
    if (d.inHours > 0) return '${d.inHours}h ${two(d.inMinutes % 60)}m';
    if (d.inMinutes > 0) return '${d.inMinutes}m ${two(d.inSeconds % 60)}s';
    return '${d.inSeconds < 1 ? 1 : d.inSeconds}s';
  }
}
