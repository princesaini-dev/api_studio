import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../api_client/core/api_studio_remote_logger.dart';
import '../../crash/crash_breadcrumbs.dart';
import '../../crash/crash_reporter.dart';
import '../../domain/entities/api_log_entity.dart';
import '../../domain/repositories/api_log_repository.dart';
import '../../notification/services/notification_service.dart';
import '../../trail/activity_trail.dart';
import '../../trail/connectivity_tracker.dart';
import '../redaction/redactor.dart';
import '../runtime/api_studio_runtime.dart';

/// The single path every captured request goes through — `ApiStudio.log`,
/// the Dio / http integrations, [ApiStudioClient] and Edit & Run.
///
/// Order of operations: redact → truncate → store locally → notify →
/// queue for remote upload. Redaction always happens first, so unredacted
/// data never reaches storage, notifications or the network. Internal.
class LogPipeline {
  LogPipeline._();

  /// Local repository, wired by `DiService.init`.
  static ApiLogRepository? repository;

  /// Notification service, wired by `DiService.init`.
  static NotificationService? notificationService;

  /// Test hook invoked with every fully-prepared (redacted + truncated) log.
  /// Exposed publicly via `ApiStudio.debugLogListener`.
  static void Function(ApiLogEntity log)? debugListener;

  static const String truncationMarker = '…[truncated by API Studio';

  /// Redacts and truncates [raw] according to [ApiStudioRuntime].
  static ApiLogEntity prepare(ApiLogEntity raw) => prepareWith(
      raw, ApiStudioRuntime.redactor, ApiStudioRuntime.maxBodyBytes);

  /// [prepare] with explicit settings, so it can run on another isolate
  /// (where [ApiStudioRuntime]'s static state is not shared).
  static ApiLogEntity prepareWith(
      ApiLogEntity raw, Redactor redactor, int max) {
    final redacted = redactor.redact(raw);
    final req = truncate(redacted.requestBody, max);
    final res = truncate(redacted.responseBody, max);
    if (!req.truncated && !res.truncated) return redacted;
    return redacted.copyWith(
      requestBody: req.value,
      responseBody: res.value,
      isTruncated: true,
    );
  }

  /// Truncates [body] to at most [maxBytes] UTF-8 bytes, appending a marker
  /// that states how much was kept.
  ///
  /// Counts bytes over the UTF-16 code units instead of encoding the body,
  /// so a multi-megabyte body is not copied just to be measured, and never
  /// cuts a character in half.
  static ({String? value, bool truncated}) truncate(
      String? body, int maxBytes) {
    if (body == null || maxBytes <= 0) return (value: body, truncated: false);
    // Fast path: a UTF-16 string never encodes to more than 3 bytes per unit.
    if (body.length * 3 <= maxBytes) return (value: body, truncated: false);

    var total = 0;
    var cut = -1; // code-unit index where the kept prefix ends
    var kept = 0;
    final n = body.length;
    for (var i = 0; i < n; i++) {
      final c = body.codeUnitAt(i);
      final int size;
      if (c < 0x80) {
        size = 1;
      } else if (c < 0x800) {
        size = 2;
      } else if (c >= 0xD800 &&
          c <= 0xDBFF &&
          i + 1 < n &&
          (body.codeUnitAt(i + 1) & 0xFC00) == 0xDC00) {
        size = 4; // surrogate pair: one 4-byte character
      } else {
        size = 3; // includes lone surrogates, encoded as U+FFFD
      }
      if (cut < 0 && total + size > maxBytes) {
        cut = i;
        kept = total;
      }
      total += size;
      if (size == 4) i++;
    }
    if (cut < 0) return (value: body, truncated: false);
    return (
      value: '${body.substring(0, cut)}\n'
          '$truncationMarker: kept $kept of $total bytes]',
      truncated: true,
    );
  }

  /// Records a captured request. Never throws.
  ///
  /// Pass [prepared] when [raw] already went through [prepareWith] with the
  /// current runtime settings (see `ApiStudio.log`'s background path).
  ///
  /// Returns the stored (redacted) entity, or `null` when API Studio is
  /// disabled or the log could not be prepared.
  static Future<ApiLogEntity?> record(
    ApiLogEntity raw, {
    bool store = true,
    bool upload = true,
    ApiLogRepository? repository,
    NotificationService? notificationService,
    bool prepared = false,
  }) async {
    if (!ApiStudioRuntime.enabled) return null;

    final ApiLogEntity entity;
    try {
      entity = prepared ? raw : prepare(raw);
    } catch (e) {
      // If we cannot redact, we do not record at all.
      debugPrint('[ApiStudio] Dropped a log that could not be redacted: $e');
      return null;
    }

    try {
      debugListener?.call(entity);
    } catch (_) {}

    final repo = repository ?? LogPipeline.repository;
    if (store && repo != null) {
      try {
        await repo.saveLog(entity);
      } catch (_) {}
      final ns = notificationService ?? LogPipeline.notificationService;
      if (entity.hasError && ns != null && ns.hasProviders) {
        unawaited(ns.notifyApiFailed(entity).catchError((_) {}));
      }
    }

    if (ApiStudioCrashReporter.isEnabled || ActivityTrail.isEnabled) {
      CrashBreadcrumbs.addApiCall(entity);
      ConnectivityTracker.onApiCall(entity);
    }
    if (upload) ApiStudioRemoteLogger.enqueue(entity);
    return entity;
  }

  @visibleForTesting
  static void debugReset() {
    repository = null;
    notificationService = null;
    debugListener = null;
  }
}
