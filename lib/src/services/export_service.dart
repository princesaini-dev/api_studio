import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../api_client/core/api_studio_remote_logger.dart';
import '../core/constants/app_constants.dart';
import '../core/redaction/redactor.dart';
import '../core/runtime/api_studio_runtime.dart';
import '../domain/entities/api_log_entity.dart';
import '../domain/repositories/api_log_repository.dart';
import '../trail/activity_trail.dart';
import '../trail/support_report.dart';
import 'export_formats.dart';

/// Writes exports to a temporary file and opens the platform share sheet.
/// All formats apply the active redaction rules (see [ExportFormats]).
class ExportService {
  final ApiLogRepository repository;

  const ExportService({required this.repository});

  Future<List<ApiLogEntity>> _fetchAllLogs() async {
    return repository.getLogs(const GetLogsParams(pageSize: 10000));
  }

  Future<String> exportAsJson() => _export(
      (l, r) => ExportFormats.toJson(l, redactor: r), 'api_studio_logs.json');

  Future<String> exportAsTxt() => _export(
      (l, r) => ExportFormats.toTxt(l, redactor: r), 'api_studio_logs.txt');

  /// Exports an HTTP Archive (HAR 1.2) file.
  Future<String> exportAsHar() => _export(
      (l, r) => ExportFormats.toHar(l, redactor: r), 'api_studio_logs.har');

  /// Exports a Postman Collection v2.1 file.
  Future<String> exportAsPostman() => _export(
      (l, r) => ExportFormats.toPostman(l, redactor: r),
      'api_studio.postman_collection.json');

  /// Builds a problem report from the activity trail and the newest
  /// [maxApiLogs] API calls, limited to the last [since] when given.
  /// Encoding runs on a background isolate.
  Future<ApiStudioSupportReport> buildSupportReport({
    String? note,
    int maxApiLogs = SupportReportBuilder.maxApiLogsLimit,
    int maxBodyChars = 32 * 1024,
    bool includeBodies = true,
    Duration? since,
    Map<String, Object?>? extra,
  }) async {
    final logs = await repository.getLogs(GetLogsParams(
        pageSize: maxApiLogs.clamp(1, SupportReportBuilder.maxApiLogsLimit),
        includeBodies: includeBodies));
    await ActivityTrail.settle();
    final trail = ActivityTrail.entries();
    final redactor = ApiStudioRuntime.redactor;
    final context = await supportContext(extra: extra);
    final lifecycleTracked = ActivityTrail.config?.trackAppLifecycle ?? false;
    final generatedAt = DateTime.now();
    ApiStudioSupportReport build() => SupportReportBuilder.build(
          trail: trail,
          logs: logs,
          redactor: redactor,
          context: context,
          generatedAt: generatedAt,
          note: note,
          maxApiLogs: maxApiLogs,
          maxBodyChars: maxBodyChars,
          includeBodies: includeBodies,
          since: since,
          lifecycleTracked: lifecycleTracked,
        );
    try {
      return await compute((_) => build(), null,
          debugLabel: 'ApiStudio.supportReport');
    } catch (_) {
      return build();
    }
  }

  /// Builds a problem report and shares it as three files: an `.html` page
  /// to read, a plain `.txt` and a `.json` with every detail. Returns the
  /// `.html` path.
  ///
  /// [sharePositionOrigin] anchors the share sheet on iPad.
  Future<String> shareSupportReport({
    String? note,
    int maxApiLogs = SupportReportBuilder.maxApiLogsLimit,
    int maxBodyChars = 32 * 1024,
    bool includeBodies = true,
    Duration? since,
    Map<String, Object?>? extra,
    Rect? sharePositionOrigin,
  }) async {
    final report = await buildSupportReport(
      note: note,
      maxApiLogs: maxApiLogs,
      maxBodyChars: maxBodyChars,
      includeBodies: includeBodies,
      since: since,
      extra: extra,
    );
    final dir = await getTemporaryDirectory();
    final text = File('${dir.path}/${report.fileStem}.txt');
    final json = File('${dir.path}/${report.fileStem}.json');
    final html = File('${dir.path}/${report.fileStem}.html');
    await text.writeAsString(report.text);
    await json.writeAsString(report.json);
    await html.writeAsString(report.html);
    await SharePlus.instance.share(ShareParams(
      files: [
        XFile(html.path, mimeType: 'text/html'),
        XFile(text.path, mimeType: 'text/plain'),
        XFile(json.path, mimeType: 'application/json'),
      ],
      subject: report.summary,
      text: report.findings.isEmpty
          ? report.summary
          : '${report.summary}\n\n'
              '${report.findings.take(5).map((f) => '• $f').join('\n')}',
      sharePositionOrigin: sharePositionOrigin,
    ));
    return html.path;
  }

