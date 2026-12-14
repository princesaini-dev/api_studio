import 'dart:async';

import 'package:api_studio/src/trail/connectivity_tracker.dart';

/// Runs before every test file: no test may use the real network.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  ConnectivityTracker.reach = (_) async => null;
  ConnectivityTracker.readConnection = () async => null;
  await testMain();
}
