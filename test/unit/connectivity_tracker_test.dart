import 'package:api_studio/api_studio.dart';
import 'package:api_studio/src/core/runtime/api_studio_runtime.dart';
import 'package:api_studio/src/trail/activity_trail.dart';
import 'package:api_studio/src/trail/connectivity_tracker.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  bool? reachable;
  String? connection;
  late List<List<(String, int)>> checks;

  ApiLogEntity call({int? status, LogStatus? outcome}) => ApiLogEntity(
        id: 'x',
        url: 'https://api.example.com/orders?token=1',
        method: HttpMethod.get,
        requestHeaders: const {},
        queryParams: const {},
        timestamp: DateTime.now(),
        durationMs: 10,
        statusCode: status,
        responseHeaders: const {},
        status:
            outcome ?? (status == null ? LogStatus.error : LogStatus.success),
      );

  List<Map<String, Object?>> network() => [
        for (final e in ActivityTrail.entries())
          if (e['category'] == 'network') e,
      ];

  /// Runs [body] with the trail on and fake time.
  void run(void Function(FakeAsync time) body,
          {ActivityTrailConfig config =
              const ActivityTrailConfig(trackTaps: false)}) =>
      fakeAsync((time) {
        ActivityTrail.configure(config);
        body(time);
        ActivityTrail.debugReset();
      });

  setUp(() {
    ApiStudioRuntime.enabled = true;
    reachable = true;
    connection = 'Wi-Fi';
    checks = [];
    ConnectivityTracker.reach = (targets) async {
      checks.add(targets);
      return reachable;
    };
    ConnectivityTracker.readConnection = () async => connection;
  });

  tearDown(() {
    ActivityTrail.debugReset();
    ApiStudioRuntime.enabled = false;
  });

  test('successful calls → nothing checked or noted', () {
    run((time) {
      ConnectivityTracker.onApiCall(call(status: 200));
      time.elapse(const Duration(minutes: 10));

      expect(checks, isEmpty);
      expect(network(), isEmpty);
    });
  });

  test('no response and no internet → noted once, then when it is back', () {
    run((time) {
      reachable = false;
      ConnectivityTracker.onApiCall(call());
      ConnectivityTracker.onApiCall(call());
      time.elapse(const Duration(seconds: 25));
      expect(network().map((e) => e['message']),
          ['No internet, although connected to Wi-Fi']);

      reachable = true;
      time.elapse(const Duration(minutes: 1));

      expect(network(), hasLength(2));
      expect(network().last['message'], startsWith('Internet back (Wi-Fi)'));
      expect((network().last['data']! as Map)['online'], isTrue);
      expect(checks.first, contains(('api.example.com', 443)));

      final done = checks.length;
      time.elapse(const Duration(hours: 1));
      expect(checks, hasLength(done), reason: 'no checks once back online');
    });
  });

  test('no response but internet works → says so, at most once a minute', () {
    run((time) {
      ConnectivityTracker.onApiCall(call());
      time.flushMicrotasks();
      ConnectivityTracker.onApiCall(call());
      time.flushMicrotasks();

      expect(network().single['message'],
          'Internet was working (Wi-Fi) when the call to api.example.com got no response');
    });
  });

  test('cached response while offline → still offline', () {
    run((time) {
      reachable = false;
      ConnectivityTracker.onApiCall(call());
      time.flushMicrotasks();
      ConnectivityTracker.onApiCall(call(status: 200));
      time.flushMicrotasks();

      expect(network(), hasLength(1));
    });
  });

  test('user active with no network at all → noted without any traffic', () {
    run((time) {
      connection = 'none';
      ActivityTrail.record(category: 'tap', message: 'Tapped "Sync"');
      time.flushMicrotasks();

      expect(network().single['message'],
          'No internet: the device had no network');
      expect(checks, isEmpty);
    });
  });

  test('cancelled call, result unknown → nothing noted', () {
    run((time) {
      ConnectivityTracker.onApiCall(call(outcome: LogStatus.cancelled));
      time.flushMicrotasks();
      expect(checks, isEmpty);

      reachable = null;
      ConnectivityTracker.onApiCall(call());
      time.flushMicrotasks();
      expect(network(), isEmpty);
    });
  });

  test('trackConnectivity: false, or disabled → never checks', () {
    run((time) {
      ConnectivityTracker.onApiCall(call());
      time.flushMicrotasks();
    },
        config: const ActivityTrailConfig(
            trackTaps: false, trackConnectivity: false));
    ApiStudioRuntime.enabled = false;
    run((time) {
      ConnectivityTracker.onApiCall(call());
      time.flushMicrotasks();
    });

    expect(checks, isEmpty);
  });

  test('turned off while offline → checks stop', () {
    run((time) {
      reachable = false;
      ConnectivityTracker.onApiCall(call());
      time.flushMicrotasks();
      ActivityTrail.configure(null);
      final done = checks.length;
      time.elapse(const Duration(minutes: 10));

      expect(checks, hasLength(done));
    });
  });
}
