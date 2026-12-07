import 'package:flutter/material.dart';

import '../../core/constants/app_strings.dart';
import '../../theme/api_inspector_theme_data.dart';
import '../../theme/app_text_styles.dart';
import '../../theme/dimensions.dart';

/// Asks the user to describe the problem before a support report is sent.
/// Returns the note (possibly empty), or `null` if they cancelled.
Future<String?> showSupportReportDialog(
  BuildContext context,
  ApiInspectorThemeData theme,
) =>
    showDialog<String>(
      context: context,
      builder: (_) => _SupportReportDialog(theme: theme),
    );

class _SupportReportDialog extends StatefulWidget {
  final ApiInspectorThemeData theme;

  const _SupportReportDialog({required this.theme});

  @override
  State<_SupportReportDialog> createState() => _SupportReportDialogState();
}

class _SupportReportDialogState extends State<_SupportReportDialog> {
  final _note = TextEditingController();

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    return AlertDialog(
      backgroundColor: theme.cardColor,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Dimensions.radiusLg)),
      title: Text(AppStrings.reportDialogTitle,
          style: AppTextStyles.headlineSmall
              .copyWith(color: theme.textPrimaryColor)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(AppStrings.reportDialogMessage,
              style: AppTextStyles.bodyMedium
                  .copyWith(color: theme.textSecondaryColor)),
          const SizedBox(height: Dimensions.md),
          TextField(
            key: const Key('apiStudioReportNote'),
            controller: _note,
            autofocus: true,
            minLines: 2,
            maxLines: 5,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              hintText: AppStrings.reportNoteHint,
              border: OutlineInputBorder(),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(AppStrings.cancel,
              style: AppTextStyles.labelLarge
                  .copyWith(color: theme.textSecondaryColor)),
        ),
        FilledButton.icon(
          key: const Key('apiStudioReportSend'),
          icon: const Icon(Icons.send_rounded, size: 16),
          label: const Text(AppStrings.send),
          onPressed: () => Navigator.of(context).pop(_note.text.trim()),
        ),
      ],
    );
  }
}
