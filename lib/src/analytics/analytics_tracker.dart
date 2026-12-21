import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart'
    show AppLifecycleListener, AppLifecycleState;
import 'package:hive_ce/hive.dart';

import '../api_client/core/api_studio_remote_logger.dart';
import '../api_client/core/simple_http_client.dart';
import '../core/constants/app_constants.dart';
import '../core/constants/hive_constants.dart';
import '../core/utils/uuid_generator.dart';
import '../data/datasources/hive_storage.dart';

/// App analytics for the portal's Analytics page: users, sessions, screens
/// and events.
///
/// On as soon as an API key is configured (opt out with
/// `initialize(enableAnalytics: false)`). It sends:
/// * `session_start` when a session starts: on launch, and when the app
///   comes back after [sessionTimeout] or more in the background;
/// * `screen_view` for every screen change seen by
///   `ApiStudioNavigatorObserver`, or reported with
///   `ApiStudio.trackScreen`;
/// * the app's own events, from `ApiStudio.trackEvent`.
///
/// Users are counted by a random id kept on the device (never a name,
/// email or device identifier). Events are queued on disk and sent in
/// gzip-compressed batches of up to [maxBatchSize] every [flushInterval],
/// and whenever the app goes to the background. Failures back off
/// (30 s → 5 min); rejected batches are dropped so they never block the
/// queue. Never throws into the app and never delays its own requests.
///
/// The same rules apply in every API Studio SDK (Flutter, Android, iOS,
/// JavaScript), so the portal counts them the same way. Internal.
class ApiStudioAnalytics {
  ApiStudioAnalytics._();

  /// How long events wait to be sent together.
  static const Duration flushInterval = Duration(seconds: 30);

  /// Time in the background after which coming back starts a new session.
  static const Duration sessionTimeout = Duration(minutes: 30);

  /// Most events in one request (matches the backend limit).
  static const int maxBatchSize = 50;

  /// Oldest events are dropped beyond this many pending events.
  static const int maxPendingEvents = 1000;

  static const int maxEventNameLength = 100;
  static const int maxScreenNameLength = 200;
  static const int maxParameters = 25;
  static const int maxParameterKeyLength = 40;
  static const int maxParameterValueLength = 500;

  static const Duration _timeout = Duration(seconds: 15);
  static const Duration _minBackoff = Duration(seconds: 30);
  static const Duration _maxBackoff = Duration(minutes: 5);
  static const String _anonymousIdKey = '__anonymous_id';

  static String? _apiKey;
  static SimpleHttpClient? _client;
  static Timer? _flushTimer;
  static AppLifecycleListener? _lifecycle;
  static Box<String>? _box;
  static final List<String> _memory = [];
  static bool _isUploading = false;
  static Future<void>? _inFlight;
  static int _consecutiveFailures = 0;
  static DateTime? _retryAt;
  static DateTime? _backgroundedAt;
  static String? _lastScreen;
  static String? _anonymousId;
  static String? _sessionId;
  static DateTime Function() _now = DateTime.now;

  /// Whether events are being recorded and sent.
  static bool get isEnabled => _apiKey != null;

  /// Random id of this install, used to count users.
  static String get anonymousId => _anonymousId ??= const UuidGenerator().v4();

  /// The current analytics session. A new one starts on launch and after
  /// [sessionTimeout] in the background.
  static String? get sessionId => _sessionId;

  /// Screen of the latest `screen_view`, attached to later events.
  static String? get currentScreen => _lastScreen;

  /// Number of events waiting to be sent.
  static int get pendingCount {
    final box = _box;
    // The box also holds the anonymous id, which is not an event.
    final stored = box == null
        ? 0
        : box.length - (box.containsKey(_anonymousIdKey) ? 1 : 0);
    return stored + _memory.length;
  }

  // ── Configuration ────────────────────────────────────────────────────

  /// Turns analytics on for [apiKey], or off when [enabled] is `false` or
  /// there is no key. Starts a session the first time it is turned on.
  static void configure({required String? apiKey, required bool enabled}) {
    final key = (apiKey != null && apiKey.trim().isNotEmpty) ? apiKey : null;
    final wasEnabled = isEnabled;
    _apiKey = enabled ? key : null;
    _flushTimer?.cancel();
    _flushTimer = null;
    if (!isEnabled) {
      _lifecycle?.dispose();
      _lifecycle = null;
      return;
    }
    _flushTimer = Timer.periodic(flushInterval, (_) => unawaited(_upload()));
    _lifecycle ??= _listenToLifecycle();
    if (!wasEnabled || _sessionId == null) _startSession();
  }

  static AppLifecycleListener? _listenToLifecycle() {
    try {
      return AppLifecycleListener(onStateChange: (state) {
        switch (state) {
          case AppLifecycleState.hidden:
          case AppLifecycleState.paused:
          case AppLifecycleState.detached:
            _backgroundedAt ??= _now();
            unawaited(uploadNow());
          case AppLifecycleState.resumed:
            onForeground();
          case AppLifecycleState.inactive:
            break;
        }
      });
    } catch (_) {
      // No widgets binding (pure Dart use): only the timer applies.
      return null;
    }
  }

