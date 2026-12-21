import 'dart:async';

import 'package:flutter/foundation.dart';

import 'analytics/analytics_tracker.dart';
import 'api_client/client/api_studio_client.dart';
import 'api_client/core/api_studio_performance_uploader.dart';
import 'api_client/core/api_studio_remote_logger.dart';
import 'core/flutter_ui.dart';
import 'core/pipeline/log_entry_builder.dart';
import 'core/pipeline/log_pipeline.dart';
import 'core/redaction/redaction_config.dart';
import 'core/runtime/api_studio_audience.dart';
import 'core/runtime/api_studio_feature.dart';
import 'core/runtime/api_studio_runtime.dart';
import 'crash/crash_breadcrumbs.dart';
import 'crash/crash_reporter.dart';
import 'domain/entities/api_log_entity.dart';
import 'domain/entities/performance_snapshot.dart';
import 'notification/config/notification_config.dart';
import 'presentation/screens/api_studio_navigation_screen.dart';
import 'presentation/screens/file_explorer_screen.dart';
import 'presentation/screens/inspector_list_screen.dart';
import 'presentation/screens/performance_inspector_screen.dart';
import 'presentation/widgets/api_studio_floating_button.dart';
import 'presentation/widgets/support_report_dialog.dart' as problem_report;
import 'services/connectivity_service.dart';
import 'services/di_service.dart';
import 'services/failed_api_count_service.dart';
import 'services/performance_monitor.dart';
import 'theme/api_inspector_theme.dart';
import 'theme/api_inspector_theme_data.dart';
import 'trail/activity_trail.dart';
import 'trail/activity_trail_config.dart';
import 'trail/support_report.dart';

/// Entry point for API Studio: configuration, capture and UI.
///
/// ```dart
/// await ApiStudio.initialize();
/// dio.interceptors.add(ApiStudioDioInterceptor()); // package:api_studio_dio
/// // anywhere:
/// ApiStudio.showNavigation(context);
/// ```
class ApiStudio {
  ApiStudio._();

  static ApiInspectorThemeData _themeData = const ApiInspectorThemeData();
  static bool _isInitialized = false;
  static bool _enableApiClient = true;
  static String? _baseUrl;
  static AppLifecycleListener? _lifecycleListener;
  static GlobalKey<NavigatorState>? _navigatorKey;
  static bool _isOpen = false;
  static bool _launchRecorded = false;

  /// Whether [initialize] has been called at least once.
  static bool get isInitialized => _isInitialized;

  /// Whether API Studio is active: [initialize] has run with
  /// `enabled: true` (the default in debug builds).
  ///
  /// When `false`, every capture, storage, UI and upload API is a no-op.
  /// Integrations (`ApiStudioDioInterceptor`, `ApiStudioHttpClient`) check
  /// this first so disabled builds pay almost nothing.
  static bool get isEnabled => _isInitialized && ApiStudioRuntime.enabled;

  /// Add-ons enabled via `initialize(features: ...)`.
  static Set<ApiStudioFeature> get features =>
      Set.unmodifiable(ApiStudioRuntime.features);

  /// Whether the built-in API Client was enabled during [initialize].
  static bool get isApiClientEnabled => _enableApiClient;

  /// The base URL configured via [initialize], or `null` if none was
  /// provided (or [isApiClientEnabled] is `false`).
  static String? get configuredBaseUrl => _baseUrl;

  /// The active redaction configuration.
  static RedactionConfig get redaction => ApiStudioRuntime.redaction;

  /// Per-body size limit in UTF-8 bytes (see `initialize(maxBodyBytes:)`).
  /// Integrations use it to avoid buffering more than will be kept.
  static int get maxBodyBytes => ApiStudioRuntime.maxBodyBytes;

  /// Navigator key used by [open] and [showFloatingButton] when no
  /// [BuildContext] is available.
  ///
  /// Either hand this key to your app —
  /// `MaterialApp(navigatorKey: ApiStudio.navigatorKey)` — or pass your
  /// existing key via `ApiStudio.initialize(navigatorKey: ...)` (or assign
  /// it to this property).
  static GlobalKey<NavigatorState> get navigatorKey =>
      _navigatorKey ??= GlobalKey<NavigatorState>(debugLabel: 'ApiStudio');

  static set navigatorKey(GlobalKey<NavigatorState> key) => _navigatorKey = key;

