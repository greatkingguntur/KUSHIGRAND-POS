import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Authenticated Supabase session returned by the cloud onboarding API.
/// Persist refreshToken only in platform secure storage; never log either token.
class CloudOwnerSession {
  const CloudOwnerSession({
    required this.accessToken,
    required this.refreshToken,
    required this.userId,
    required this.email,
    required this.expiresAt,
  });

  final String accessToken;
  final String refreshToken;
  final String userId;
  final String email;
  final DateTime? expiresAt;

  factory CloudOwnerSession.fromJson(Map<String, dynamic> json) {
    final user = json['user'];
    final access = json['access_token'];
    final refresh = json['refresh_token'];
    if (user is! Map<String, dynamic> ||
        access is! String || access.isEmpty ||
        refresh is! String || refresh.isEmpty ||
        user['id'] is! String || user['email'] is! String) {
      throw const FormatException('Supabase did not return a complete authenticated session.');
    }
    final expiresIn = json['expires_in'];
    return CloudOwnerSession(
      accessToken: access,
      refreshToken: refresh,
      userId: user['id'] as String,
      email: user['email'] as String,
      expiresAt: expiresIn is num
          ? DateTime.now().toUtc().add(Duration(seconds: expiresIn.toInt()))
          : null,
    );
  }
}

class CloudRestaurant {
  const CloudRestaurant({
    required this.id,
    required this.name,
    required this.status,
  });

  final String id;
  final String name;
  final String status;

  factory CloudRestaurant.fromJson(Map<String, dynamic> json) {
    if (json['id'] is! String || json['name'] is! String ||
        json['status'] is! String) {
      throw const FormatException('Cloud restaurant record is incomplete.');
    }
    return CloudRestaurant(
      id: json['id'] as String,
      name: json['name'] as String,
      status: json['status'] as String,
    );
  }
}

/// Owner sign-in and restaurant bootstrap. This class deliberately does not
/// persist credentials: the app shell owns secure-storage and session lifecycle.
class CloudOwnerOnboardingService {
  CloudOwnerOnboardingService({
    required Uri supabaseUrl,
    required String publishableKey,
    HttpClient? httpClient,
  }) : _baseUri = _validateUrl(supabaseUrl),
       _publishableKey = _required(publishableKey, 'publishableKey'),
       _httpClient = httpClient ?? HttpClient();

  final Uri _baseUri;
  final String _publishableKey;
  final HttpClient _httpClient;
  bool _closed = false;

  static Uri _validateUrl(Uri value) {
    if (value.scheme != 'https' || !value.hasAuthority || value.host.isEmpty ||
        value.userInfo.isNotEmpty || value.hasQuery || value.hasFragment ||
        (value.path.isNotEmpty && value.path != '/')) {
      throw ArgumentError.value(value, 'supabaseUrl',
          'A valid HTTPS Supabase project URL is required.');
    }
    return value.replace(path: '');
  }

  static String _required(String value, String field) {
    final clean = value.trim();
    if (clean.isEmpty || clean.length > 4096) {
      throw ArgumentError.value(value, field, 'A valid value is required.');
    }
    return clean;
  }

  Uri _uri(String path, [String? query]) =>
      _baseUri.replace(path: path, query: query);

  Future<dynamic> _request(
    String method,
    Uri uri, {
    String? accessToken,
    Map<String, Object?>? body,
  }) async {
    if (_closed) throw StateError('Cloud onboarding client is closed.');
    final request = await _httpClient.openUrl(method, uri)
        .timeout(const Duration(seconds: 15));
    request.headers
      ..set(HttpHeaders.acceptHeader, 'application/json')
      ..set('apikey', _publishableKey);
    if (body != null) {
      request.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
      request.write(jsonEncode(body));
    }
    if (accessToken != null) {
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $accessToken');
    }
    final response = await request.close().timeout(const Duration(seconds: 30));
    final text = await response.transform(utf8.decoder).join()
        .timeout(const Duration(seconds: 15));
    dynamic decoded;
    if (text.isNotEmpty) {
      try {
        decoded = jsonDecode(text);
      } on FormatException {
        throw HttpException('Cloud service returned an invalid response (HTTP ${response.statusCode}).', uri: uri);
      }
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final map = decoded is Map<String, dynamic> ? decoded : const <String, dynamic>{};
      final code = map['error_description'] ?? map['msg'] ?? map['message'] ?? map['error'];
      throw HttpException(
        code is String && code.isNotEmpty
            ? 'Cloud request failed: ${code.substring(0, code.length > 180 ? 180 : code.length)}'
            : 'Cloud request failed (HTTP ${response.statusCode}).',
        uri: uri,
      );
    }
    return decoded;
  }

