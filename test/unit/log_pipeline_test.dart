import 'dart:convert';
import 'dart:io';

import 'package:api_studio/api_studio.dart';
import 'package:api_studio/src/api_client/core/api_studio_remote_logger.dart';
import 'package:api_studio/src/api_client/core/simple_http_client.dart';
import 'package:api_studio/src/core/pipeline/log_pipeline.dart';
import 'package:api_studio/src/services/di_service.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_helpers/fake_path_provider.dart';
import '../test_helpers/fake_simple_http_client.dart';

class _ThrowingClient extends SimpleHttpClient {
  @override
  Future<SimpleHttpResponse> post(
    Uri url, {
    required Map<String, String> headers,
    required String body,
    Duration? timeout,
    bool gzip = false,
  }) =>
      Future.error(const SocketException('offline'));

  @override
  void close() {}
}

/// Backend without `/logs/batch` (404), accepting single logs.
class _LegacyBackendClient extends SimpleHttpClient {
  int singleUploads = 0;

  @override
  Future<SimpleHttpResponse> post(Uri url,
      {required Map<String, String> headers,
      required String body,
      Duration? timeout,
      bool gzip = false}) async {
    if (url.path.endsWith('/batch')) {
      return const SimpleHttpResponse(statusCode: 404, body: '');
    }
    singleUploads++;
    return const SimpleHttpResponse(statusCode: 202, body: '{}');
  }

  @override
  void close() {}
}

const _r = RedactionConfig.placeholder;

