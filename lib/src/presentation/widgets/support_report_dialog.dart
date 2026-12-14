import 'package:flutter/material.dart';

import '../../core/constants/app_strings.dart';
import '../../services/export_service.dart';
import '../../theme/api_inspector_theme_data.dart';
import '../../theme/app_text_styles.dart';
import '../../theme/dimensions.dart';
import '../../trail/support_report.dart';

/// Asks the user what went wrong, builds the PDF report while the dialog
/// shows progress, then opens the share sheet or saves it to Downloads.
/// Where apps cannot write to Downloads (iOS), the Download button opens
/// the share sheet, which offers "Save to Files".
///
/// Returns `true` once the report was saved or the share sheet was opened,
/// `false` if that failed, and `null` if the user cancelled. Without a [theme] the dialog
/// looks like the host app.
Future<bool?> reportProblem(
  BuildContext context,
  ExportService exportService, {
  ApiInspectorThemeData? theme,
  int maxApiLogs = SupportReportBuilder.maxApiLogsLimit,
  int maxBodyChars = 32 * 1024,
  bool includeBodies = true,
  Duration? since,
  Map<String, Object?>? extra,
  Rect? sharePositionOrigin,
}) async {
  var origin = sharePositionOrigin;
  if (origin == null) {
    final box = context.findRenderObject();
    if (box is RenderBox && box.hasSize) {
      origin = box.localToGlobal(Offset.zero) & box.size;
    }
  }
  var saved = false;
  final path = await showDialog<String>(
    context: context,
    builder: (_) => _SupportReportDialog(
      theme: theme,
      prepare: (note) => exportService.writeSupportReport(
        note: note,
        maxApiLogs: maxApiLogs,
        maxBodyChars: maxBodyChars,
        includeBodies: includeBodies,
        since: since,
        extra: extra,
      ),
      save: (path) async {
        final savedPath = await exportService.saveSupportReportFile(path);
        if (savedPath != null) saved = true;
        return savedPath;
      },
    ),
  );
  if (path == null) return saved ? true : null;
  try {
    await exportService.shareSupportReportFile(path,
        sharePositionOrigin: origin);
    return true;
  } catch (e) {
    debugPrint('[ApiStudio] Sharing the problem report failed: $e');
    return false;
  }
}

class _SupportReportDialog extends StatefulWidget {
  final ApiInspectorThemeData? theme;

  /// Builds the report with the user's note and returns its path.
  final Future<String> Function(String? note) prepare;

  /// Saves the report at a path to Downloads and returns its new path, or
  /// `null` if it has to be shared instead.
  final Future<String?> Function(String path) save;

  const _SupportReportDialog({
    required this.theme,
    required this.prepare,
    required this.save,
  });

  @override
  State<_SupportReportDialog> createState() => _SupportReportDialogState();
}

class _SupportReportDialogState extends State<_SupportReportDialog> {
  final _note = TextEditingController();
  bool _busy = false;
  bool _failed = false;
  String? _savedName;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _submit({required bool download}) async {
    setState(() {
      _busy = true;
      _failed = false;
      _savedName = null;
    });
    final note = _note.text.trim();
    try {
      final path = await widget.prepare(note.isEmpty ? null : note);
      final savedPath = download ? await widget.save(path) : null;
      if (!mounted) return;
      if (savedPath == null) {
        Navigator.of(context).pop(path); // share it
        return;
      }
      setState(() {
        _busy = false;
        _savedName = savedPath.split(RegExp(r'[/\\]')).last;
      });
    } catch (e) {
      debugPrint('[ApiStudio] Preparing the problem report failed: $e');
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        backgroundColor: theme?.cardColor,
        shape: theme == null
            ? null
            : RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(Dimensions.radiusLg)),
        scrollable: true,
        title: Text(AppStrings.reportDialogTitle,
            style: theme == null
                ? null
                : AppTextStyles.headlineSmall
                    .copyWith(color: theme.textPrimaryColor)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(AppStrings.reportDialogMessage,
                style: theme == null
                    ? null
                    : AppTextStyles.bodyMedium
                        .copyWith(color: theme.textSecondaryColor)),
            const SizedBox(height: Dimensions.md),
            TextField(
              key: const Key('apiStudioReportNote'),
              controller: _note,
              autofocus: true,
              enabled: !_busy,
              minLines: 2,
              maxLines: 5,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                hintText: AppStrings.reportNoteHint,
                border: OutlineInputBorder(),
              ),
            ),
            if (_busy)
              const Padding(
                padding: EdgeInsets.only(top: Dimensions.md),
                child: Row(children: [
                  SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(strokeWidth: 2)),
                  SizedBox(width: Dimensions.sm),
                  Text(AppStrings.reportPreparing),
                ]),
              ),
            if (_savedName case final String name)
              Padding(
                padding: const EdgeInsets.only(top: Dimensions.md),
                child: Text(AppStrings.reportSaved(name),
                    key: const Key('apiStudioReportSaved'),
                    style: theme == null
                        ? null
                        : AppTextStyles.bodyMedium
                            .copyWith(color: theme.textPrimaryColor)),
              ),
            if (_failed)
              Padding(
                padding: const EdgeInsets.only(top: Dimensions.sm),
                child: Text(AppStrings.reportFailed,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.of(context).pop(),
            child: Text(
                _savedName == null ? AppStrings.cancel : AppStrings.close,
                style: theme == null
                    ? null
                    : AppTextStyles.labelLarge
                        .copyWith(color: theme.textSecondaryColor)),
          ),
          TextButton(
            key: const Key('apiStudioReportDownload'),
            onPressed: _busy ? null : () => _submit(download: true),
            child: const Text(AppStrings.download),
          ),
          FilledButton.icon(
            key: const Key('apiStudioReportSend'),
            icon: const Icon(Icons.send_rounded, size: 16),
            label: const Text(AppStrings.send),
            onPressed: _busy ? null : () => _submit(download: false),
          ),
        ],
      ),
    );
  }
}