  /// Creates an email/password account. Email-confirmation projects may return
  /// a user without a session; the owner must verify email and then sign in.
  Future<CloudOwnerSession?> signUp({
    required String email,
    required String password,
  }) async {
    final cleanEmail = _required(email, 'email').toLowerCase();
    if (!RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(cleanEmail)) {
      throw ArgumentError.value(email, 'email', 'Enter a valid email address.');
    }
    if (password.length < 10 || password.length > 128) {
      throw ArgumentError.value(password, 'password', 'Password must be 10 to 128 characters.');
    }
    final result = await _request('POST', _uri('/auth/v1/signup'),
        body: {'email': cleanEmail, 'password': password});
    if (result is! Map<String, dynamic>) {
      throw const FormatException('Unexpected sign-up response.');
    }
    if (result['access_token'] == null) return null;
    return CloudOwnerSession.fromJson(result);
  }

  Future<CloudOwnerSession> signIn({
    required String email,
    required String password,
  }) async {
    final cleanEmail = _required(email, 'email').toLowerCase();
    if (!RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(cleanEmail) ||
        password.isEmpty || password.length > 128) {
      throw ArgumentError('Enter a valid email address and password.');
    }
    final result = await _request(
      'POST',
      _uri('/auth/v1/token', 'grant_type=password'),
      body: {'email': cleanEmail, 'password': password},
    );
    if (result is! Map<String, dynamic>) {
      throw const FormatException('Unexpected sign-in response.');
    }
    return CloudOwnerSession.fromJson(result);
  }

  Future<CloudOwnerSession> refreshSession(String refreshToken) async {
    final token = _required(refreshToken, 'refreshToken');
    final result = await _request(
      'POST',
      _uri('/auth/v1/token', 'grant_type=refresh_token'),
      body: {'refresh_token': token},
    );
    if (result is! Map<String, dynamic>) {
      throw const FormatException('Unexpected refresh response.');
    }
    return CloudOwnerSession.fromJson(result);
  }

  /// Creates the restaurant and initial owner membership atomically via RPC.
  Future<String> createRestaurant({
    required CloudOwnerSession session,
    required String restaurantName,
    String timezone = 'Asia/Kolkata',
    String currencyCode = 'INR',
  }) async {
    final name = _required(restaurantName, 'restaurantName');
    if (name.length < 2 || name.length > 120 ||
        !RegExp(r'^[A-Z]{3}$').hasMatch(currencyCode) ||
        timezone.trim().isEmpty || timezone.length > 80) {
      throw ArgumentError('Enter a valid restaurant name, timezone and ISO currency code.');
    }
    final result = await _request(
      'POST',
      _uri('/rest/v1/rpc/create_restaurant'),
      accessToken: session.accessToken,
      body: {
        'p_name': name,
        'p_timezone': timezone.trim(),
        'p_currency_code': currencyCode,
      },
    );
    if (result is! String ||
        !RegExp(r'^[0-9a-fA-F-]{36}$').hasMatch(result)) {
      throw const FormatException('Restaurant creation did not return a valid ID.');
    }
    return result;
  }

  Future<List<CloudRestaurant>> listRestaurants(CloudOwnerSession session) async {
    final result = await _request(
      'GET',
      _uri('/rest/v1/restaurants', 'select=id,name,status&order=created_at.asc'),
      accessToken: session.accessToken,
    );
    if (result is! List) {
      throw const FormatException('Cloud restaurant list is invalid.');
    }
    return result.map((item) {
      if (item is! Map<String, dynamic>) {
        throw const FormatException('Cloud restaurant record is invalid.');
      }
      return CloudRestaurant.fromJson(item);
    }).toList(growable: false);
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _httpClient.close(force: true);
  }
}
