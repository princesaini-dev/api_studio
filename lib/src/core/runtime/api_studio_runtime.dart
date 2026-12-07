import 'package:flutter/foundation.dart';

import '../constants/app_constants.dart';
import '../redaction/redaction_config.dart';
import '../redaction/redactor.dart';
import 'api_studio_audience.dart';
import 'api_studio_feature.dart';

/// Process-wide runtime configuration shared by the logging pipeline,
/// exporters and UI. Internal.
class ApiStudioRuntime {
  ApiStudioRuntime._();

  /// Master switch. When `false`, every capture/storage/upload path is a
  /// no-op. Set by `ApiStudio.initialize(enabled: ...)`.
  static bool enabled = false;

  /// Maximum size (in UTF-8 bytes) retained for a single request or
  /// response body. Larger bodies are truncated and flagged.
  static int maxBodyBytes = AppConstants.defaultMaxBodyBytes;

  /// Enabled add-ons (see [ApiStudioFeature]). API Logs are always on.
  static Set<ApiStudioFeature> features = const {};

  /// Who uses API Studio's screens; decides which tools they show.
  static ApiStudioAudience audience = ApiStudioAudience.developer;

  /// Whether the screens are in [ApiStudioAudience.endUser] mode.
  static bool get isEndUser => audience == ApiStudioAudience.endUser;

  static RedactionConfig _redaction = const RedactionConfig();
  static Redactor _redactor = Redactor(_redaction);

  static RedactionConfig get redaction => _redaction;

  static set redaction(RedactionConfig value) {
    _redaction = value;
    _redactor = Redactor(value);
  }

  static Redactor get redactor => _redactor;

  @visibleForTesting
  static void debugReset() {
    enabled = false;
    maxBodyBytes = AppConstants.defaultMaxBodyBytes;
    features = const {};
    audience = ApiStudioAudience.developer;
    redaction = const RedactionConfig();
  }
}
