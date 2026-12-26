# Changelog

## 1.5.1

### ✨ Added
- **App analytics for the portal's Analytics page.** With an API key, the SDK sends `session_start` (on launch, and after 30 minutes or more in the background), a `screen_view` for every screen `ApiStudioNavigatorObserver` sees, and your own events from the new `ApiStudio.trackEvent(name, parameters: ...)`. `ApiStudio.trackScreen(name)` covers tabs, sheets and unnamed routes. Users are counted by a random id kept on the device. Events are queued on disk and sent in batches every 30 s and when the app goes to the background. Turn it off with `initialize(enableAnalytics: false)`.

### ⚠️ When you upgrade
- **Analytics is on by default wherever API Studio is enabled with an `apiKey`**, including with `uploadLogs: false`. If your app should not send it, pass `enableAnalytics: false`. Review your app's privacy policy and store data-safety answers if you keep it on in production.

### 🔄 Changed
- Links to the cloud dashboard carry fixed `utm_*` tags, so the portal can count visits from the SDK and the README. No app, user or device data is added.

## 1.5.0

### ✨ Added
- **`ApiStudio.reportProblem(context: context)`** lets a user report a problem from any button in your app (e.g. in Settings) without opening API Studio: it asks what went wrong, shows progress while the report is built, then opens the share sheet (**Send**) or saves the PDF to the Downloads folder (**Download**; opens the share sheet where apps cannot write there, e.g. iOS). `context` is optional when `ApiStudio.navigatorKey` is attached.
- **Internet in problem reports.** The timeline shows when the internet was missing and when it came back, API calls that failed meanwhile are marked, and a call that got no response while the internet worked is noted as such, so support can tell the user's network from a server problem. The key findings sum it up, and the device details show Wi-Fi or mobile data. Checked only when it matters, not all the time; a check opens a connection to your API's host, `cloudflare.com` and `8.8.8.8` without sending data. On with the activity trail; turn it off with `ActivityTrailConfig(trackConnectivity: false)`.
- `ApiStudioSupportReport.pdf`: the report as PDF bytes, for your own upload.

### 🔄 Changed
- **A problem report is now shared as one PDF** instead of `.html`, `.txt` and `.json` files. It holds everything the three files did, including the user's comment, without repeating it: timeline entries link to their crash or API call, and a body or header block identical to an earlier one links to that one. No message text is added next to the file. `buildSupportReport()` still returns `html`, `text` and `json`.
- Flutter's Material and Cupertino libraries, deprecated in Flutter 3.47, are now imported in one place. Flutter 3.27 and up is still supported.

### 🐛 Fixed
- **Taps missing from the activity trail** on screens opened with a sliding page transition (the default on iOS, and on Android in recent Flutter versions) and for controls inside a `Transform`.

## 1.4.1

### ✨ Added: problem reports from your users, no API key needed
- **Activity trail.** `ApiStudio.initialize(activityTrail: const ActivityTrailConfig())` keeps an on-device timeline of screens (`ApiStudioNavigatorObserver`), taps, API calls, app pause/resume and crashes, across launches: 2,000 entries or 7 days by default. Nothing leaves the device until the user shares a report. `ApiStudio.clearActivityTrail()` deletes it (e.g. on sign-out); `ApiStudio.isActivityTrailEnabled` tells whether it is on.
- **Automatic tap tracking**, with no widget changes: buttons, list tiles, text fields, chips, switches, `InkWell` / `GestureDetector`, labelled by `Semantics(identifier:)`, `ValueKey<String>`, tooltip, field label or visible text (`recordTapText: false` to skip visible text). Typed text is never recorded.
- **Crashes without the cloud.** With the trail on, uncaught Flutter/Dart errors and `captureException` are recorded locally even without `apiKey` or `enableCrashReporting`.
- **`ApiStudio.shareSupportReport(note:)`** opens the share sheet with three files:
  - `.html`: one self-contained page (no scripts, no external files), readable on a phone, printable to PDF;
  - `.txt`: the same report as plain text;
  - `.json`: every detail, machine-readable.
  `ApiStudio.buildSupportReport()` returns them (`html`, `text`, `json`, `findings`) for your own upload.
