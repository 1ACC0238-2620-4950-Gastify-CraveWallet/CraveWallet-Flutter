import 'package:cravewallet/src/api_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('sign-in uses the configured backend and reports HTTP 503', () async {
    SharedPreferences.setMockInitialValues({
      'app_locale': 'es',
      'api_url': 'https://old-api.example.com',
    });
    final client = ApiClient(client: MockClient((request) async {
      expect(request.url.origin, Uri.parse(ApiClient.defaultBaseUrl).origin);
      expect(request.url.path, '/api/v1/auth/login');
      return http.Response('Service unavailable', 503);
    }));
    await client.initialize();

    await expectLater(
      client.authenticate('tb2@example.com', 'test-password', register: false),
      throwsA(isA<ApiException>()
          .having((error) => error.status, 'status', 503)
          .having((error) => error.message, 'message',
              client.l10n.errBackendUnavailable)),
    );
    expect(client.hasSession, isFalse);
  });

  test('an HTML startup page is reported as backend unavailability', () async {
    SharedPreferences.setMockInitialValues({});
    final client = ApiClient(client: MockClient((_) async {
      return http.Response(
        '<html>Application loading</html>',
        200,
        headers: {'content-type': 'text/html; charset=utf-8'},
      );
    }));
    await client.initialize();

    await expectLater(
      client.authenticate('tb2@example.com', 'test-password', register: false),
      throwsA(isA<ApiException>().having(
        (error) => error.message,
        'message',
        client.l10n.errBackendUnavailable,
      )),
    );
  });

  test('a temporary refresh failure preserves the session for retry', () async {
    SharedPreferences.setMockInitialValues({
      'access_token': 'expired',
      'refresh_token': 'valid-refresh',
      'session_email': 'tb2@example.com',
    });
    var refreshAttempts = 0;
    final client = ApiClient(client: MockClient((request) async {
      if (request.url.path == '/api/v1/auth/refresh') {
        refreshAttempts++;
        if (refreshAttempts == 1) return http.Response('Unavailable', 503);
        return http.Response(
          '{"accessToken":"new-token","refreshToken":"new-refresh",'
          '"user":{"email":"tb2@example.com"}}',
          200,
        );
      }
      return request.headers['Authorization'] == 'Bearer new-token'
          ? http.Response('{}', 200)
          : http.Response('{}', 401);
    }));
    await client.initialize();

    await expectLater(
      client.request('GET', '/api/v1/users/me'),
      throwsA(isA<ApiException>().having((error) => error.status, 'status', 503)),
    );
    expect(client.accessToken, 'expired');
    expect(client.refreshToken, 'valid-refresh');

    await client.request('GET', '/api/v1/users/me');
    expect(client.accessToken, 'new-token');
    expect(client.refreshToken, 'new-refresh');
    expect(refreshAttempts, 2);
  });

  test('a rejected refresh clears the expired session', () async {
    SharedPreferences.setMockInitialValues({
      'access_token': 'expired',
      'refresh_token': 'revoked',
      'session_email': 'tb2@example.com',
    });
    final client = ApiClient(
      client: MockClient((_) async => http.Response('{}', 401)),
    );
    await client.initialize();

    await expectLater(
      client.request('GET', '/api/v1/users/me'),
      throwsA(isA<ApiException>().having((error) => error.status, 'status', 401)),
    );
    expect(client.hasSession, isFalse);
    expect(client.refreshToken, isNull);
  });
}
