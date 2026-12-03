import 'dart:async';

import 'package:http/http.dart' as http;

/// Gives every request to FinPilot a deadline. Without one, a connection that is down but not refused (airplane mode,
/// a dead mobile signal) leaves a request waiting for a minute or more, and the screen spins the whole time. With it, the
/// request fails with a [TimeoutException], which the data layer already shows as "Cannot reach FinPilot" with a retry.
///
/// Safe for writes: every money-moving call carries an operation id, so a retry after a timeout whose request did reach
/// the server returns the first result instead of posting twice.
class TimeoutHttpClient extends http.BaseClient {
  TimeoutHttpClient({http.Client? inner, this.timeout = defaultTimeout})
    : _inner = inner ?? http.Client();

  static const defaultTimeout = Duration(seconds: 15);

  final http.Client _inner;
  final Duration timeout;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => _inner
      .send(request)
      .timeout(
        timeout,
        onTimeout: () => throw TimeoutException(
          'No answer from the server within ${timeout.inSeconds} seconds.',
          timeout,
        ),
      );

  @override
  void close() => _inner.close();
}