- **What a report holds:**
  - **Key findings** first: crashes, failed API calls grouped by endpoint, successful calls that returned no data (`[]`, `{}`, empty), and launches that stopped while in use without a caught crash (native crash, ANR, out-of-memory kill or force stop) or right after a crash.
  - **App, build and device:** app version/build/flavor, release/profile/debug, OS and version, locale(s), time zone, screen size, pixel ratio, text scale, dark mode, accessibility settings, CPU count.
  - **Your own details** from `ActivityTrailConfig(reportContext: () async => {...})` or `extra:` (e.g. last sync time, pending offline records). Any value type works; values are redacted.
  - **Launches:** start/end, version, crashes and failed calls, last screen, and how each launch ended.
  - **Screens:** visits, time on screen (background time excluded), taps, API calls (failed) and crashes per screen.
  - **Timeline** of every recorded event, and every crash with its stack trace.
  - The **newest 50 API calls**, each with its request and response (headers, query, bodies), redacted. 50 is also the maximum: a larger `maxApiLogs` is lowered to 50.
- `since:` limits a report to recent activity, e.g. `Duration(hours: 24)`; `sharePositionOrigin:` anchors the share sheet on iPad.
- **`initialize(audience: ApiStudioAudience.endUser)`** for screens your users can open (e.g. "Report a problem" in Settings): read-only logs and a **Send report** button; Edit & Run, cURL, deleting logs, the File Explorer and the dashboard link are hidden. Developers get **Share problem report** at the top of the export menu.

### 🔒 Privacy
- Reports re-apply your `RedactionConfig` to API calls, crash messages and `extra`, breadcrumb data and your own details. Every value on the HTML page is escaped, so a response body cannot inject markup.
- A second `initialize()` without `activityTrail` now warns that the trail is off for the rest of the launch.

## 1.4.0

### ⚡ Improved
- Log uploads are batched by time: pending logs go together every 10 s, or at once when 50 are waiting. A failed call shortens the wait to 2 s. A 50-call sync now costs 1 extra request instead of up to 50.
- Body truncation counts UTF-8 bytes in place instead of encoding the whole body first, so a large response is no longer copied just to be measured. The cut now always lands on a character boundary (no trailing `�`), and the marker states the bytes actually kept.
- Pending logs are sent right away when the app goes to the background or closes, and when a crash is captured, so the API calls that led to a crash arrive with it. If the process dies first, they are on disk and go on the next launch.

### 🐛 Fixed
- `initialize()` now warns when a later call (for example without `apiKey`) turns off cloud log upload or crash reporting for the rest of the launch. The example app no longer does this on its Proxy, SSL and Duplicate screens.

## 1.3.2