  /// Starts a new session if the app was in the background for
  /// [sessionTimeout] or more.
  @visibleForTesting
  static void onForeground() {
    final since = _backgroundedAt;
    _backgroundedAt = null;
    if (!isEnabled || since == null) return;
    if (_now().difference(since) >= sessionTimeout) _startSession();
  }

  /// Marks the app as gone to the background (tests; the lifecycle
  /// listener does this in apps).
  @visibleForTesting
  static void onBackground() => _backgroundedAt ??= _now();

  static void _startSession() {
    _sessionId = const UuidGenerator().v4();
    final app = ApiStudioRemoteLogger.appInfo;
    final device = ApiStudioRemoteLogger.deviceInfo;
    _record('session_start', parameters: {
      'platform': defaultTargetPlatform.name,
      if (device['os_version'] != null) 'os_version': device['os_version'],
      if (app?['version'] != null) 'app_version': app!['version'],
      if (app?['build'] != null) 'app_build': app!['build'],
      'sdk': 'flutter',
      'sdk_version': AppConstants.sdkVersion,
    });
  }

  /// Moves the queue onto disk (pending events survive restarts) and loads
  /// the install's anonymous id. Never throws.
  static Future<void> attachStorage() async {
    if (_box != null) return;
    try {
      final box = await ApiStudioHive.openBox<String>(
          HiveConstants.analyticsQueueBoxName);
      final stored = box.get(_anonymousIdKey);
      if (stored != null && stored.isNotEmpty) {
        // Events recorded before storage was ready carry the new id; use
        // the stored one so one install stays one user.
        final fresh = _anonymousId;
        _anonymousId = stored;
        if (fresh != null && fresh != stored) _rewriteAnonymousId(fresh);
      } else {
        await box.put(_anonymousIdKey, anonymousId);
      }
      for (final payload in _memory) {
        await box.add(payload);
      }
      _memory.clear();
      _box = box;
      await _trim();
      if (isEnabled && pendingCount > 0) unawaited(_upload());
    } catch (e) {
      debugPrint('[ApiStudio] Analytics queue not persisted ($e).');
    }
  }

  static void _rewriteAnonymousId(String from) {
    for (var i = 0; i < _memory.length; i++) {
      try {
        final event = jsonDecode(_memory[i]) as Map<String, dynamic>;
        if (event['anonymous_user_id'] == from) {
          event['anonymous_user_id'] = _anonymousId;
          _memory[i] = jsonEncode(event);
        }
      } catch (_) {}
    }
  }

  // ── Recording ────────────────────────────────────────────────────────

  /// Records the app's own event, e.g. `purchase` or `signup_completed`.
  /// Names are cut at [maxEventNameLength]; [parameters] keep the first
  /// [maxParameters] keys, with numbers, booleans and strings (cut at
  /// [maxParameterValueLength]). Do not put personal data in them.
  static void trackEvent(String name, {Map<String, Object?>? parameters}) {
    final clean = name.trim();
    if (clean.isEmpty) return;
    _record(clean, parameters: parameters);
  }

  /// Records a `screen_view` for [screenName]. Repeats of the screen
  /// already on top are ignored.
  static void trackScreen(String screenName,
      {Map<String, Object?>? parameters}) {
    final clean = screenName.trim();
    if (clean.isEmpty || !isEnabled) return;
    if (clean == _lastScreen) return;
    _lastScreen = _cut(clean, maxScreenNameLength);
    _record('screen_view', parameters: parameters);
  }

  static void _record(String name, {Map<String, Object?>? parameters}) {
    if (!isEnabled) return;
    try {
      final event = buildEvent(name, parameters: parameters);
      final payload = jsonEncode(event);
      final box = _box;
      if (box != null) {
        unawaited(box.add(payload).then((_) => _trim()).catchError((_) {}));
      } else {
        _memory.add(payload);
        if (_memory.length > maxPendingEvents) {
          _memory.removeRange(0, _memory.length - maxPendingEvents);
        }
      }
      if (pendingCount >= maxBatchSize) unawaited(_upload());
    } catch (_) {
      // Analytics must never affect the app.
    }
  }

  /// The JSON object sent to the backend for one event.
  @visibleForTesting
  static Map<String, Object?> buildEvent(String name,
      {Map<String, Object?>? parameters}) {
    return {
      'id': const UuidGenerator().v4(),
      'event_name': _cut(name, maxEventNameLength),
      if (_lastScreen != null) 'screen_name': _lastScreen,
      'anonymous_user_id': anonymousId,
      if (_sessionId != null) 'session_id': _sessionId,
      'timestamp': _now().toUtc().toIso8601String(),
      'parameters': cleanParameters(parameters),
    };
  }

  /// [parameters] limited to what the portal can show: at most
  /// [maxParameters] keys, values that are numbers, booleans, `null` or
  /// strings (anything else becomes its string form), strings cut at
  /// [maxParameterValueLength].
  @visibleForTesting
  static Map<String, Object?> cleanParameters(Map<String, Object?>? input) {
    final out = <String, Object?>{};
    if (input == null) return out;
    for (final entry in input.entries) {
      if (out.length >= maxParameters) break;
      final key = _cut(entry.key.trim(), maxParameterKeyLength);
      if (key.isEmpty) continue;
      final value = entry.value;
      out[key] = switch (value) {
        null || bool() => value,
        num() => value.isFinite ? value : null,
        String() => _cut(value, maxParameterValueLength),
        _ => _cut(value.toString(), maxParameterValueLength),
      };
    }
    return out;
  }