  /// App, build, device, user, session and your app's own context
  /// (`ActivityTrailConfig.reportContext` plus [extra]) for a support
  /// report.
  static Future<Map<String, Object?>> supportContext(
      {Map<String, Object?>? extra}) async {
    final custom = <String, Object?>{};
    final provider = ActivityTrail.config?.reportContext;
    if (provider != null) {
      try {
        custom.addAll(
            await Future.value(provider()).timeout(const Duration(seconds: 3)));
      } catch (e) {
        custom['report_context_error'] = '$e';
      }
    }
    if (extra != null) custom.addAll(extra);
    return {
      'app': ApiStudioRemoteLogger.appInfo,
      'build': {
        'mode': kReleaseMode
            ? 'release'
            : kProfileMode
                ? 'profile'
                : 'debug',
        'platform': defaultTargetPlatform.name,
      },
      'device': {...ApiStudioRemoteLogger.deviceInfo, ..._displayInfo()},
      'user': ApiStudioRemoteLogger.userInfo,
      'session_id': ApiStudioRemoteLogger.sessionId,
      'sdk': const {
        'name': 'api_studio',
        'version': AppConstants.sdkVersion,
      },
      if (custom.isNotEmpty) 'custom': custom,
    };
  }

  /// Screen, text size, theme, locales and time zone: the settings that
  /// most often explain "it looks broken on my phone". Never throws.
  static Map<String, Object?> _displayInfo() {
    final info = <String, Object?>{};
    try {
      final dispatcher = PlatformDispatcher.instance;
      final view = dispatcher.views.isEmpty ? null : dispatcher.views.first;
      if (view != null && view.devicePixelRatio > 0) {
        final size = view.physicalSize / view.devicePixelRatio;
        info['screen'] =
            '${size.width.round()}×${size.height.round()} (logical)';
        info['pixel_ratio'] = view.devicePixelRatio;
      }
      info['text_scale'] = dispatcher.textScaleFactor;
      info['dark_mode'] = dispatcher.platformBrightness == Brightness.dark;
      info['locales'] = [
        for (final l in dispatcher.locales.take(3)) l.toLanguageTag(),
      ];
      final a11y = dispatcher.accessibilityFeatures;
      info['accessibility'] = [
        if (a11y.boldText) 'bold text',
        if (a11y.accessibleNavigation) 'screen reader',
        if (a11y.disableAnimations) 'animations off',
        if (a11y.highContrast) 'high contrast',
      ];
    } catch (_) {}
    try {
      final now = DateTime.now();
      final offset = now.timeZoneOffset;
      final sign = offset.isNegative ? '-' : '+';
      final minutes = offset.inMinutes.abs();
      info['time_zone'] = '${now.timeZoneName} (UTC$sign'
          '${(minutes ~/ 60).toString().padLeft(2, '0')}:'
          '${(minutes % 60).toString().padLeft(2, '0')})';
    } catch (_) {}
    return info;
  }

  /// Redacts and encodes on a background isolate: an export can hold
  /// hundreds of logs with megabytes of bodies, which would otherwise
  /// freeze the UI for seconds. Falls back to the current isolate if the
  /// work can't be sent (e.g. a custom redactor capturing app state).
  Future<String> _export(
    String Function(List<ApiLogEntity> logs, Redactor redactor) encode,
    String fileName,
  ) async {
    final logs = await _fetchAllLogs();
    final redactor = ApiStudioRuntime.redactor;
    String content;
    try {
      content = await compute((_) => encode(logs, redactor), null,
          debugLabel: 'ApiStudio.export');
    } catch (_) {
      content = encode(logs, redactor);
    }
    return _writeAndShare(content, fileName);
  }

  Future<String> _writeAndShare(String content, String fileName) async {
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/$fileName');
    await file.writeAsString(content);
    await SharePlus.instance.share(ShareParams(files: [XFile(file.path)]));
    return file.path;
  }
}