const _marker = LogPipeline.truncationMarker;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late RecordingSimpleHttpClient network;

  setUpAll(() async {
    tempDir = installFakePathProvider();
    network = RecordingSimpleHttpClient();
    ApiStudioRemoteLogger.debugOverride(client: network);
    await ApiStudio.initialize(
      enabled: true,
      apiKey: 'test-key',
      maxBodyBytes: 64,
      redaction: const RedactionConfig(redactHeaders: ['X-Custom-Secret']),
    );
  });

  tearDownAll(() {
    ApiStudioRemoteLogger.debugReset();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('redacts before local storage AND before remote upload', () async {
    await ApiStudio.log(
      url: 'https://api.example.com/login?token=t-1',
      method: 'POST',
      statusCode: 401,
      requestHeaders: {
        'Authorization': 'Bearer live-secret',
        'X-Custom-Secret': 'c',
      },
      requestBody: {'email': 'a@b.c', 'password': 'pw'},
      responseHeaders: {'set-cookie': 'sid=1'},
      responseBody: '{"refresh_token":"rt"}',
    );

    final stored = (await DiService.repository
            .getLogs(const GetLogsParams(searchQuery: 'login')))
        .single;
    expect(stored.url, 'https://api.example.com/login?token=$_r');
    expect(stored.requestHeaders['Authorization'], _r);
    expect(stored.requestHeaders['X-Custom-Secret'], _r);
    expect(stored.requestBody, '{"email":"a@b.c","password":"$_r"}');
    expect(stored.responseHeaders['set-cookie'], _r);
    expect(stored.responseBody, '{"refresh_token":"$_r"}');

    await ApiStudio.flush();
    final uploaded = network.requests.single;
    expect(uploaded.headers['Authorization'], 'Bearer test-key');
    expect(uploaded.url.path, '/api/v1/logs/batch');
    expect(uploaded.gzip, isTrue);
    final payload = network.uploadedLogs.single;
    expect(payload['url'], 'https://api.example.com/login?token=$_r');
    expect(payload['request']['headers']['Authorization'], _r);
    expect(payload['request']['body'], {'email': 'a@b.c', 'password': _r});
    expect(payload['response']['headers']['set-cookie'], _r);
    expect(payload['response']['body'], {'refresh_token': _r});
    expect(payload.toString(), isNot(contains('live-secret')));
    expect(payload.toString(), isNot(contains('pw')));
  });

  test('truncates oversized bodies after redaction and flags them', () async {
    final big = '{"password":"pw","data":"${'x' * 200}"}';
    await ApiStudio.log(
      url: 'https://api.example.com/big',
      method: 'POST',
      statusCode: 200,
      requestBody: big,
    );

    final stored = (await DiService.repository
            .getLogs(const GetLogsParams(searchQuery: '/big')))
        .single;
    expect(stored.isTruncated, isTrue);
    expect(stored.requestSizeBytes, big.length);
    expect(stored.requestBody, startsWith('{"password":"$_r"'));
    expect(stored.requestBody, contains(LogPipeline.truncationMarker));
  });

  test('truncate() respects UTF-8 byte limits', () {
    final res = LogPipeline.truncate('é' * 100, 51);
    expect(res.truncated, isTrue);
    // 51 bytes would split an 'é'; the cut lands on the character boundary.
    expect(res.value, startsWith('${'é' * 25}\n'));
    expect(res.value, contains('kept 50 of 200 bytes'));
    expect(res.value, isNot(contains('\uFFFD')));
    expect(LogPipeline.truncate('short', 64).truncated, isFalse);
    expect(LogPipeline.truncate(null, 64).value, isNull);
  });

  test('truncate() byte counts match utf8.encode', () {
    for (final body in [
      'a' * 300,
      '😀' * 40 + 'x' * 10,
      'é€😀a' * 20,
      'lone \uD800 surrogate ' * 10,
    ]) {
      final bytes = utf8.encode(body).length;
      final res = LogPipeline.truncate(body, 37);
      expect(res.truncated, isTrue, reason: body);
      expect(res.value, contains('of $bytes bytes]'), reason: body);
      final kept = res.value!.split('\n$_marker').first;
      expect(utf8.encode(kept).length, lessThanOrEqualTo(37), reason: body);
      expect(body.startsWith(kept), isTrue, reason: body);
      // Exactly at the limit is not truncated.
      expect(LogPipeline.truncate(body, bytes).truncated, isFalse);
    }
  });

  test('binary bodies become a placeholder', () async {
    await ApiStudio.log(
      url: 'https://api.example.com/bin',
      method: 'GET',
      statusCode: 200,
      responseBody: List<int>.filled(5000, 1),
    );
    final stored = (await DiService.repository
            .getLogs(const GetLogsParams(searchQuery: '/bin')))
        .single;
    expect(stored.responseBody, '[binary data: 5000 bytes]');
    expect(stored.responseSizeBytes, 5000);
    expect(stored.isTruncated, isFalse);
  });

  test('cancelled requests get the cancelled status', () async {
    await ApiStudio.log(
      url: 'https://api.example.com/cancelled',
      method: 'GET',
      cancelled: true,
      errorMessage: 'Request cancelled',
    );
    final stored = (await DiService.repository
            .getLogs(const GetLogsParams(searchQuery: '/cancelled')))
        .single;
    expect(stored.status, LogStatus.cancelled);
  });

  test('large bodies are prepared off the UI isolate, still redacted',
      () async {
    final big = {
      'password': 'pw-heavy',
      'items': [
        for (var i = 0; i < 3000; i++) {'i': i},
      ],
    };
    await ApiStudio.log(
      url: 'https://api.example.com/heavy',
      method: 'POST',
      statusCode: 200,
      requestHeaders: {'Authorization': 'Bearer heavy-secret'},
      requestBody: big,
    );
    final stored = (await DiService.repository
            .getLogs(const GetLogsParams(searchQuery: 'heavy')))
        .single;
    expect(stored.requestHeaders['Authorization'], _r);
    expect(stored.requestBody, isNot(contains('pw-heavy')));
    expect(stored.isTruncated, isTrue);
  });

  test('network failures upload with integer status/duration and real time',
      () async {
    await ApiStudio.flush();
    network.requests.clear();
    final at = DateTime.utc(2026, 1, 2, 3, 4, 5);
    await ApiStudio.log(
      url: 'https://api.example.com/offline',
      method: 'GET',
      errorMessage: 'SocketException: offline',
      timestamp: at,
    );
    await ApiStudio.flush();
    final payload = network.uploadedLogs.single;
    expect(payload['status_code'], 0);
    expect(payload['duration_ms'], 0);
    expect(payload['error'], 'SocketException: offline');
    expect(payload['timestamp'], at.toIso8601String());
    expect(payload['status'], 'error');
    expect(payload['session_id'], ApiStudio.sessionId);
    expect(payload['sdk'],
        {'name': 'api_studio', 'version': AppConstants.sdkVersion});
    expect((payload['device'] as Map)['os'], isNotEmpty);
  });

  test('batches many logs into one gzip request with app + user context',
      () async {
    await ApiStudio.flush();
    network.requests.clear();
    ApiStudio.setUser(id: 'tester-7');
    for (var i = 0; i < 12; i++) {
      await ApiStudio.log(
          url: 'https://api.example.com/items/$i',
          method: 'GET',
          statusCode: 200,
          queryParameters: {'page': '$i'});
    }
    await ApiStudio.flush();
    // Batched: far fewer requests than logs (an early batch may start once
    // 10 are pending; the rest go with flush()).
    expect(network.requests.length, lessThan(6));
    expect(network.requests.every((r) => r.gzip), isTrue);
    final logs = network.uploadedLogs;
    expect(logs, hasLength(12));
    expect(logs.first['user'], {'id': 'tester-7'});
    expect(logs.first['query_params'], {'page': '0'});
    ApiStudio.setUser();
  });

  test('falls back to single-log uploads on an older backend', () async {
    final legacy = _LegacyBackendClient();
    ApiStudioRemoteLogger.debugOverride(client: legacy);
    for (var i = 0; i < 3; i++) {
      await ApiStudio.log(
          url: 'https://api.example.com/legacy/$i',
          method: 'GET',
          statusCode: 200);
    }
    await ApiStudio.flush();
    expect(ApiStudioRemoteLogger.pendingPayloadCount, 0);
    expect(legacy.singleUploads, 3);
    ApiStudioRemoteLogger.debugOverride(client: network);
  });

  test('401/429 from the backend keeps the queue for a later retry', () async {
    final rejecting = RecordingSimpleHttpClient(statusCode: 401);
    ApiStudioRemoteLogger.debugOverride(client: rejecting);
    await ApiStudio.log(
        url: 'https://api.example.com/a', method: 'GET', statusCode: 500);
    await ApiStudio.log(
        url: 'https://api.example.com/b', method: 'GET', statusCode: 500);
    await ApiStudio.flush();
    expect(ApiStudioRemoteLogger.pendingPayloadCount, 2);

    network.requests.clear();
    ApiStudioRemoteLogger.debugOverride(client: network);
    await ApiStudio.flush();
    expect(ApiStudioRemoteLogger.pendingPayloadCount, 0);
    expect(network.uploadedLogs, hasLength(2));
  });

  test('remote upload failures never throw into the host app', () async {
    ApiStudioRemoteLogger.debugOverride(client: _ThrowingClient());
    await expectLater(
      ApiStudio.log(
        url: 'https://api.example.com/err',
        method: 'GET',
        statusCode: 500,
      ),
      completes,
    );
    await expectLater(ApiStudio.flush(), completes);
    ApiStudioRemoteLogger.debugOverride(client: network);
  });
}
