import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:hive_ce/hive.dart';

import '../api_client/core/api_studio_remote_logger.dart';
import '../core/constants/hive_constants.dart';
import '../core/runtime/api_studio_runtime.dart';
import '../data/datasources/hive_storage.dart';
import 'activity_trail_config.dart';
import 'connectivity_tracker.dart';
import 'tap_tracker.dart';

/// On-device record of what the user did and what happened: screens,
/// taps, API calls, app lifecycle changes, notes and crashes.
///
/// Unlike the crash breadcrumbs (the last 40 events of this launch, kept in
/// memory and sent with a cloud crash report), the trail is kept on disk
/// across launches and needs no API key. It is what a support report is
/// built from. Internal.
class ActivityTrail {
  ActivityTrail._();

  static const int maxMessageLength = 300;
  static const int _maxStackChars = 20 * 1000;
  static const int _maxCrashMessageChars = 2000;

  /// Trim only once this many entries over the limit, so a busy trail does
  /// not delete on every write.
  static const int _trimSlack = 50;

  static ActivityTrailConfig? _config;
  static final List<Map<String, Object?>> _memory = [];
  static Box<String>? _box;
  static AppLifecycleListener? _lifecycle;

  /// Disk writes run one after another, in recording order.
  static Future<void> _writes = Future<void>.value();

  /// Name of the screen on top, as reported by `ApiStudioNavigatorObserver`.
  /// Attached to taps, API calls and crashes.
  static String? currentScreen;

  /// Whether events are being recorded.
  static bool get isEnabled => _config != null && ApiStudioRuntime.enabled;

  static ActivityTrailConfig? get config => _config;

  /// Turns the trail on (with [config]) or off (`null`). Stored entries are
  /// kept either way.
  static void configure(ActivityTrailConfig? config) {
    _config = config;
    _lifecycle?.dispose();
    _lifecycle = null;
    if (config == null || !ApiStudioRuntime.enabled) {
      TapTracker.stop();
      ConnectivityTracker.stop();
      return;
    }
    if (config.trackConnectivity) {
      ConnectivityTracker.start();
    } else {
      ConnectivityTracker.stop();
    }
    if (config.trackTaps) {
      TapTracker.start();
    } else {
      TapTracker.stop();
    }
    if (config.trackAppLifecycle) {
      try {
        _lifecycle = AppLifecycleListener(
          onResume: () => record(category: 'app', message: 'App resumed'),
          onPause: () => record(category: 'app', message: 'App paused'),
        );
      } catch (_) {
        // No binding (pure Dart tests): lifecycle events are optional.
      }
    }
  }

  /// Moves the trail onto disk, drops entries older than
  /// [ActivityTrailConfig.maxAge] and keeps anything recorded before
  /// storage was ready. Never throws.
  static Future<void> attachStorage() async {
    final config = _config;
    if (_box != null || config == null) return;
    try {
      final box = await _openBox();
      final cutoff = DateTime.now().toUtc().subtract(config.maxAge);
      final expired = <dynamic>[
        for (final key in box.keys)
          if (_isExpired(box.get(key), cutoff)) key,
      ];
      if (expired.isNotEmpty) await box.deleteAll(expired);
      for (final entry in _memory) {
        await box.add(_encode(entry));
      }
      _memory.clear();
      _box = box;
      await _trim(box, slack: 0);
    } catch (e) {
      debugPrint('[ApiStudio] Activity trail not persisted ($e).');
    }
  }

  static Future<Box<String>> _openBox() async {
    try {
      return await ApiStudioHive.openBox<String>(
          HiveConstants.activityTrailBoxName);
    } catch (_) {
      // An unreadable trail is not worth failing startup over.
      await ApiStudioHive.deleteBox(HiveConstants.activityTrailBoxName);
      return ApiStudioHive.openBox<String>(HiveConstants.activityTrailBoxName);
    }
  }

  static bool _isExpired(String? raw, DateTime cutoff) {
    final entry = _decode(raw);
    final time = DateTime.tryParse('${entry?['timestamp']}');
    return time == null || time.isBefore(cutoff);
  }