  static String _cut(String value, int max) =>
      value.length <= max ? value : value.substring(0, max);

  // ── Upload ───────────────────────────────────────────────────────────

  /// Sends every pending event now, ignoring backoff. Called by
  /// `ApiStudio.flush` and when the app goes to the background.
  static Future<void> uploadNow() async {
    if (!isEnabled) return;
    final inFlight = _inFlight;
    if (inFlight != null) await inFlight;
    await _upload(force: true);
  }

  static Future<void> _upload({bool force = false}) {
    final apiKey = _apiKey;
    if (apiKey == null || _isUploading || pendingCount == 0) {
      return Future<void>.value();
    }
    final retryAt = _retryAt;
    if (!force && retryAt != null && _now().isBefore(retryAt)) {
      return Future<void>.value();
    }
    _isUploading = true;
    return _inFlight = _drain(apiKey).whenComplete(() {
      _isUploading = false;
      _inFlight = null;
    });
  }

  static Future<void> _drain(String apiKey) async {
    try {
      final client = _client ??= SimpleHttpClient();
      var left = pendingCount;
      while (isEnabled && left > 0 && pendingCount > 0) {
        final batch = _peek(maxBatchSize);
        if (batch.isEmpty) return;
        final response = await client.post(
          Uri.parse(AppConstants.apiStudioAnalyticsEventsUrl),
          headers: {
            'Authorization': 'Bearer $apiKey',
            'Content-Type': 'application/json',
            'Accept': 'application/json',
          },
          body: '{"events":[${batch.map((e) => e.payload).join(',')}]}',
          timeout: _timeout,
          gzip: true,
        );
        final code = response.statusCode;
        final accepted = code >= 200 && code < 300;
        final rejected =
            code == 400 || code == 404 || code == 413 || code == 422;
        if (!accepted && !rejected) {
          // 401/403 (key revoked), 408, 429, 5xx, no response: retry later.
          _backoff();
          return;
        }
        if (rejected) {
          debugPrint('API Studio: Discarded rejected analytics batch '
              '(status $code).');
        }
        await _remove(batch.map((e) => e.key));
        left -= batch.length;
        _consecutiveFailures = 0;
        _retryAt = null;
      }
    } catch (_) {
      _backoff();
    }
  }

  static void _backoff() {
    _consecutiveFailures++;
    final ms = math.min(
      _maxBackoff.inMilliseconds,
      _minBackoff.inMilliseconds * (1 << math.min(_consecutiveFailures - 1, 8)),
    );
    _retryAt = _now().add(Duration(milliseconds: ms));
  }

  // ── Queue ────────────────────────────────────────────────────────────

  static List<({Object key, String payload})> _peek(int count) {
    final box = _box;
    final out = <({Object key, String payload})>[];
    if (box != null) {
      for (final key in box.keys) {
        if (out.length >= count) break;
        if (key == _anonymousIdKey) continue;
        final value = box.get(key);
        if (value != null) out.add((key: key as Object, payload: value));
      }
    }
    for (var i = 0; i < _memory.length && out.length < count; i++) {
      out.add((key: _MemoryKey(_memory[i]), payload: _memory[i]));
    }
    return out;
  }

  static Future<void> _remove(Iterable<Object> keys) async {
    final boxKeys = <Object>[];
    for (final key in keys) {
      if (key is _MemoryKey) {
        _memory.remove(key.payload);
      } else {
        boxKeys.add(key);
      }
    }
    final box = _box;
    if (box != null && boxKeys.isNotEmpty) await box.deleteAll(boxKeys);
  }

  static Future<void> _trim() async {
    final box = _box;
    if (box == null) return;
    final events = box.keys.where((k) => k != _anonymousIdKey).toList();
    final extra = events.length - maxPendingEvents;
    if (extra > 0) await box.deleteAll(events.take(extra).toList());
  }

  // ── Test hooks ───────────────────────────────────────────────────────

  @visibleForTesting
  static void debugOverride({
    SimpleHttpClient? client,
    DateTime Function()? now,
  }) {
    if (client != null) _client = client;
    if (now != null) _now = now;
  }

  @visibleForTesting
  static void debugReset() {
    configure(apiKey: null, enabled: false);
    _lifecycle?.dispose();
    _lifecycle = null;
    _box = null;
    _memory.clear();
    _client = null;
    _isUploading = false;
    _inFlight = null;
    _consecutiveFailures = 0;
    _retryAt = null;
    _backgroundedAt = null;
    _lastScreen = null;
    _anonymousId = null;
    _sessionId = null;
    _now = DateTime.now;
  }
}

/// Queue key of an event still in memory (before storage is ready).
class _MemoryKey {
  final String payload;
  const _MemoryKey(this.payload);
}
