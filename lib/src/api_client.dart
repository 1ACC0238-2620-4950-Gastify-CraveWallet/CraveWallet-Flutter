import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/app_localizations.dart';
import '../l10n/app_localizations_en.dart';
import '../l10n/app_localizations_es.dart';

class ApiException implements Exception {
  const ApiException(this.status, this.message);
  final int status;
  final String message;
  @override
  String toString() => message;
}

/// Keeps the session credentials out of shared_preferences.
///
/// Android stores them with EncryptedSharedPreferences (keys in the Android
/// Keystore), iOS in the Keychain, and the web build encrypts them with
/// WebCrypto before writing them to local storage.
class SessionStore {
  SessionStore([FlutterSecureStorage? storage])
      : _storage = storage ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(encryptedSharedPreferences: true),
              iOptions: IOSOptions(
                accessibility: KeychainAccessibility.first_unlock_this_device,
              ),
            );

  final FlutterSecureStorage _storage;

  Future<String?> read(String key) => _storage.read(key: key);
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);
  Future<void> delete(String key) => _storage.delete(key: key);
}

class ApiClient {
  ApiClient({http.Client? client, SessionStore? sessionStore})
      : _client = client ?? http.Client(),
        _sessionStore = sessionStore ?? SessionStore();

  /// Session values. Builds before TB2 kept them in shared_preferences.
  static const sessionKeys = ['access_token', 'refresh_token', 'session_email'];

  static const defaultBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'https://cravewallet-api-av2.onrender.com',
  );

  final http.Client _client;
  final SessionStore _sessionStore;
  final Map<String, String> _session = {};
  late SharedPreferences _prefs;
  Future<void>? _refreshing;

  SharedPreferences get prefs => _prefs;
  String get languageCode => _prefs.getString('app_locale') ?? 'en';
  AppLocalizations get l10n =>
      languageCode == 'es' ? AppLocalizationsEs() : AppLocalizationsEn();

  String get baseUrl => defaultBaseUrl.replaceFirst(RegExp(r'/+$'), '');
  String? get accessToken => _session['access_token'];
  String? get refreshToken => _session['refresh_token'];
  String get email => _session['session_email'] ?? '';
  bool get hasSession => accessToken != null;

  Future<void> initialize() async {
    _prefs = await SharedPreferences.getInstance();
    _session.clear();
    for (final key in sessionKeys) {
      final legacy = _prefs.getString(key);
      if (legacy != null) {
        // Move a session saved by an earlier build and remove the plain copy.
        await _sessionStore.write(key, legacy);
        await _prefs.remove(key);
      }
      final value = await _sessionStore.read(key);
      if (value != null) _session[key] = value;
    }
  }

  Future<Map<String, dynamic>> authenticate(
    String email,
    String password, {
    required bool register,
  }) async {
    final body = await _raw(
      'POST',
      register ? '/api/v1/auth/register' : '/api/v1/auth/login',
      body: {'email': email.trim(), 'password': password},
    );
    await _saveSession(body);
    return Map<String, dynamic>.from(body['user'] as Map);
  }

  Future<Map<String, dynamic>> request(
    String method,
    String path, {
    Map<String, dynamic>? body,
  }) async {
    final token = accessToken;
    if (token == null) throw ApiException(401, l10n.errSignInRequired);
    try {
      return await _raw(method, path, body: body, token: token);
    } on ApiException catch (error) {
      if (error.status != 401) rethrow;
      await _refreshOnce(token);
      final retryToken = accessToken;
      if (retryToken == null) throw ApiException(401, l10n.errSessionExpired);
      try {
        return await _raw(method, path, body: body, token: retryToken);
      } on ApiException catch (retry) {
        if (retry.status == 401 && accessToken == retryToken) {
          await clearSession();
        }
        rethrow;
      }
    }
  }

  Future<void> logout() async {
    try {
      await request('POST', '/api/v1/auth/logout');
    } finally {
      await clearSession();
    }
  }

  Future<void> _refreshOnce(String expiredToken) async {
    if (accessToken != expiredToken) return;
    final pendingRefresh = _refreshing;
    if (pendingRefresh != null) return pendingRefresh;

    final attempt = _refreshSession(expiredToken);
    _refreshing = attempt;
    try {
      await attempt;
    } finally {
      _refreshing = null;
    }
  }

  Future<void> _refreshSession(String expiredToken) async {
    try {
      final refresh = refreshToken;
      if (refresh == null) throw ApiException(401, l10n.errSessionExpired);
      final body = await _raw(
        'POST',
        '/api/v1/auth/refresh',
        body: {'refreshToken': refresh},
      );
      if (accessToken == expiredToken) await _saveSession(body);
    } on ApiException catch (error) {
      if (error.status == 401 && accessToken == expiredToken) {
        await clearSession();
      }
      rethrow;
    }
  }

  Future<void> _saveSession(Map<String, dynamic> body) async {
    final user = Map<String, dynamic>.from(body['user'] as Map);
    final values = {
      'access_token': '${body['accessToken']}',
      'refresh_token': '${body['refreshToken']}',
      'session_email': '${user['email']}',
    };
    for (final entry in values.entries) {
      await _sessionStore.write(entry.key, entry.value);
    }
    _session.addAll(values);
  }

  /// Signing out, or a refresh the server rejects, removes every session value.
  Future<void> clearSession() async {
    _session.clear();
    for (final key in sessionKeys) {
      await _sessionStore.delete(key);
      await _prefs.remove(key);
    }
  }

  Future<Map<String, dynamic>> _raw(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    final headers = <String, String>{'Accept': 'application/json'};
    if (body != null) headers['Content-Type'] = 'application/json; charset=utf-8';
    if (token != null) headers['Authorization'] = 'Bearer $token';
    final request = http.Request(method, Uri.parse('$baseUrl$path'))
      ..headers.addAll(headers);
    if (body != null) request.body = jsonEncode(body);
    final http.Response response;
    try {
      response = await _client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(const Duration(seconds: 180));
    } on TimeoutException {
      throw ApiException(504, l10n.errBackendUnavailable);
    } on http.ClientException {
      throw ApiException(503, l10n.errBackendUnavailable);
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      Object? decoded;
      try {
        decoded = jsonDecode(response.body);
      } on FormatException {
        decoded = null;
      }
      final detail = decoded is Map ? decoded['detail'] : null;
      final message = detail is String && detail.isNotEmpty
          ? detail
          : switch (response.statusCode) {
              401 => l10n.errInvalidCredentials,
              404 => l10n.errRecordNotFound,
              503 when path.startsWith('/api/v1/premium/') =>
                l10n.errPremiumUnavailable,
              503 when path == '/api/v1/exchange-rate' =>
                l10n.errExchangeRateUnavailable,
              502 || 503 || 504 => l10n.errBackendUnavailable,
              _ => l10n.errOperationFailed(response.statusCode),
            };
      throw ApiException(response.statusCode, message);
    }
    if (response.headers['content-type']?.startsWith('text/html') == true) {
      throw ApiException(503, l10n.errBackendUnavailable);
    }
    final decoded = response.body.trim().isEmpty
        ? <String, dynamic>{}
        : jsonDecode(response.body);
    return decoded is Map<String, dynamic>
        ? decoded
        : <String, dynamic>{'items': decoded};
  }
}