  /// Single, unified entry point that configures every API Studio feature.
  ///
  /// ```dart
  /// Future<void> main() async {
  ///   WidgetsFlutterBinding.ensureInitialized();
  ///   await ApiStudio.initialize(apiKey: 'YOUR_API_KEY'); // apiKey optional
  ///   runApp(const MyApp());
  /// }
  /// ```
  ///
  /// [enabled] is the master switch and defaults to [kDebugMode]. When it is
  /// `false` (e.g. release builds), nothing is initialized: no local
  /// storage, no timers, no frame callbacks, no network calls, and every
  /// public API becomes a cheap no-op. To use API Studio in a QA/profile
  /// build, pass `enabled: true` explicitly.
  ///
  /// [apiKey] is optional. When it is `null` or empty, remote logging to
  /// the API Studio cloud is completely disabled.
  ///
  /// [redaction] controls which headers, query parameters and JSON body
  /// keys are masked before anything is stored, uploaded or exported. The
  /// defaults are always applied unless you opt out — see [RedactionConfig].
  ///
  /// [maxStoredLogs] (default 500) and [logRetention] (default 7 days)
  /// bound local storage; older logs are pruned automatically.
  /// [maxBodyBytes] (default 1 MB) truncates oversized request/response
  /// bodies and marks them as truncated.
  ///
  /// [baseUrl] / [enableApiClient] configure the optional built-in
  /// [ApiStudioClient]. When [enableApiClient] is `false`, nothing
  /// client-related is created. If you use [ApiStudioClient] for real
  /// traffic, it is still initialized when [enabled] is `false` — it simply
  /// stops being logged.
  ///
  /// [features] enables optional add-on tabs next to API Logs (the core):
  /// [ApiStudioFeature.performance] and [ApiStudioFeature.fileExplorer].
  /// None are enabled by default; with only API Logs, the API Studio screen
  /// has no bottom bar. `showPerformanceInspector` / `showFileExplorer`
  /// still open those screens directly when called.
  ///
  /// [enablePerformanceMonitoring] opts in to performance collection and
  /// aggregated telemetry upload (at most once per interval, requires
  /// [apiKey]). Defaults to `false`.
  ///
  /// [enableCrashReporting] reports uncaught Flutter and Dart errors to the
  /// portal's Issues page, grouped by stack trace, with the API calls and
  /// screens that led up to them (requires [apiKey]). Defaults to `false`.
  /// Existing `FlutterError.onError` / `PlatformDispatcher.onError`
  /// handlers keep working: API Studio calls them after recording the error.
  /// Add [ApiStudioNavigatorObserver] to your app's `navigatorObservers`
  /// to include screen changes.
  ///
  /// [enableAnalytics] (default `true`) sends app analytics to the portal's
  /// Analytics page when [apiKey] is set: sessions, screen views (with
  /// [ApiStudioNavigatorObserver] or [trackScreen]) and your own events
  /// from [trackEvent]. Users are counted by a random id kept on the
  /// device. Pass `false` to send none.
  ///
  /// [uploadLogs] (default `true`) sends captured API logs to the cloud
  /// portal when [apiKey] is set. Pass `false` to use the key only for
  /// crash reports and performance telemetry, e.g. in a production app
  /// whose request bodies belong to your users.
  ///
  /// [navigatorKey] lets [open] and [showFloatingButton] work without a
  /// [BuildContext].
  ///
  /// [activityTrail] turns on the activity trail: screens (with
  /// [ApiStudioNavigatorObserver]), taps, API calls, app lifecycle changes
  /// and crashes are kept on the device, across launches, so a user can
  /// send them with [shareSupportReport]. Needs no [apiKey]; uncaught errors
  /// are recorded even without `enableCrashReporting`.
  ///
  /// [audience] decides which tools the screens show. Use
  /// [ApiStudioAudience.endUser] when the screens are reachable by your
  /// app's users (e.g. "Report a problem" in Settings): logs become
  /// read-only, **Send report** is the main action, and Edit & Run, cURL,
  /// deleting logs, the File Explorer and the dashboard link are hidden.
  ///
  /// [appVersion], [appBuild] and [appFlavor] are attached to logs uploaded
  /// to the cloud portal so you can tell which build a failure came from.
  /// Identify the tester with [setUser].
  ///
  /// Calling [initialize] more than once is safe: the latest values are
  /// applied, while one-time setup (local storage) only runs once.
  static Future<void> initialize({
    bool? enabled,
    String? apiKey,
    String? baseUrl,
    bool enableApiClient = true,
    ApiInspectorThemeData? theme,
    int? maxStoredLogs,
    Duration? logRetention,
    int? maxBodyBytes,
    RedactionConfig? redaction,
    GlobalKey<NavigatorState>? navigatorKey,
    Set<ApiStudioFeature>? features,
    String? appVersion,
    String? appBuild,
    String? appFlavor,
    Duration? requestTimeout,
    bool enableConnectivityStream = false,
    bool enableFailedApiStream = false,
    bool enablePerformanceMonitoring = false,
    bool enableCrashReporting = false,
    bool uploadLogs = true,
    bool enableAnalytics = true,
    ActivityTrailConfig? activityTrail,
    ApiStudioAudience audience = ApiStudioAudience.developer,
    NotificationConfig? notificationConfig,
    Duration clientTimeout = const Duration(seconds: 30),
    Map<String, String> clientDefaultHeaders = const {},
    ClientConfig? clientConfig,
  }) async {
    final isOn = enabled ?? kDebugMode;
    final effectiveApiKey =
        (apiKey != null && apiKey.trim().isNotEmpty) ? apiKey : null;
    final effectiveBaseUrl =
        (baseUrl != null && baseUrl.trim().isNotEmpty) ? baseUrl : null;

    if (baseUrl != null && baseUrl.trim().isEmpty) {
      debugPrint(
        '[ApiStudio] initialize() received an empty baseUrl — ignoring it. '
        'ApiStudioClient will remain uninitialized until a valid baseUrl is provided.',
      );
    }

    _enableApiClient = enableApiClient;
    _baseUrl = effectiveBaseUrl;
    if (theme != null) _themeData = theme;
    if (navigatorKey != null) _navigatorKey = navigatorKey;
    if (redaction != null) ApiStudioRuntime.redaction = redaction;
    if (maxBodyBytes != null) ApiStudioRuntime.maxBodyBytes = maxBodyBytes;
    ApiStudioRuntime.audience = audience;
    ApiStudioRuntime.features = {
      ...?features,
      if (enablePerformanceMonitoring) ApiStudioFeature.performance,
    };
    if (audience == ApiStudioAudience.endUser &&
        ApiStudioRuntime.features.contains(ApiStudioFeature.fileExplorer)) {
      debugPrint('[ApiStudio] The File Explorer is never shown to end users '
          '(audience: ApiStudioAudience.endUser); ignoring it.');
      ApiStudioRuntime.features = {...ApiStudioRuntime.features}
        ..remove(ApiStudioFeature.fileExplorer);
    }

    if (!isOn) {
      _disable();
      _initClient(
          effectiveBaseUrl, clientTimeout, clientDefaultHeaders, clientConfig);
      _isInitialized = true;
      return;
    }

    ApiStudioRuntime.enabled = true;

    _warnIfCloudTurnedOff(effectiveApiKey, uploadLogs, enableCrashReporting);

    try {
      ApiStudioRemoteLogger.setAppInfo(
          version: appVersion, build: appBuild, flavor: appFlavor);
      ApiStudioRemoteLogger.configure(uploadLogs ? effectiveApiKey : null);
    } catch (_) {
      // Never let logging setup affect app startup.
    }

    if (activityTrail == null && ActivityTrail.isEnabled) {
      debugPrint('[ApiStudio] initialize() was called again without '
          'activityTrail: the activity trail is now OFF for this launch. '
          'Pass the same ActivityTrailConfig again to keep it on.');
    }
    try {
      ActivityTrail.configure(activityTrail);
    } catch (_) {
      // Never let activity trail setup affect app startup.
    }

    try {
      // Installed before storage so errors thrown during startup are kept.
      ApiStudioCrashReporter.configure(
        apiKey: effectiveApiKey,
        enabled: enableCrashReporting,
        recordLocally: activityTrail != null,
      );
    } catch (_) {
      // Never let crash reporting setup affect app startup.
    }

    try {
      await DiService.init(
        maxStoredLogs: maxStoredLogs,
        logRetention: logRetention,
        requestTimeout: requestTimeout,
        enableConnectivityStream: enableConnectivityStream,
        enableFailedApiStream: enableFailedApiStream,
        notificationConfig: notificationConfig,
        enableApiClient: enableApiClient,
      );
    } catch (e) {
      debugPrint('[ApiStudio] Local storage unavailable: $e');
    }

    if (activityTrail != null) {
      await ActivityTrail.attachStorage();
      if (!_launchRecorded) {
        _launchRecorded = true;
        ActivityTrail.record(
          category: 'app',
          message: 'App started',
          data: {...?ApiStudioRemoteLogger.appInfo},
        );
      }
    }

    try {
      ApiStudioAnalytics.configure(
        apiKey: effectiveApiKey,
        enabled: enableAnalytics,
      );
    } catch (_) {
      // Never let analytics setup affect app startup.
    }

    if (effectiveApiKey != null) {
      // Pending cloud uploads survive restarts once the queue is on disk.
      if (uploadLogs) await ApiStudioRemoteLogger.attachPersistentQueue();
      if (enableAnalytics) await ApiStudioAnalytics.attachStorage();
      if (enableCrashReporting) {
        // Sends crashes saved before the previous launch was killed.
        await ApiStudioCrashReporter.attachPersistentQueue();
      }
    }

    _initClient(
        effectiveBaseUrl, clientTimeout, clientDefaultHeaders, clientConfig);

    try {
      PerformanceTelemetryUploader.configure(
        apiKey: effectiveApiKey,
        enabled: enablePerformanceMonitoring,
      );
      if (enablePerformanceMonitoring) {
        PerformanceMonitor.instance.start();
      } else {
        PerformanceMonitor.instance.stopRecording();
        PerformanceMonitor.instance.stop();
      }
    } catch (_) {
      // Never let performance telemetry setup affect app startup.
    }

    try {
      _lifecycleListener?.dispose();
      _lifecycleListener = null;
      if (effectiveApiKey != null) {
        _lifecycleListener = AppLifecycleListener(
          onHide: () => unawaited(flush()),
          onPause: () => unawaited(flush()),
          onDetach: () => unawaited(flush()),
        );
      }
    } catch (_) {
      // Optional lifecycle binding in headless or test environments
    }

    _isInitialized = true;
  }

