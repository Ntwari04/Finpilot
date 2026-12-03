import 'dart:async';

import 'package:finpilot/core/errors/data_failure.dart';
import 'package:finpilot/core/network/timeout_http_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('a request that never answers fails with a timeout', () async {
    final client = TimeoutHttpClient(
      inner: MockClient((_) => Completer<http.Response>().future),
      timeout: const Duration(milliseconds: 50),
    );
    await expectLater(
      client.get(Uri.parse('http://example.test/rpc/x')),
      throwsA(isA<TimeoutException>()),
    );
  });

  test('the timeout is shown to people as "cannot reach FinPilot"', () async {
    final client = TimeoutHttpClient(
      inner: MockClient((_) => Completer<http.Response>().future),
      timeout: const Duration(milliseconds: 50),
    );
    try {
      await client.post(Uri.parse('http://example.test/rpc/x'), body: '{}');
      fail('should have timed out');
    } catch (e) {
      final failure = mapDataError(e);
      expect(failure.code, DataFailureCode.network);
      expect(failure.message, contains('Cannot reach FinPilot'));
    }
  });

  test('a normal answer passes through untouched', () async {
    final client = TimeoutHttpClient(
      inner: MockClient((_) async => http.Response('{"ok":true}', 200)),
      timeout: const Duration(milliseconds: 50),
    );
    final response = await client.get(Uri.parse('http://example.test/x'));
    expect(response.statusCode, 200);
    expect(response.body, '{"ok":true}');
  });

  test('a slow but answering server is allowed up to the deadline', () async {
    final client = TimeoutHttpClient(
      inner: MockClient((_) async {
        await Future<void>.delayed(const Duration(milliseconds: 30));
        return http.Response('late', 200);
      }),
      timeout: const Duration(milliseconds: 500),
    );
    expect((await client.get(Uri.parse('http://example.test/x'))).body, 'late');
  });

  test('the default deadline is 15 seconds', () {
    expect(TimeoutHttpClient.defaultTimeout, const Duration(seconds: 15));
    expect(TimeoutHttpClient().timeout, const Duration(seconds: 15));
  });
}
