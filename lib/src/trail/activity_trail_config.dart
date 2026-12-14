import 'dart:async';

/// Settings for the activity trail: the on-device record of screens,
/// taps, API calls, app lifecycle changes and crashes that goes into a
/// support report (`ApiStudio.shareSupportReport`).
///
/// Turn it on with `ApiStudio.initialize(activityTrail: const
/// ActivityTrailConfig())`. It needs no API key: everything stays on the
/// device until the user shares a report.
class ActivityTrailConfig {
  /// Entries kept on disk, across launches. Oldest are dropped first.
  ///
  /// Taps fill the trail fastest: an app used all day records a few
  /// hundred to a few thousand entries, so lower [maxAge] or raise this to
  /// match how far back your reports should reach.
  final int maxEntries;

  /// Entries older than this are dropped when the app starts.
  final Duration maxAge;

  /// Records taps on buttons, list tiles, text fields and other controls,
  /// with the control's label and the screen it was on.
  final bool trackTaps;

  /// Whether a tapped control's visible text (e.g. a button's "Pay now",
  /// a list item's title) is used as its label. Turn it off if list items
  /// show personal data; taps are then labelled only by
  /// `Semantics(identifier:)`, a `ValueKey<String>`, a tooltip or the
  /// widget type.
  final bool recordTapText;

  /// Records the app going to the background and coming back. Also lets a
  /// report tell a launch that stopped while in use (native crash, ANR,
  /// out-of-memory kill) from one closed from the background.
  final bool trackAppLifecycle;

  /// Notes when the internet was missing and when it came back, and
  /// whether it was working when an API call got no response.
  ///
  /// The network is not watched all the time, to save battery. It is
  /// checked when an API call gets no response and, while offline with the
  /// app open, every 10 to 60 seconds until it is back. A check opens and
  /// closes a connection to your API's host, `cloudflare.com` and
  /// `8.8.8.8`, without sending any data. An outage that no API call ran
  /// into is noticed only if the device had no network at all.
  final bool trackConnectivity;

  /// Your app's own details, added to every support report under
  /// "APP DETAILS" (`custom` in the JSON), e.g. the signed-in account,
  /// last sync time, pending offline records, feature flags or local
  /// database counts: whatever your team needs to investigate a "no data"
  /// or sync problem. Called when the report is built; it may be async,
  /// gets 3 seconds, and a failure is noted in the report instead of
  /// stopping it. Values are redacted with your `RedactionConfig` keys.
  ///
  /// ```dart
  /// reportContext: () async => {
  ///   'account_id': session.accountId,
  ///   'last_sync': await syncStore.lastSyncTime(),
  ///   'pending_orders': await db.pendingOrderCount(),
  /// },
  /// ```
  final FutureOr<Map<String, Object?>> Function()? reportContext;

  const ActivityTrailConfig({
    this.maxEntries = 2000,
    this.maxAge = const Duration(days: 7),
    this.trackTaps = true,
    this.recordTapText = true,
    this.trackAppLifecycle = true,
    this.trackConnectivity = true,
    this.reportContext,
  });
}
