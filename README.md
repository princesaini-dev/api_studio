[![pub package](https://img.shields.io/pub/v/api_studio.svg)](https://pub.dev/packages/api_studio)
[![CI](https://github.com/princesaini-dev/api_studio/actions/workflows/ci.yml/badge.svg)](https://github.com/princesaini-dev/api_studio/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-green.svg)](LICENSE)

<h1 align="center">API Studio</h1>

<p align="center">
  An in-app network inspector for Flutter, with an optional cloud dashboard so QA and developers can look at the same requests.
</p>

## ⏱️ 30-second quick start

```dart
await ApiStudio.initialize();
dio.interceptors.add(ApiStudioDioInterceptor());
// anywhere:
ApiStudio.showNavigation(context);
```

That's it. Every Dio request now appears in the inspector, with secrets redacted. In release builds API Studio is off by default and costs nothing.

### Install

```yaml
dependencies:
  api_studio: ^1.5.1
  api_studio_dio: ^1.0.0    # if you use Dio
  # api_studio_http: ^1.0.0 # if you use package:http
```

```dart
import 'package:api_studio/api_studio.dart';
import 'package:api_studio_dio/api_studio_dio.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await ApiStudio.initialize();
  runApp(const MyApp());
}
```

Using `package:http`? Wrap your client instead:

```dart
final client = ApiStudioHttpClient(inner: http.Client());
```

Using something else (Chopper, GraphQL, gRPC-web, a custom client)? Call [`ApiStudio.log`](#any-other-client-apistudiolog) from wherever you see the response.

> **Why separate packages?** Dart has no optional dependencies. Shipping the Dio interceptor inside `api_studio` would force `dio` on every app. With companion packages, you only pull in the client you actually use.

---

## ✅ Features

| Feature | |
|---|:---:|
| Automatic capture for **Dio** (`api_studio_dio`) and **package:http** (`api_studio_http`) | ✅ |
| Universal `ApiStudio.log(...)` for any other client | ✅ |
| Request/response headers, body, query, status, timing, errors and stack traces | ✅ |
| Multipart, binary, oversized (truncated), cancelled and timed-out requests | ✅ |
| **Redaction** of headers, JSON keys and query params before storage, upload and export | ✅ |
| Search (URL, method or status code), filter by method/status, sort | ✅ |
| **Edit & Run**: modify and replay any captured request | ✅ |
| Copy as **cURL** | ✅ |
| Export as **JSON**, **TXT**, **HAR 1.2** and **Postman Collection v2.1** | ✅ |
| Floating debug button, and opening without a `BuildContext` | ✅ |
| Add-on: Performance Inspector (FPS, jank, frame times, memory, startup) | opt-in |
| Add-on: read-only File Explorer for the app sandbox | opt-in |
| Optional cloud dashboard: [apistudio.cloud](https://apistudio.cloud/?utm_source=pubdev&utm_medium=readme), with crash-safe batched upload and session/device/build/tester context | ✅ |
| Connectivity and failed-API streams, Slack/callback alerts on failures | ✅ |
| **Problem reports** without a cloud account: the user's comment, screens, taps, internet, API calls and crashes in one PDF, sent or downloaded from any screen of your app | opt-in |
| Release-safe: no-op by default outside debug builds | ✅ |

<p align="center">
  <img src="assets/ss1.png" width="30%">
  <img src="assets/ss2.png" width="30%">
  <img src="assets/ss7.png" width="30%">
</p>
<p align="center"><sub>API Inspector list · Request detail · Performance Inspector</sub></p>

### Opening API Studio

```dart
ApiStudio.showNavigation(context);           // Logs (+ enabled add-on tabs)
ApiStudio.show(context);                     // Logs only
ApiStudio.showPerformanceInspector(context);
ApiStudio.showFileExplorer(context);

// Without a BuildContext:
MaterialApp(navigatorKey: ApiStudio.navigatorKey, ...);
ApiStudio.open();

// Draggable floating button (e.g. from initState, after the first frame):
WidgetsBinding.instance.addPostFrameCallback(
  (_) => ApiStudio.showFloatingButton(context),
);
```

Want shake-to-open? API Studio deliberately doesn't depend on a sensors plugin. Wire your favorite shake detector to `ApiStudio.open()`.

### Inspector, Edit & Run, cURL

<p align="center">
  <img src="assets/ss3.png" width="30%">
  <img src="assets/ss4.png" width="30%">
  <img src="assets/ss5.png" width="30%">
</p>

- Every captured request can be copied as a POSIX-safe cURL command.
- **Edit & Run** lets you change the method, URL, headers, query or body and send the request again, including requests captured from Dio and http. Values that were redacted before storage are flagged, so you can re-enter them first. Multipart files and truncated bodies are flagged too.

### 📤 Export logs

From the inspector's share menu: **JSON**, **TXT**, **HAR** (open in Chrome DevTools, Charles, Proxyman, Insomnia…) or **Postman collection**. Exports always re-apply your redaction rules, and are built on a background isolate so large exports don't freeze the app.

### 🆘 Problem reports from your users (no API key)

Let a user who hit a bug send you what happened: the screens they visited, what they tapped, every API call, when the internet was missing and any crash, in order. Everything stays on the device until they share it, and no API key or cloud account is needed.

```dart
await ApiStudio.initialize(
  enabled: true,                                  // also in release builds
  activityTrail: ActivityTrailConfig(             // record screens, taps, crashes
    reportContext: () async => {                  // your own details (optional)
      'last_sync': await syncStore.lastSyncTime(),
      'pending_orders': await db.pendingOrderCount(),
    },
  ),
  audience: ApiStudioAudience.endUser,            // read-only screens for users
  appVersion: '2.3.0', appBuild: '45',            // shown in every report
);

MaterialApp(navigatorObservers: [ApiStudioNavigatorObserver()]); // screens

// A "Report a problem" button in your Settings screen. Asks what went
// wrong, then shares or downloads one PDF. No API Studio screen:
ListTile(
  title: const Text('Report a problem'),
  onTap: () => ApiStudio.reportProblem(context: context),
);
// Your own form instead? ApiStudio.shareSupportReport(note: userDescription)
// Let them look first?   ApiStudio.showNavigation(context) → "Send report"
```

The report is **one PDF**, `api_studio_report_<time>.pdf`, to send or save. It holds, each thing once:

- what the user said, the key findings and a summary;
- your own app details, then user, app and device;
- launches, per-screen numbers and the timeline, step by step;
- every crash with its stack trace, and the API calls with request and response.

In the dialog the user picks **Send** (share sheet) or **Download** (the device's Downloads folder). iOS, and Android 10 and older without the storage permission, do not let apps write there, so Download opens the share sheet instead; on iOS choose "Save to Files".

The PDF has bookmarks, and timeline entries link to their crash or API call. A body or header block identical to an earlier one links to that one instead of being printed again. Hindi and other scripts (and emoji) are printed as the device shows them; as pictures, so that text cannot be searched or copied.

A report carries the **newest 50 API calls**, each with its request (headers, query, body) and response (headers, body), redacted. That is also the most it will carry: a larger `maxApiLogs` is lowered to 50. Older calls still appear in the timeline and key findings (method, URL, status, error), without bodies.

What the trail records:

| Event | How |
|---|---|
| Screens | `ApiStudioNavigatorObserver`, for routes with a `RouteSettings.name` |
| Taps | Automatic, no widget changes: buttons, list tiles, text fields, chips, switches, `InkWell`/`GestureDetector`. Labelled by `Semantics(identifier:)`, a `ValueKey<String>`, the tooltip, the field's label or the visible text. Never what the user typed. |
| API calls | Every captured request (method, URL without query string, status, duration, error) |
| Crashes | Uncaught Flutter and Dart errors, and `ApiStudio.captureException`, with stack traces. No `apiKey` or `enableCrashReporting` needed. |
| App lifecycle | Started, paused, resumed |
| Internet | When it was missing and when it came back, and whether it worked when an API call got no response (your server's problem, not the user's network). Failed calls in the report are marked when the device was offline. |
| Your notes | `ApiStudio.addBreadcrumb('Order 42 saved offline', category: 'sync')` |

Every report starts with **key findings**, so support sees the problem before reading the timeline:

```
• Crash: StateError: Bad state: cart is empty on OrderRoute at 2026-12-07 10:40:04.010
• App stopped while in use at 2026-12-06 18:02:11.400 on SyncRoute (launch 9f8e7d6c): no crash was caught, so likely a native crash, ANR, out-of-memory kill or force stop.
• POST https://api.example.com/orders → 500 failed ×3, last at 2026-12-07 10:40:03.802: Internal Server Error
• GET https://api.example.com/outlets → 200 returned no data, last at 2026-12-07 10:39:12.120
```

The internet is not watched all the time, to save battery. It is checked when an API call gets no response and, while offline with the app open, every 10–60 seconds until it is back; whether the device has any network at all is also read when the app starts or returns and while it is used. So times are when it was noticed, and an outage nobody ran into can be missed. A check opens and closes a connection to your API's host, `cloudflare.com` and `8.8.8.8` without sending data. Turn it off with `ActivityTrailConfig(trackConnectivity: false)`. Not available on the web.

Device and app details cover connection type (Wi-Fi or mobile data), OS and version, locale, time zone, screen size, text scale, dark mode, accessibility settings, CPU count, release/profile/debug build, app version, build and flavor. Launches show whether each one went to the background normally or stopped while in use.

The trail is kept across launches (2,000 entries or 7 days by default), so a crash that closed the app is still in the next report. Pass `since:` to send only recent activity, e.g. `reportProblem(context: context, since: const Duration(hours: 24))`. Tune it with `ActivityTrailConfig(maxEntries:, maxAge:, trackTaps:, recordTapText:, trackAppLifecycle:, trackConnectivity:)`. Set `recordTapText: false` if your list items show personal data. Crash messages, crash `extra`, breadcrumb data and `reportContext` values are redacted with your `RedactionConfig` keys when the report is built. To upload the report through your own backend instead, use `ApiStudio.buildSupportReport()`, which returns the `pdf` bytes, and the same report as `json`, `text` and `html`.

`ApiStudioAudience.endUser` makes the screens safe to put in front of users: logs are read-only, **Send report** replaces the export menu, and Edit & Run, cURL, deleting logs, the File Explorer and the dashboard link are hidden. In developer builds the same report is under the export menu as **Share problem report**.

> ⚠️ With `enabled: true` in a release build, every user's device keeps the redacted API calls (bodies included) and the trail. Add your own sensitive keys to `RedactionConfig`, lower `maxStoredLogs` / `maxBodyBytes`, or pass `includeBodies: false` to `reportProblem` / `shareSupportReport`.

### 🧩 Add-ons

API Logs are the core of API Studio. Performance and Files are add-ons with their own tab, enabled only when you ask for them:

```dart
await ApiStudio.initialize(features: {
  ApiStudioFeature.performance,
  ApiStudioFeature.fileExplorer,
});
```

With no add-ons, the API Studio screen is just the logs, without a bottom bar.

### ⚡ Performance Inspector

Opt-in, on-device performance monitoring: current/average/min/max FPS, frame time, janky frames and jank rate, UI and raster thread time, memory (where available), startup phases, per-screen tracking, a timeline and an overall health score. Histories are bounded, so memory can't grow without limit.

```dart
await ApiStudio.initialize(enablePerformanceMonitoring: true); // adds the tab too
// or toggle at runtime:
ApiStudio.startPerformanceMonitoring();
ApiStudio.stopPerformanceMonitoring();
```

### 📁 File Explorer

A read-only browser for your app's sandbox: breadcrumbs, open with the OS handler, and download/share.

> ⚠️ **Do not ship the File Explorer to end users.** It can list and share private files (databases, caches, persisted tokens). It only works while API Studio is enabled, which defaults to debug builds only.

<p align="center"><img src="assets/ss6.png" width="30%"></p>

---

## 🤔 Why API Studio?

- **Proxy tools** (Charles, Proxyman, mitmproxy) need proxy and certificate setup on every device, and struggle with certificate pinning.
- **Flutter DevTools' network tab** needs a debugger attached to the app.
- **Other in-app inspectors** show traffic on the device only.

API Studio gives you an **in-app inspector** that works on any build you choose to enable, plus an optional **shared cloud dashboard**. A QA engineer reproduces a bug, and the developer sees the exact (redacted) requests on [apistudio.cloud](https://apistudio.cloud/?utm_source=pubdev&utm_medium=readme) without needing the device or a screen recording.

---

## ☁️ Cloud dashboard (optional)

Pass an API key from [apistudio.cloud](https://apistudio.cloud/?utm_source=pubdev&utm_medium=readme) to forward captured logs to your team's dashboard:

```dart
await ApiStudio.initialize(
  apiKey: 'YOUR_API_KEY',
  appVersion: '2.3.0', appBuild: '45', appFlavor: 'qa', // shown in the portal
);
ApiStudio.setUser(id: 'tester-7', name: 'Priya'); // after sign-in; setUser() to clear
await ApiStudio.flush(); // optional: push pending logs immediately
```

- Off unless you pass an `apiKey`.
- Uploads only already-redacted logs. Fire-and-forget: it never blocks, delays or throws into your app.
- **Nothing is lost on a crash or kill:** pending logs are queued on disk and sent on the next launch.
- Logs are sent in gzip-compressed batches (immediately on errors, otherwise debounced), with exponential backoff when offline and auto-flush when the app is backgrounded.
- Each log carries a per-launch `ApiStudio.sessionId`, device/OS, your app version/build and the tester you set, so the portal can filter by session, build or tester.
- Requests to the API Studio backend itself are never captured.
- Optional aggregated performance telemetry (`enablePerformanceMonitoring: true`), uploaded at most once per interval.

### 📊 App analytics

With an API key, the portal's **Analytics** page shows active users, sessions, screens and your own events. Nothing else to set up:

```dart
MaterialApp(navigatorObservers: [ApiStudioNavigatorObserver()]); // screen views from named routes
ApiStudio.trackScreen('Checkout');                               // tabs, sheets, unnamed routes
ApiStudio.trackEvent('purchase', parameters: {'plan': 'pro', 'amount': 499});
```

- `session_start` on launch, and again when the app comes back after 30 minutes or more in the background.
- `screen_view` for every screen change; a repeat of the screen already on top is ignored.
- Users are counted by a random id kept on the device: never a name, email or device identifier. Do not put personal data in event parameters.
- Event names are cut at 100 characters; parameters keep 25 keys, with numbers, booleans and strings (cut at 500 characters).
- Events are queued on disk and sent in batches every 30 s, and when the app goes to the background.
- Turn it off with `ApiStudio.initialize(enableAnalytics: false)`. Like everything else, it follows `enabled` (debug builds by default).

The Android, iOS and JavaScript SDKs send the same events, so the portal counts every app the same way.

### 💥 Crash reporting (optional)

```dart
await ApiStudio.initialize(
  apiKey: 'YOUR_API_KEY',
  enableCrashReporting: true,
);

MaterialApp(navigatorObservers: [ApiStudioNavigatorObserver()]); // screens in breadcrumbs

try {
  await checkout();
} catch (e, st) {
  ApiStudio.captureException(e, stackTrace: st, tags: {'screen': 'checkout'});
}
```

- Uncaught Flutter and Dart errors show up on the portal's **Issues** page, grouped by stack trace, with the API calls and screens that came before them.
- Your existing `FlutterError.onError` / `PlatformDispatcher.onError` handlers keep working.
- Set up **Alerts** in the portal to get Slack, Discord or webhook messages for new crashes, regressions, crash spikes or API failure spikes.

---

## 🔒 Privacy and data

**What is collected:** for each captured request, the URL, method, request/response headers, query parameters, bodies (multipart files are described, never stored; binary bodies become a size placeholder), status code, duration, error message and stack trace.

When cloud upload is on (`apiKey`), each uploaded log also carries a random per-launch session id, the OS name/version and locale, the SDK version, and — only if you provide them — your app version/build/flavor and the tester set with `ApiStudio.setUser`.

App analytics (also `apiKey`, on unless `enableAnalytics: false`) sends session starts, screen names and your `trackEvent` events, with a random id that stays the same for the install, a session id, the platform and OS version, the SDK version and your app version/build. Event parameters and screen names are sent as you pass them, **without redaction**, so keep personal data and secrets out of them.

**Where it goes:**

| Destination | When |
|---|---|
| Local storage on the device (`hive_ce`, unencrypted, `<app documents>/api_studio`; bodies in a separate box read only when a log is opened) | Whenever API Studio is enabled |
| Upload queue on the device (same folder) holding redacted logs not yet accepted by the cloud, at most 1,000 | Only if you pass `apiKey` |
| Analytics queue on the device (same folder): events not yet accepted by the cloud, at most 1,000, and the random install id | Only if you pass `apiKey`, unless `enableAnalytics: false` |
| Activity trail on the device (same folder): screen names, tap labels, API call summaries, crash stack traces, at most 2,000 entries / 7 days by default | Only if you pass `activityTrail` |
| Wherever the user shares a problem report | Only when they tap **Send** in the report dialog (or you call `shareSupportReport`) |
| [apistudio.cloud](https://apistudio.cloud/?utm_source=pubdev&utm_medium=readme) | Only if you pass `apiKey` |
| Slack / your callback | Only if you configure `notificationConfig`, and only for failed requests. The Slack webhook URL is compiled into your app, so use it only in internal builds |

**What is redacted** before local storage, before upload, and in cURL and every export:

- **Headers** (case-insensitive): `Authorization`, `Cookie`, `Set-Cookie`, `X-API-Key`, `Proxy-Authorization`.
- **JSON body keys, form fields and query parameters**, matched recursively and case-insensitively, ignoring `_`/`-`: `password`, `token`, `access_token`, `refresh_token`, `secret`, `api_key`, `authorization`, `card_number`, `cvv`.
- Values become `***REDACTED***`. Add your own keys or a custom hook:

```dart
await ApiStudio.initialize(
  redaction: RedactionConfig(
    redactHeaders: ['X-Session-Id'],
    redactBodyKeys: ['ssn', 'pin'],
    redactor: (log) => log.copyWith(
      url: log.url.replaceAll(RegExp(r'/users/\d+'), '/users/:id'),
    ),
  ),
);
```

Redaction is key-based. Secrets inside free-form text, URL path segments or error messages are not detected; use the `redactor` hook for those.

**How long it is kept:** 500 logs or 7 days by default, whichever comes first, with bodies capped at 1 MB each and ~50 MB in total.

**How to disable:**

- Remote logging: omit `apiKey`.
- Everything: `ApiStudio.initialize(enabled: false)`. This is already the default in release builds. When disabled there is no storage, no timers, no frame callbacks, no network and no UI, and the interceptors pass requests straight through.

See [SECURITY.md](SECURITY.md) for the full threat model.

---

## ⚙️ Advanced configuration

```dart
await ApiStudio.initialize(
  enabled: kDebugMode,              // master switch (default). Use `true` for QA builds.
  apiKey: null,                     // apistudio.cloud key; null = no upload
  redaction: const RedactionConfig(),
  maxStoredLogs: 500,
  logRetention: const Duration(days: 7),
  maxBodyBytes: 1024 * 1024,
  navigatorKey: myNavigatorKey,     // for ApiStudio.open() / floating button
  theme: const ApiInspectorThemeData(),
  features: {},                     // add-ons: ApiStudioFeature.performance / .fileExplorer
  appVersion: '2.3.0',              // reported to the cloud dashboard
  appBuild: '45',
  appFlavor: 'qa',
  enablePerformanceMonitoring: false,
  enableConnectivityStream: false,
  enableFailedApiStream: false,
  notificationConfig: NotificationConfig(
    slackWebhook: 'https://hooks.slack.com/…',
    onApiFailed: (log) => debugPrint('API failed: ${log.url}'),
  ),
  // Optional built-in client (see below):
  enableApiClient: true,
  baseUrl: 'https://api.example.com',
);
```

Calling `initialize` again is safe: the latest values apply.

### Any other client: `ApiStudio.log`

```dart
await ApiStudio.log(
  url: 'https://api.example.com/users',
  method: 'GET',
  statusCode: 200,
  durationMs: 145,
  requestHeaders: {'Accept': 'application/json'},
  responseBody: response.body,   // String, Map/List, or List<int> bytes
);
```

It goes through the same pipeline as the interceptors (redaction → truncation → storage → upload). It's a no-op when disabled and never throws.

### Built-in `ApiStudioClient` (optional, useful for manual testing)

If you just want a quick client that is already wired into the inspector, without adding Dio or http, API Studio includes one. It supports retries, caching, cookies, multipart uploads, downloads and duplicate-request strategies.

```dart
await ApiStudio.initialize(baseUrl: 'https://api.example.com'); // enableApiClient defaults to true
final res = await ApiStudioClient.instance.get<Map<String, dynamic>>('/posts/1');
```

Pass `enableApiClient: false` if you don't use it; nothing client-related is then created. If you rely on `ApiStudioClient` for real traffic, it keeps working when API Studio is disabled; its requests just aren't logged.

### Connectivity and failed-API streams

```dart
await ApiStudio.initialize(enableConnectivityStream: true, enableFailedApiStream: true);
ApiStudio.internetConnectivityStream.listen((online) { /* … */ });
ApiStudio.failedApiCountStream.listen((count) { /* update a badge */ });
final online = await ApiStudio.isInternetConnected(); // always available
```

### Name clashes

`package:api_studio` exports the built-in client's types, including `CancelToken`, `ProgressCallback` and `TimeoutException`. If a file also imports Dio or `dart:async`'s `TimeoutException`, hide the ones you don't need:

```dart
import 'package:api_studio/api_studio.dart' hide CancelToken, ProgressCallback, TimeoutException;
```

---

## ⬆️ Upgrading to 1.5

No code changes are needed. If you use problem reports:

- `shareSupportReport()` now shares one PDF instead of `.html`, `.txt` and `.json` files. If something on your side reads the shared `.json`, build it with `buildSupportReport()` and send `report.json` yourself.
- Replace your own "describe the problem" dialog with `ApiStudio.reportProblem(context: context)`, if you like.
- With `activityTrail` on, the internet is now checked when an API call gets no response. Pass `ActivityTrailConfig(trackConnectivity: false)` if you don't want that.

## ⬆️ Migrating to 1.2

- Performance and Files tabs are now **add-ons**: pass `features: {ApiStudioFeature.performance, ApiStudioFeature.fileExplorer}` to keep them. (`enablePerformanceMonitoring: true` still adds the Performance tab.)
- Stored logs are migrated automatically on first launch (bodies move to a separate on-disk box). No code changes are needed otherwise.
- Using the cloud dashboard? Optionally pass `appVersion` / `appBuild` / `appFlavor` and call `ApiStudio.setUser(...)` so the portal can filter by build and tester.

## ⬆️ Migrating from 1.0.x to 1.1

- **Release builds are now off by default.** If you used API Studio in release/QA builds, pass `enabled: true`.
- **Replace manual `ApiStudio.log` calls in Dio interceptors** with `ApiStudioDioInterceptor` from `api_studio_dio`.
- `ApiStudio.init(...)` is deprecated: use `ApiStudio.initialize(...)`.
- Existing logs are migrated automatically (`hive` → `hive_ce`) and re-redacted on first launch. Unreadable data is cleared instead of crashing.
- The default `maxStoredLogs` is now 500 (was 10,000).

See the [CHANGELOG](CHANGELOG.md) for details.

## 📄 License

MIT