  /// A second [initialize] without `apiKey` (e.g. to reset the client)
  /// silently stops cloud logging for the rest of the launch; say so.
  static void _warnIfCloudTurnedOff(
    String? apiKey,
    bool uploadLogs,
    bool enableCrashReporting,
  ) {
    final stopsUploads =
        ApiStudioRemoteLogger.isEnabled && (apiKey == null || !uploadLogs);
    final stopsCrashes = ApiStudioCrashReporter.isEnabled &&
        (apiKey == null || !enableCrashReporting);
    if (!stopsUploads && !stopsCrashes) return;
    debugPrint(
      '[ApiStudio] initialize() was called again '
      '${apiKey == null ? 'without an apiKey' : 'with uploads or crash reporting off'}: '
      '${[
        if (stopsUploads) 'cloud log upload',
        if (stopsCrashes) 'crash reporting',
      ].join(' and ')} '
      'is now OFF for this launch. Pass the same apiKey again, or use '
      'ApiStudioClient.initialize() to only change the client.',
    );
  }

  static void _initClient(
    String? baseUrl,
    Duration timeout,
    Map<String, String> defaultHeaders,
    ClientConfig? config,
  ) {
    if (!_enableApiClient || baseUrl == null) return;
    try {
      ApiStudioClient.initialize(
        baseUrl: baseUrl,
        timeout: timeout,
        defaultHeaders: defaultHeaders,
        config: config,
      );
    } catch (_) {
      // Never let client setup affect app startup.
    }
  }

  /// Tears down every active subsystem without touching storage.
  static void _disable() {
    ApiStudioRuntime.enabled = false;
    try {
      ApiStudioRemoteLogger.configure(null);
      ApiStudioCrashReporter.configure(apiKey: null, enabled: false);
      ActivityTrail.configure(null);
      PerformanceTelemetryUploader.configure(apiKey: null, enabled: false);
      ApiStudioAnalytics.configure(apiKey: null, enabled: false);
      if (PerformanceMonitor.instance.isMonitoring) {
        PerformanceMonitor.instance.stop();
      }
      _lifecycleListener?.dispose();
      _lifecycleListener = null;
      hideFloatingButton();
    } catch (_) {}
  }

  /// Legacy initializer.
  @Deprecated(
    'Use ApiStudio.initialize(...) instead, which also supports the '
    '`enabled` master switch and redaction. Will be removed in 2.0.0.',
  )
  static Future<void> init({
    ApiInspectorThemeData? theme,
    int? maxStoredLogs,
    Duration? requestTimeout,
    bool enableConnectivityStream = false,
    bool enableFailedApiStream = false,
    NotificationConfig? notificationConfig,
    bool enableApiClient = true,
  }) =>
      initialize(
        theme: theme,
        maxStoredLogs: maxStoredLogs,
        requestTimeout: requestTimeout,
        enableConnectivityStream: enableConnectivityStream,
        enableFailedApiStream: enableFailedApiStream,
        notificationConfig: notificationConfig,
        enableApiClient: enableApiClient,
      );

  /// Initialises [ApiStudioClient] with the given [baseUrl] and optional
  /// [config].
  @Deprecated(
    'Use ApiStudio.initialize(baseUrl: ..., enableApiClient: true) instead. '
    'This method is kept for backward compatibility and will be removed in a future release.',
  )
  static void initClient({
    required String baseUrl,
    Duration timeout = const Duration(seconds: 30),
    Map<String, String> defaultHeaders = const {},
    ClientConfig? config,
  }) {
    ApiStudioClient.initialize(
      baseUrl: baseUrl,
      timeout: timeout,
      defaultHeaders: defaultHeaders,
      config: config,
    );
  }

  /// One-off internet reachability check. Works regardless of [isEnabled],
  /// since it returns real data your app may depend on.
  static Future<bool> isInternetConnected() => DiService.isInternetAvailable;

  /// Connectivity changes. Requires `enableConnectivityStream: true`.
  static Stream<bool> get internetConnectivityStream =>
      ConnectivityService.instance.stream;

  /// Number of failed API calls captured this session. Requires
  /// `enableFailedApiStream: true`.
  static int get failedApiCount =>
      FailedApiCountService.instance.failedApiCount;

  /// Stream of [failedApiCount] updates.
  static Stream<int> get failedApiCountStream =>
      FailedApiCountService.instance.stream;

  static bool _guardUi(String method) {
    if (isEnabled && DiService.isInitialized) return true;
    assert(() {
      debugPrint('[ApiStudio] $method() ignored: API Studio is '
          '${isEnabled ? 'not ready (storage failed to initialize)' : 'disabled or not initialized'}.');
      return true;
    }());
    return false;
  }

  static Future<void> _push(NavigatorState navigator, Widget child,
      ApiInspectorThemeData? theme) async {
    final effectiveTheme = theme ?? _themeData;
    _isOpen = true;
    try {
      await navigator.push(
        PageRouteBuilder<void>(
          pageBuilder: (_, __, ___) =>
              ApiInspectorTheme(data: effectiveTheme, child: child),
          transitionsBuilder: (_, animation, __, child) =>
              FadeTransition(opacity: animation, child: child),
          transitionDuration: const Duration(milliseconds: 250),
        ),
      );
    } finally {
      _isOpen = false;
    }
  }

  /// Opens the API Inspector (logs list). No-op when disabled.
  static void show(
    BuildContext context, {
    ApiInspectorThemeData? theme,
  }) {
    if (!_guardUi('show')) return;
    unawaited(_push(Navigator.of(context), const InspectorListScreen(), theme));
  }

  /// Opens the read-only File Explorer. No-op when disabled.
  ///
  /// **Warning:** the File Explorer can browse and share files from your
  /// app's sandbox (databases, caches, tokens stored on disk). It is only
  /// available while API Studio is enabled — never pass `enabled: true` in
  /// builds that reach end users.
  static void showFileExplorer(
    BuildContext context, {
    ApiInspectorThemeData? theme,
  }) {
    if (!_guardUi('showFileExplorer')) return;
    if (ApiStudioRuntime.isEndUser) {
      debugPrint('[ApiStudio] showFileExplorer() ignored: the File Explorer '
          'is never shown to end users.');
      return;
    }
    unawaited(_push(Navigator.of(context), const FileExplorerScreen(), theme));
  }

  /// Opens the Performance Inspector as a full-screen page. No-op when
  /// disabled.
  static void showPerformanceInspector(
    BuildContext context, {
    ApiInspectorThemeData? theme,
  }) {
    if (!_guardUi('showPerformanceInspector')) return;
    unawaited(_push(
        Navigator.of(context), const PerformanceInspectorScreen(), theme));
  }

  /// Opens the unified API Studio container — [ApiStudioNavigationScreen] —
  /// with API Logs, Performance and File Explorer tabs. No-op when disabled.
  ///
  /// [initialIndex] selects which tab is shown first (`0` = Logs,
  /// `1` = Performance, `2` = Files); a disabled add-on falls back to Logs.
  static void showNavigation(
    BuildContext context, {
    ApiInspectorThemeData? theme,
    int initialIndex = 0,
  }) {
    if (!_guardUi('showNavigation')) return;
    unawaited(_push(Navigator.of(context),
        ApiStudioNavigationScreen(initialIndex: initialIndex), theme));
  }

  /// Opens the unified API Studio screen without a [BuildContext], using
  /// [navigatorKey]. No-op when disabled or when the key is not attached to
  /// a navigator.
  static void open({ApiInspectorThemeData? theme, int initialIndex = 0}) {
    if (!_guardUi('open')) return;
    final navigator = _navigatorKey?.currentState;
    if (navigator == null) {
      debugPrint('[ApiStudio] open() needs ApiStudio.navigatorKey to be '
          'attached to your MaterialApp (or passed to initialize()).');
      return;
    }
    if (_isOpen) return;
    unawaited(_push(navigator,
        ApiStudioNavigationScreen(initialIndex: initialIndex), theme));
  }

  // ── Floating debug button ──────────────────────────────────────────

  static OverlayEntry? _floatingEntry;

  /// Whether the floating debug button is currently shown.
  static bool get isFloatingButtonVisible => _floatingEntry != null;

  /// Shows a draggable floating button that opens API Studio when tapped.
  ///
  /// Uses the root [Overlay] of [context], or of [navigatorKey] when
  /// [context] is omitted. Call it after the first frame, e.g. from
  /// `initState` via `WidgetsBinding.instance.addPostFrameCallback`.
  /// No-op when disabled or already visible.
  static void showFloatingButton([BuildContext? context]) {
    if (!_guardUi('showFloatingButton') || _floatingEntry != null) return;
    final overlay = context != null
        ? Overlay.maybeOf(context, rootOverlay: true)
        : _navigatorKey?.currentState?.overlay;
    if (overlay == null) {
      debugPrint('[ApiStudio] showFloatingButton() could not find an Overlay.');
      return;
    }
    final entry = OverlayEntry(
      builder: (ctx) => ApiStudioFloatingButton(
        onTap: () {
          if (_isOpen) return;
          final navigator = Navigator.maybeOf(ctx, rootNavigator: true) ??
              _navigatorKey?.currentState;
          if (navigator != null && isEnabled) {
            unawaited(
                _push(navigator, const ApiStudioNavigationScreen(), null));
          }
        },
      ),
    );
    _floatingEntry = entry;
    overlay.insert(entry);
  }

  /// Removes the floating debug button, if shown.
  static void hideFloatingButton() {
    _floatingEntry?.remove();
    _floatingEntry = null;
  }

  // ── Performance Monitoring API ─────────────────────────────────────

  /// Starts performance monitoring (frame timings, memory polling). No-op
  /// when disabled.
  static void startPerformanceMonitoring() {
    if (!isEnabled) return;
    PerformanceMonitor.instance.start();
  }

  /// Stops performance monitoring.
  static void stopPerformanceMonitoring() => PerformanceMonitor.instance.stop();

  /// A broadcast stream of [PerformanceSnapshot] updates.
  static Stream<PerformanceSnapshot> get performanceStream =>
      PerformanceMonitor.instance.snapshotStream;

  // ── Cloud Sync & Universal Logging API ──────────────────────────────

  /// Identifies the tester / signed-in user on logs uploaded to the cloud
  /// portal, so you can filter "everything Priya saw". Call it again after
  /// sign-in, and with no arguments on sign-out. Sent to the cloud only
  /// when an API key is configured, and included in support reports;
  /// never stored on the device.
  static void setUser({String? id, String? name, String? email}) =>
      ApiStudioRemoteLogger.setUser(id: id, name: name, email: email);

  /// Records one of your app's own events for the portal's Analytics page,
  /// e.g. `ApiStudio.trackEvent('purchase', parameters: {'plan': 'pro'})`.
  ///
  /// Sent only when an API key is set and `enableAnalytics` is on (the
  /// default). Names are cut at 100 characters; [parameters] keep the
  /// first 25 keys, with numbers, booleans and strings (cut at 500
  /// characters). Do not put personal data in them.
  static void trackEvent(String name, {Map<String, Object?>? parameters}) {
    if (!isEnabled) return;
    ApiStudioAnalytics.trackEvent(name, parameters: parameters);
  }

  /// Records a screen view for the portal's Analytics page. Not needed for
  /// screens [ApiStudioNavigatorObserver] already sees (named routes); use
  /// it for tabs, bottom sheets or routes without a name. Repeats of the
  /// screen already on top are ignored.
  static void trackScreen(String screenName,
      {Map<String, Object?>? parameters}) {
    if (!isEnabled) return;
    ApiStudioAnalytics.trackScreen(screenName, parameters: parameters);
  }

  /// Identifier of this app launch, sent with every uploaded log. Filter by
  /// it in the portal to see one session's requests in order.
  static String get sessionId => ApiStudioRemoteLogger.sessionId;

  /// Immediately flushes all pending remote logs to the API Studio Cloud
  /// portal (`https://apistudio.cloud/`). No-op when disabled or when no
  /// API key is configured.
  /// Reports an error your app caught itself (e.g. in a `catch` block) to
  /// the portal's Issues page. Requires `enableCrashReporting: true`.
  ///
  /// [tags] are short searchable values (`{'screen': 'checkout'}`), [extra]
  /// is any JSON-encodable context (sensitive keys are masked by the
  /// backend). Events with the same [fingerprint] are grouped into one
  /// issue instead of grouping by stack trace.
  static void captureException(
    Object error, {
    StackTrace? stackTrace,
    bool fatal = false,
    Map<String, String>? tags,
    Map<String, Object?>? extra,
    List<String>? fingerprint,
  }) {
    if (!isEnabled) return;
    ApiStudioCrashReporter.capture(
      error,
      stackTrace ?? StackTrace.current,
      fatal: fatal,
      handled: true,
      tags: tags,
      extra: extra,
      fingerprint: fingerprint,
    );
  }

  /// Adds a note to the trail attached to the next crash report, and to
  /// the activity trail when it is on, e.g.
  /// `ApiStudio.addBreadcrumb('Order 42 saved offline', category: 'sync')`.
  /// API calls, taps and (with [ApiStudioNavigatorObserver]) screen changes
  /// are recorded automatically.
  static void addBreadcrumb(
    String message, {
    String category = 'log',
    Map<String, Object?>? data,
  }) {
    if (!isEnabled) return;
    CrashBreadcrumbs.add(category: category, message: message, data: data);
  }

  // ── Activity trail & support reports ───────────────────────────────

  /// Whether the activity trail is recording (see `initialize(activityTrail:)`).
  static bool get isActivityTrailEnabled => ActivityTrail.isEnabled;

  /// Builds a problem report: app, device and user context, the activity
  /// trail (screens, taps, API calls, crashes; across recent launches) and
  /// the newest [maxApiLogs] API calls with their request and response,
  /// redacted. At most 50 API calls are included; a larger [maxApiLogs] is
  /// lowered to 50. Use it to send the report through your own backend.
  /// Returns `null` when API Studio is disabled.
  ///
  /// [note] is the user's own description of the problem. Bodies longer
  /// than [maxBodyChars] are cut in the report; [includeBodies] `false`
  /// leaves them out. [since] limits the report to recent activity, e.g.
  /// `Duration(hours: 24)`; `null` (the default) sends everything stored.
  ///
  /// The report opens with key findings (crashes, failed and empty API
  /// calls, launches that stopped while in use), then app, build and
  /// device details, launches, per-screen numbers (visits, time on screen,
  /// taps, API calls, crashes), the timeline and every API call.
  ///
  /// [extra] adds your app's own details for this report, next to
  /// `ActivityTrailConfig.reportContext`; values are redacted.
  static Future<ApiStudioSupportReport?> buildSupportReport({
    String? note,
    int maxApiLogs = 50,
    int maxBodyChars = 32 * 1024,
    bool includeBodies = true,
    Duration? since,
    Map<String, Object?>? extra,
  }) async {
    if (!isEnabled || !DiService.isInitialized) return null;
    return DiService.exportService.buildSupportReport(
      note: note,
      maxApiLogs: maxApiLogs,
      maxBodyChars: maxBodyChars,
      includeBodies: includeBodies,
      since: since,
      extra: extra,
    );
  }

  /// Lets the user report a problem from anywhere in your app, without
  /// opening API Studio: asks what went wrong, builds the report (see
  /// [buildSupportReport]) as one PDF, then opens the share sheet or saves
  /// it to the device's Downloads folder, as the user chooses.
  ///
  /// iOS, and Android 10 and older without the storage permission, do not
  /// let apps write to Downloads; there the Download button opens the
  /// share sheet instead.
  ///
  /// ```dart
  /// ListTile(
  ///   title: const Text('Report a problem'),
  ///   onTap: () => ApiStudio.reportProblem(context: context),
  /// )
  /// ```
  ///
  /// [context] can be left out when [navigatorKey] is attached to your
  /// app. The dialog follows your app's theme. To ask for the description
  /// in your own UI, use [shareSupportReport] instead.
  ///
  /// On iPad the share sheet is anchored to [context]'s widget, or to
  /// [sharePositionOrigin] (global coordinates) when given.
  ///
  /// Returns `true` once the share sheet was opened or the PDF was saved;
  /// `false` when the user cancelled, API Studio is disabled, or it failed.
  static Future<bool> reportProblem({
    BuildContext? context,
    int maxApiLogs = 50,
    int maxBodyChars = 32 * 1024,
    bool includeBodies = true,
    Duration? since,
    Map<String, Object?>? extra,
    Rect? sharePositionOrigin,
  }) async {
    if (!_guardUi('reportProblem')) return false;
    final target = context ?? _navigatorKey?.currentState?.overlay?.context;
    if (target == null) {
      debugPrint('[ApiStudio] reportProblem() needs a context, or '
          'ApiStudio.navigatorKey attached to your MaterialApp.');
      return false;
    }
    return await problem_report.reportProblem(
          target,
          DiService.exportService,
          maxApiLogs: maxApiLogs,
          maxBodyChars: maxBodyChars,
          includeBodies: includeBodies,
          since: since,
          extra: extra,
          sharePositionOrigin: sharePositionOrigin,
        ) ??
        false;
  }

  /// Builds a problem report (see [buildSupportReport]) and opens the share
  /// sheet with it as one PDF file, without asking the user anything: pass
  /// their description as [note]. [reportProblem] asks for it.
  ///
  /// On iPad, pass [sharePositionOrigin] (the button's rectangle in
  /// global coordinates) to anchor the share sheet.
  ///
  /// Returns `false` when API Studio is disabled or sharing failed.
  static Future<bool> shareSupportReport({
    String? note,
    int maxApiLogs = 50,
    int maxBodyChars = 32 * 1024,
    bool includeBodies = true,
    Duration? since,
    Map<String, Object?>? extra,
    Rect? sharePositionOrigin,
  }) async {
    if (!isEnabled || !DiService.isInitialized) return false;
    try {
      final service = DiService.exportService;
      final path = await service.writeSupportReport(
        note: note,
        maxApiLogs: maxApiLogs,
        maxBodyChars: maxBodyChars,
        includeBodies: includeBodies,
        since: since,
        extra: extra,
      );
      await service.shareSupportReportFile(path,
          sharePositionOrigin: sharePositionOrigin);
      return true;
    } catch (e) {
      debugPrint('[ApiStudio] shareSupportReport failed: $e');
      return false;
    }
  }

  /// Deletes the stored activity trail (e.g. on sign-out).
  static Future<void> clearActivityTrail() => ActivityTrail.clear();

  static Future<void> flush() async {
    if (!isEnabled) return;
    await Future.wait([
      ApiStudioRemoteLogger.uploadNow(),
      ApiStudioCrashReporter.upload(),
      ApiStudioAnalytics.uploadNow(),
    ]);
  }

  /// Logs an HTTP request/response into API Studio.
  ///
  /// This is the shared pipeline used by every integration
  /// (`ApiStudioDioInterceptor`, `ApiStudioHttpClient`, [ApiStudioClient]):
  /// the log is redacted (see [RedactionConfig]), oversized bodies are
  /// truncated, then it is stored locally, forwarded to notification
  /// providers on failure and — if an API key is configured — queued for
  /// upload to the API Studio cloud.
  ///
  /// Use it directly for clients without a ready-made integration
  /// (Chopper, GraphQL, gRPC-web, …):
  ///
  /// ```dart
  /// ApiStudio.log(
  ///   url: 'https://api.example.com/users',
  ///   method: 'GET',
  ///   statusCode: 200,
  ///   durationMs: 145,
  ///   responseBody: '{"id": 1}',
  /// );
  /// ```
  ///
  /// Bodies may be a `String`, JSON-encodable `Map`/`List`, or raw bytes
  /// (`List<int>`, stored as a size placeholder). Set [cancelled] for
  /// requests aborted by the caller, and [formData]/[isMultipart] for
  /// multipart uploads. [requestSizeBytes]/[responseSizeBytes] override the
  /// sizes computed from the bodies (useful when a body was only partially
  /// captured).
  ///
  /// A no-op when API Studio is disabled. Never throws.
  static Future<void> log({
    required String url,
    required String method,
    int? statusCode,
    int? durationMs,
    Map<String, dynamic> requestHeaders = const {},
    Map<String, dynamic> queryParameters = const {},
    dynamic requestBody,
    Map<String, dynamic> responseHeaders = const {},
    dynamic responseBody,
    String? errorMessage,
    StackTrace? stackTrace,
    DateTime? timestamp,
    Map<String, dynamic>? formData,
    bool isMultipart = false,
    bool cancelled = false,
    int? requestSizeBytes,
    int? responseSizeBytes,
  }) async {
    if (!isEnabled) return;
    try {
      ApiLogEntity build() => LogEntryBuilder.build(
            url: url,
            method: method,
            statusCode: statusCode,
            durationMs: durationMs,
            requestHeaders: requestHeaders,
            queryParameters: queryParameters,
            requestBody: requestBody,
            responseHeaders: responseHeaders,
            responseBody: responseBody,
            formData: formData,
            isMultipart: isMultipart,
            cancelled: cancelled,
            errorMessage: errorMessage,
            stackTrace: stackTrace?.toString(),
            timestamp: timestamp ?? DateTime.now(),
            requestSizeBytes: requestSizeBytes,
            responseSizeBytes: responseSizeBytes,
          );

      // Encoding, redacting and truncating a large body can take tens of
      // milliseconds; do it on a background isolate so capturing never
      // drops frames in the host app.
      if (!kIsWeb &&
          (LogEntryBuilder.isHeavy(requestBody) ||
              LogEntryBuilder.isHeavy(responseBody))) {
        final redactor = ApiStudioRuntime.redactor;
        final maxBytes = ApiStudioRuntime.maxBodyBytes;
        ApiLogEntity? prepared;
        try {
          prepared = await compute(
            (_) => LogPipeline.prepareWith(build(), redactor, maxBytes),
            null,
            debugLabel: 'ApiStudio.log',
          );
        } catch (_) {
          // E.g. a custom redactor that cannot be sent to another isolate:
          // fall back to the synchronous path below.
        }
        if (prepared != null) {
          await LogPipeline.record(prepared, prepared: true);
          return;
        }
      }
      await LogPipeline.record(build());
    } catch (_) {
      // Logging must never throw into the host app.
    }
  }

  /// Test hook: receives every log after redaction and truncation, exactly
  /// as it is stored and uploaded.
  @visibleForTesting
  static set debugLogListener(void Function(ApiLogEntity log)? listener) =>
      LogPipeline.debugListener = listener;
}