### 🐛 Fixed
- Web: `ApiStudioClient` sent a header twice when it was set both in `defaultHeaders` and on the request (including the client's own `Content-Type`), because `XMLHttpRequest` appends repeated headers. `Content-Type: application/json, application/json` made servers such as FastAPI reject JSON bodies. Each header is now sent once, with the per-request value winning.

## 1.3.1

### ✨ Added
- `initialize(uploadLogs: false)` uses the API key only for crash reports and performance telemetry, without uploading API logs. Useful for production apps whose request bodies belong to your users.

## 1.3.0

### ✨ Added
- **Crash reporting** (opt-in): `ApiStudio.initialize(enableCrashReporting: true)` reports uncaught Flutter and Dart errors to the portal's new **Issues** page, where they are grouped by stack trace with event and affected-user counts. Your existing `FlutterError.onError` / `PlatformDispatcher.onError` handlers are still called. Requires an `apiKey`.
- Each crash carries **breadcrumbs**: the API calls (method, URL without query string, status, duration) and, with `ApiStudioNavigatorObserver`, the screens that led up to it.
- `ApiStudio.captureException(error, stackTrace: ..., tags: ..., extra: ..., fingerprint: ...)` for errors you catch yourself, and `ApiStudio.addBreadcrumb(...)` for your own notes.
- Crash reports are queued on disk and sent on the next launch if the app dies first. The same error is sent at most 3 times per launch.
- Pair it with **alert rules** in the portal (new issue, regression, crash spike, API failure spike → Slack, Discord or a webhook).

## 1.2.0

### ⚠️ Behavior changes
- **Performance and Files are now opt-in add-ons.** API Logs are the core; the other tabs only appear with `ApiStudio.initialize(features: {ApiStudioFeature.performance, ApiStudioFeature.fileExplorer})`. `enablePerformanceMonitoring: true` still adds the Performance tab. With no add-ons the API Studio screen has no bottom bar. `showPerformanceInspector`/`showFileExplorer` keep working when called directly.

### ✨ Added
- Cloud logs carry a per-launch `ApiStudio.sessionId`, device/OS info, app version/build/flavor (`initialize(appVersion:, appBuild:, appFlavor:)`), the tester (`ApiStudio.setUser(...)`), query parameters, request/response sizes, the truncated flag and the SDK version.

### 🐛 Fixed
- **Failed requests never reached the cloud dashboard.** Network failures, timeouts and cancellations have no status code; the backend rejected them and the SDK silently discarded them. They are now uploaded.
- Uploaded logs used the upload time instead of the request time.
- A revoked key or rate limit (401/403/429) discarded every pending log; the queue is now kept and retried with backoff.
- `failedApiCount` only counted errors among the newest 20 logs.
- `flush()` returned early while another upload was in flight.

### ⚡ Performance
- Pending cloud uploads are persisted on disk (survive crashes and kills) and sent in gzip batches of up to 50 instead of one request per log.
- Request/response bodies are stored in a separate lazy box and only read when a log is opened or exported, so they no longer sit in your app's memory.
- Large bodies (> 32 K characters or big JSON trees) are encoded, redacted and truncated on a background isolate.
- Opening a large body in the inspector formats it off the UI thread and shows a 64 KB preview with "Show all".
- JSON/TXT/HAR/Postman exports are redacted and encoded on a background isolate (your custom redaction still applies).
- New logs arriving while you're scrolled down no longer collapse the list back to the first page.
- The File Explorer stats files and counts folder contents concurrently; an unreadable folder no longer fails the whole listing.
- Add-on tabs are built only when first opened; log lookups by id are O(1); list refreshes are coalesced; performance snapshots aren't built when nothing listens.
- Search also matches HTTP method and exact status code.

### 🔧 Changed
- `ApiStudio.sessionId`, `ApiStudio.setUser(...)`, `ApiStudio.features` and `ApiStudioFeature` are new public API. `GetLogsParams` gained `includeBodies` (default `true`).
- Storage schema 3: existing logs are migrated in place on first launch.
- `SlackProvider` documents that its webhook URL ships inside your app.
- CI: analysis of the companion packages runs only in their own jobs, and info-level lints are non-fatal (newer Flutter flags every `package:flutter/material.dart` import as deprecated in favour of `package:material_ui`, which can't be adopted while Flutter 3.27 is supported).

## 1.1.0

### ⚠️ Behavior changes — please read
- **API Studio is now disabled in release builds by default.** `ApiStudio.initialize()` has a new `enabled` master switch that defaults to `kDebugMode`. When it is off, every API is a no-op: no local storage, no timers, no frame callbacks, no network calls, no UI. To keep using API Studio in QA/profile/release builds, pass `enabled: true`.
- **Sensitive data is now redacted before it is stored locally**, not just before upload, and also in cURL and every export. Values are replaced with `***REDACTED***`. Because headers like `Authorization` are now stored redacted, *Edit & Run* shows a warning and you must re-enter those values before replaying.
- **Remote upload** now replaces sensitive headers with `***REDACTED***` instead of dropping them, and also redacts JSON body keys and query parameters.
- **Retention:** the default `maxStoredLogs` dropped from 10,000 to **500**. Logs older than **7 days** (`logRetention`) are pruned automatically, and total stored body size is capped at ~50 MB.
- **Body limit:** the per-body limit went from 64 K characters to **1 MB** (`maxBodyBytes`). Truncated bodies are flagged and end with an explicit marker.
- The minimum SDK is now **Dart 3.6 / Flutter 3.27**. These were already required in practice by `url_launcher ^6.3.2`; the old constraints were inaccurate.
- `show`, `showNavigation`, `showFileExplorer` and `showPerformanceInspector` are no-ops until `initialize()` has completed successfully. Previously they could open screens that crashed on uninitialized storage.

### ✨ Added
- **First-class Dio and http support** via two optional companion packages, so `dio`/`http` are never forced on users who don't need them:
  - [`api_studio_dio`](https://pub.dev/packages/api_studio_dio): `dio.interceptors.add(ApiStudioDioInterceptor());`
  - [`api_studio_http`](https://pub.dev/packages/api_studio_http): `ApiStudioHttpClient(inner: http.Client())`
  - Both capture URL, method, headers, query, body (incl. multipart descriptors), status, response headers/body, duration, error and stack trace. They handle cancelled requests, timeouts, and binary or oversized bodies, and use the same pipeline as `ApiStudio.log`.
- `RedactionConfig` (`redactHeaders`, `redactBodyKeys`, `includeDefaults`, `redactor` hook) via `ApiStudio.initialize(redaction: ...)`. Body keys are matched recursively and case-insensitively, ignoring `_`/`-`.
- `ApiStudio.initialize(enabled:, logRetention:, maxBodyBytes:, redaction:, navigatorKey:)`.
- `ApiStudio.isEnabled`, `ApiStudio.redaction`, `ApiStudio.maxBodyBytes`.
- `ApiStudio.log(...)` gained `formData`, `isMultipart`, `cancelled`, `requestSizeBytes`, `responseSizeBytes`.
- `ApiStudio.navigatorKey` and `ApiStudio.open()`, to open API Studio without a `BuildContext`.
- `ApiStudio.showFloatingButton([context])` / `hideFloatingButton()`: a draggable debug button.
- **HAR 1.2** and **Postman Collection v2.1** exports, alongside JSON and TXT.
- `ApiLogEntity.isTruncated`.
- `SECURITY.md`, and a README "Privacy and data" section.

### 🔧 Changed
- **Storage moved from the unmaintained `hive`/`hive_flutter` 2.x to `hive_ce`**. The on-disk format is compatible, and existing logs are migrated automatically: logs from ≤ 1.0.7 are re-redacted in place on first launch. Unreadable or corrupt boxes are cleared instead of crashing the app. API Studio no longer calls the global `Hive.init`, so a host app's own Hive home directory is left alone.
- Every capture path (`ApiStudio.log`, interceptors, `ApiStudioClient`, Edit & Run) now goes through one pipeline: redact → truncate → store → notify → upload.
- `ApiStudioClient` is now documented as an *optional* client for manual testing. Interceptors are the recommended path.
- *Edit & Run* now works for requests captured by any integration. It preserves repeated query keys, flattens multi-value headers, and drops stale `Content-Length`/`Host` headers. It also warns when the captured request had redacted values, multipart files or a truncated body.
- Export file names changed from `api_inspector_logs.*` to `api_studio_logs.*`.
- Stricter static analysis (`strict-casts`, `strict-inference`, `strict-raw-types`, and more), with internal widgets now fully typed.
- Removed the `hive_generator` and `build_runner` dev dependencies. The Hive adapter is now hand-written and tolerant of missing or mistyped fields.

### 🗑️ Deprecated
- `ApiStudio.init(...)`: use `ApiStudio.initialize(...)`. It still works and now delegates to `initialize`. Will be removed in 2.0.0.
- `ApiStudio.initClient(...)` (deprecated since 1.0.6): use `ApiStudio.initialize(baseUrl: ...)`.

### 🐛 Fixed
- Log eviction removed the entry with the lexicographically-first UUID key, not the oldest log. Eviction is now by timestamp.
- Install snippet in the README referenced `^1.0.6`.
- Broken emoji in the README "Export Logs" heading.
- The package description claimed built-in Dio interception that didn't exist.
- Tests no longer make real network calls to the API Studio backend.