  /// Records one event. No-op when the trail is off. Never throws.
  static void record({
    required String category,
    required String message,
    String? level,
    Map<String, Object?>? data,
    DateTime? timestamp,
  }) {
    if (!isEnabled) return;
    try {
      final screen = currentScreen;
      final entry = <String, Object?>{
        'timestamp': (timestamp ?? DateTime.now()).toUtc().toIso8601String(),
        'session_id': ApiStudioRemoteLogger.sessionId,
        'category': category,
        'message': _truncate(message, maxMessageLength),
        if (level != null) 'level': level,
        if (screen != null && category != 'navigation') 'screen': screen,
        if (data != null && data.isNotEmpty) 'data': data,
      };
      final box = _box;
      if (box != null) {
        final value = _encode(entry);
        _writes = _writes.then((_) => _write(box, value));
      } else {
        // Kept in its JSON form, like on disk, so a report can always
        // encode it (and send it to another isolate).
        _memory.add(_decode(_encode(entry)) ?? entry);
        final max = _config?.maxEntries ?? 0;
        if (_memory.length > max) {
          _memory.removeRange(0, _memory.length - max);
        }
      }
      if (category == 'tap' ||
          category == 'navigation' ||
          category == 'app' && message == 'App started') {
        ConnectivityTracker.onActivity();
      }
    } catch (_) {
      // Recording must never affect the app.
    }
  }

  /// Records a crash or a reported exception from a crash-reporter
  /// payload (see `ApiStudioCrashReporter.buildPayload`).
  static void recordCrash(Map<String, Object?> payload) {
    final type = '${payload['exception_type'] ?? 'Error'}';
    final message = '${payload['message'] ?? ''}';
    final fatal = payload['fatal'] == true;
    final handled = payload['handled'] == true;
    final stack = payload['stack_trace'] as String?;
    record(
      category: 'crash',
      level: fatal ? 'fatal' : 'error',
      message: message.isEmpty ? type : '$type: $message',
      data: {
        'exception_type': type,
        'message': _truncate(message, _maxCrashMessageChars),
        'fatal': fatal,
        'handled': handled,
        if (stack != null && stack.isNotEmpty)
          'stack_trace': _truncate(stack, _maxStackChars),
        if (payload['tags'] case final Object tags) 'tags': tags,
        if (payload['extra'] case final Object extra) 'extra': extra,
      },
    );
  }

  static Future<void> _write(Box<String> box, String value) async {
    try {
      await box.add(value);
      await _trim(box, slack: _trimSlack);
    } catch (_) {}
  }

  static Future<void> _trim(Box<String> box, {required int slack}) async {
    final max = _config?.maxEntries;
    if (max == null || box.length <= max + slack) return;
    await box.deleteAll(box.keys.take(box.length - max).toList());
  }

  /// Completes once every recorded entry is on disk.
  static Future<void> settle() => _writes;

  /// Every stored entry, oldest first (ordered by time, then by when it
  /// was recorded).
  static List<Map<String, Object?>> entries() {
    final box = _box;
    final raw = box != null
        ? [
            for (final value in box.values)
              if (_decode(value) case final Map<String, Object?> entry) entry,
          ]
        : List<Map<String, Object?>>.of(_memory);
    final indexed = [
      for (var i = 0; i < raw.length; i++)
        (i, DateTime.tryParse('${raw[i]['timestamp']}'), raw[i]),
    ];
    indexed.sort((a, b) {
      final at = a.$2, bt = b.$2;
      final byTime = (at == null || bt == null) ? 0 : at.compareTo(bt);
      return byTime != 0 ? byTime : a.$1.compareTo(b.$1);
    });
    return [for (final e in indexed) e.$3];
  }

  /// Deletes every stored entry.
  static Future<void> clear() {
    _memory.clear();
    final box = _box;
    if (box == null) return Future<void>.value();
    return _writes = _writes.then((_) async {
      try {
        await box.clear();
      } catch (_) {}
    });
  }

  static String _encode(Map<String, Object?> entry) =>
      jsonEncode(entry, toEncodable: (Object? o) => o.toString());

  static Map<String, Object?>? _decode(String? raw) {
    if (raw == null) return null;
    try {
      final value = jsonDecode(raw);
      return value is Map<String, Object?> ? value : null;
    } catch (_) {
      return null;
    }
  }

  static String _truncate(String value, int max) =>
      value.length <= max ? value : '${value.substring(0, max)}…';

  @visibleForTesting
  static void debugReset() {
    TapTracker.stop();
    ConnectivityTracker.stop();
    _lifecycle?.dispose();
    _lifecycle = null;
    _config = null;
    _memory.clear();
    _box = null;
    _writes = Future<void>.value();
    currentScreen = null;
  }
}
