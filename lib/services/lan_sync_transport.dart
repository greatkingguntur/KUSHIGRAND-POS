import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../data/app_database.dart';
import '../data/auth_repository.dart';
import '../data/sync_inbox_repository.dart';
import '../data/sync_inbox_processor.dart';
import '../data/sync_queue_repository.dart';
import 'master_tls_identity.dart';

/// Returns true only for loopback (used by local tests) or private LAN IPs.
/// Public, link-local and unspecified addresses are deliberately rejected.
bool isTrustedLanAddress(InternetAddress address) {
  if (address.isLoopback) return true;
  final bytes = address.rawAddress;
  if (address.type == InternetAddressType.IPv4 && bytes.length == 4) {
    return bytes[0] == 10 ||
        (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) ||
        (bytes[0] == 192 && bytes[1] == 168);
  }
  if (address.type == InternetAddressType.IPv6 && bytes.length == 16) {
    // IPv6 Unique Local Addresses (fc00::/7).
    return (bytes[0] & 0xfe) == 0xfc;
  }
  return false;
}

/// HTTPS transport for a terminal-to-master LAN connection.
///
/// Bind only on a trusted restaurant LAN. Pairing credentials authenticate
/// every event; use a private, isolated Wi-Fi network and do not expose this
/// listener to the public internet.
class LanSyncServer {
  LanSyncServer(this._inbox, {required MasterTlsIdentity tlsIdentity, SyncInboxProcessor? processor, AuthRepository? authRepository})
      : _processor = processor,
        _authRepository = authRepository ?? AuthRepository(AppDatabase.instance),
        _tlsIdentity = tlsIdentity;

  final SyncInboxRepository _inbox;
  final SyncInboxProcessor? _processor;
  final AuthRepository _authRepository;
  final MasterTlsIdentity _tlsIdentity;
  static const int _maxEventRequestBytes = 1024 * 1024;
  HttpServer? _server;
  int _activeRequests = 0;
  Completer<void>? _requestsDrained;

  String? get certificateFingerprint => _tlsIdentity.fingerprint;

  InternetAddress? get address => _server?.address;
  int? get port => _server?.port;
  bool get isRunning => _server != null;

  Future<Uri> start({InternetAddress? bindAddress, int port = 8765}) async {
    if (_server != null) throw StateError('LAN sync server is already running.');
    if (port < 0 || port > 65535) throw ArgumentError.value(port, 'port');
    final server = await HttpServer.bindSecure(
      bindAddress ?? InternetAddress.anyIPv4,
      port,
      _tlsIdentity.createSecurityContext(),
      shared: false,
    );
    _server = server;
    server.listen((request) {
      _activeRequests++;
      _handleRequest(request).catchError((Object _) {}).whenComplete(() {
        _activeRequests--;
        if (_activeRequests == 0) {
          final drained = _requestsDrained;
          _requestsDrained = null;
          if (drained != null && !drained.isCompleted) drained.complete();
        }
      });
    }, onError: (_) {});
    return Uri(scheme: 'https', host: server.address.address, port: server.port);
  }

  Future<void> stop() async {
    final server = _server;
    _server = null;
    await server?.close(force: true);
    if (_activeRequests > 0) {
      final drained = Completer<void>();
      _requestsDrained = drained;
      if (_activeRequests == 0 && !drained.isCompleted) drained.complete();
      await drained.future.timeout(
        const Duration(seconds: 10),
        onTimeout: () {
          throw TimeoutException(
            'Master sync requests did not finish before database restore.',
          );
        },
      );
    }
  }

  Future<void> _handleRequest(HttpRequest request) async {
    final remoteAddress = request.connectionInfo?.remoteAddress;
    if (remoteAddress == null || !isTrustedLanAddress(remoteAddress)) {
      request.response.statusCode = HttpStatus.forbidden;
      await _writeJson(request.response, {
        'error': 'Master sync is available only to devices on a private LAN.',
      });
      return;
    }
    if (request.method == 'GET' && request.uri.path == '/v1/health') {
      request.response.statusCode = HttpStatus.ok;
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode({'status': 'ok', 'protocol': 1}));
      await request.response.close();
      return;
    }
    if (request.method == 'POST' && request.uri.path == '/v1/pairing/validate') {
      final deviceId = request.headers.value('x-device-id') ?? '';
      final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
      if (!authorization.startsWith('Bearer ') || authorization.length <= 7) {
        request.response.statusCode = HttpStatus.unauthorized;
        await _writeJson(request.response, {'paired': false, 'error': 'Pairing credential is required.'});
        return;
      }
      final valid = await _inbox.validatePairing(
        sourceDeviceId: deviceId,
        pairingToken: authorization.substring(7),
      );
      request.response.statusCode = valid ? HttpStatus.ok : HttpStatus.unauthorized;
      await _writeJson(request.response, {
        'paired': valid,
        'protocol': 1,
      });
      return;
    }
    if (request.method == 'POST' && request.uri.path == '/v1/auth/sign-in') {
      await _handleStaffSignIn(request);
      return;
    }
    if (request.method == 'GET' && request.uri.path == '/v1/menu-catalogue') {
      final deviceId = request.headers.value('x-device-id') ?? '';
      final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
      if (!authorization.startsWith('Bearer ') || authorization.length <= 7 ||
          !await _inbox.validatePairing(
            sourceDeviceId: deviceId,
            pairingToken: authorization.substring(7),
          )) {
        request.response.statusCode = HttpStatus.unauthorized;
        await _writeJson(request.response, {'error': 'Valid terminal pairing is required.'});
        return;
      }
      final snapshot = await _inbox.getMenuCatalogueSnapshot(
        sourceDeviceId: deviceId,
        pairingToken: authorization.substring(7),
      );
      if (snapshot == null) {
        request.response.statusCode = HttpStatus.unauthorized;
        await _writeJson(request.response, {'error': 'Terminal pairing was revoked.'});
        return;
      }
      request.response.statusCode = HttpStatus.ok;
      await _writeJson(request.response, {'protocol': 1, 'catalogue': snapshot});
      return;
    }
    if (request.method == 'GET' && request.uri.path == '/v1/ingredient-recipes') {
      final deviceId = request.headers.value('x-device-id') ?? '';
      final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
      if (!authorization.startsWith('Bearer ') || authorization.length <= 7 ||
          !await _inbox.validatePairing(
            sourceDeviceId: deviceId,
            pairingToken: authorization.substring(7),
          )) {
        request.response.statusCode = HttpStatus.unauthorized;
        await _writeJson(request.response, {'error': 'Valid terminal pairing is required.'});
        return;
      }
      final snapshot = await _inbox.getIngredientRecipeSnapshot(
        sourceDeviceId: deviceId,
        pairingToken: authorization.substring(7),
      );
      if (snapshot == null) {
        request.response.statusCode = HttpStatus.unauthorized;
        await _writeJson(request.response, {'error': 'Terminal pairing was revoked.'});
        return;
      }
      request.response.statusCode = HttpStatus.ok;
      await _writeJson(request.response, {'protocol': 1, 'catalogue': snapshot});
      return;
    }
    if (request.method == 'GET' && request.uri.path == '/v1/kitchen-stations') {
      final deviceId = request.headers.value('x-device-id') ?? '';
      final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
      if (!authorization.startsWith('Bearer ') || authorization.length <= 7 ||
          !await _inbox.validatePairing(
            sourceDeviceId: deviceId,
            pairingToken: authorization.substring(7),
          )) {
        request.response.statusCode = HttpStatus.unauthorized;
        await _writeJson(request.response, {'error': 'Valid terminal pairing is required.'});
        return;
      }
      final snapshot = await _inbox.getKitchenStationSnapshot(
        sourceDeviceId: deviceId,
        pairingToken: authorization.substring(7),
      );
      if (snapshot == null) {
        request.response.statusCode = HttpStatus.unauthorized;
        await _writeJson(request.response, {'error': 'Terminal pairing was revoked.'});
        return;
      }
      request.response.statusCode = HttpStatus.ok;
      await _writeJson(request.response, {'protocol': 1, 'catalogue': snapshot});
      return;
    }
    if (request.method == 'GET' && request.uri.path == '/v1/menu-customizations') {
      final deviceId = request.headers.value('x-device-id') ?? '';
      final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
      if (!authorization.startsWith('Bearer ') || authorization.length <= 7 ||
          !await _inbox.validatePairing(
            sourceDeviceId: deviceId,
            pairingToken: authorization.substring(7),
          )) {
        request.response.statusCode = HttpStatus.unauthorized;
        await _writeJson(request.response, {'error': 'Valid terminal pairing is required.'});
        return;
      }
      final snapshot = await _inbox.getMenuCustomizationSnapshot(
        sourceDeviceId: deviceId,
        pairingToken: authorization.substring(7),
      );
      if (snapshot == null) {
        request.response.statusCode = HttpStatus.unauthorized;
        await _writeJson(request.response, {'error': 'Terminal pairing was revoked.'});
        return;
      }
      request.response.statusCode = HttpStatus.ok;
      await _writeJson(request.response, {'protocol': 1, 'catalogue': snapshot});
      return;
    }
    if (request.method != 'POST' || request.uri.path != '/v1/events') {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }

    try {
      if (request.contentLength > _maxEventRequestBytes) {
        throw const FormatException('Request exceeds 1 MiB.');
      }
      final deviceId = request.headers.value('x-device-id') ?? '';
      final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
      if (!authorization.startsWith('Bearer ') || authorization.length <= 7) {
        request.response.statusCode = HttpStatus.unauthorized;
        await _writeJson(request.response, {'error': 'Pairing credential is required.'});
        return;
      }
      // Enforce the limit while streaming as well as from Content-Length.
      // Chunked requests have no declared length and must not bypass the cap.
      final bodyBytes = BytesBuilder(copy: false);
      var oversized = false;
      await for (final chunk in request) {
        // Once the cap is crossed, continue consuming the stream without
        // retaining additional bytes. This lets the server send a clean 400
        // response instead of resetting the connection mid-upload.
        if (oversized) continue;
        if (bodyBytes.length + chunk.length > _maxEventRequestBytes) {
          oversized = true;
          continue;
        }
        bodyBytes.add(chunk);
      }
      if (oversized) {
        throw const FormatException('Request exceeds 1 MiB.');
      }
      final decoded = jsonDecode(utf8.decode(bodyBytes.takeBytes()));
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Event body must be a JSON object.');
      }
      final payload = decoded['payload'];
      if (payload is! Map<String, dynamic>) {
        throw const FormatException('Event payload must be a JSON object.');
      }
      final receipt = await _inbox.receive(
        sourceDeviceId: deviceId,
        pairingToken: authorization.substring(7),
        entityType: decoded['entity_type'] as String? ?? '',
        entityId: decoded['entity_id'] as String? ?? '',
        operation: decoded['operation'] as String? ?? '',
        idempotencyKey: decoded['idempotency_key'] as String? ?? '',
        payload: Map<String, Object?>.from(payload),
      );
      // A sender is acknowledged only after the master has applied the
      // event. A durable inbox receipt alone is not business-data acceptance.
      if (_processor == null) {
        request.response.statusCode = HttpStatus.serviceUnavailable;
        await _writeJson(request.response, {
          'accepted': false,
          'error': 'Master event processor is unavailable; retry later.',
        });
        return;
      }
      await _processor.processReceived(limit: 50);
      final finalStatus = await _inbox.getEventStatus(
        sourceDeviceId: deviceId,
        idempotencyKey: decoded['idempotency_key'] as String? ?? '',
      );
      if (finalStatus == null || finalStatus['status'] == 'received') {
        request.response.statusCode = HttpStatus.serviceUnavailable;
        await _writeJson(request.response, {
          'accepted': false,
          'error': 'Master has not finished processing this event; retry later.',
        });
        return;
      }
      if (finalStatus['status'] == 'rejected') {
        request.response.statusCode = HttpStatus.unprocessableEntity;
        await _writeJson(request.response, {
          'accepted': false,
          'rejected': true,
          'receipt_id': receipt.id,
          'status': 'rejected',
          'error': finalStatus['last_error'] ?? 'Master rejected this event.',
        });
        return;
      }
      if (finalStatus['status'] != 'processed') {
        request.response.statusCode = HttpStatus.serviceUnavailable;
        await _writeJson(request.response, {
          'accepted': false,
          'error': 'Master event processing is incomplete; retry later.',
        });
        return;
      }
      request.response.statusCode = HttpStatus.ok;
      await _writeJson(request.response, {
        'accepted': true,
        'duplicate': receipt.duplicate,
        'receipt_id': receipt.id,
        'status': 'processed',
      });
    } on ArgumentError catch (error) {
      request.response.statusCode = HttpStatus.badRequest;
      await _writeJson(request.response, {'error': error.message.toString()});
    } on FormatException catch (error) {
      request.response.statusCode = HttpStatus.badRequest;
      await _writeJson(request.response, {'error': error.message});
    } on StateError catch (error) {
      final message = error.message;
      request.response.statusCode = message.contains('credential') ||
              message.contains('registered') || message.contains('revoked')
          ? HttpStatus.unauthorized
          : HttpStatus.conflict;
      await _writeJson(request.response, {'error': message});
    } catch (_) {
      request.response.statusCode = HttpStatus.internalServerError;
      await _writeJson(request.response, {'error': 'The master could not accept this event.'});
    }
  }

  Future<void> _handleStaffSignIn(HttpRequest request) async {
    final deviceId = request.headers.value('x-device-id') ?? '';
    final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
    if (!authorization.startsWith('Bearer ') || authorization.length <= 7 ||
        !await _inbox.validatePairing(
          sourceDeviceId: deviceId,
          pairingToken: authorization.substring(7),
        )) {
      request.response.statusCode = HttpStatus.unauthorized;
      await _writeJson(request.response, {'error': 'This POS device is not paired with the Master POS.'});
      return;
    }
    try {
      if (request.contentLength > 4096) {
        throw const FormatException('Sign-in request is too large.');
      }
      final bytes = BytesBuilder(copy: false);
      var oversized = false;
      await for (final chunk in request) {
        if (bytes.length + chunk.length > 4096) {
          oversized = true;
        } else if (!oversized) {
          bytes.add(chunk);
        }
      }
      if (oversized) throw const FormatException('Sign-in request is too large.');
      final decoded = jsonDecode(utf8.decode(bytes.takeBytes()));
      if (decoded is! Map<String, dynamic> ||
          decoded['display_name'] is! String || decoded['pin'] is! String) {
        throw const FormatException('Staff name and PIN are required.');
      }
      final session = await _authRepository.signIn(
        displayName: decoded['display_name'] as String,
        pin: decoded['pin'] as String,
      );
      request.response.statusCode = HttpStatus.ok;
      await _writeJson(request.response, {
        'authenticated': true,
        'user': {
          'id': session.user.id,
          'display_name': session.user.displayName,
          'role': session.user.role,
          'permissions': session.user.permissions.map((permission) => permission.name).toList(),
        },
      });
    } on AuthException {
      request.response.statusCode = HttpStatus.unauthorized;
      await _writeJson(request.response, {'error': 'Invalid staff name or PIN, or the account is inactive.'});
    } on FormatException catch (error) {
      request.response.statusCode = HttpStatus.badRequest;
      await _writeJson(request.response, {'error': error.message});
    } catch (_) {
      request.response.statusCode = HttpStatus.internalServerError;
      await _writeJson(request.response, {'error': 'Master POS could not authenticate this staff account.'});
    }
  }

  Future<void> _writeJson(HttpResponse response, Map<String, Object?> value) async {
    response.headers.contentType = ContentType.json;
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    response.write(jsonEncode(value));
    await response.close();
  }
}

/// Sends claimed outbox events over certificate-pinned HTTPS.
abstract interface class TerminalSyncClient {
  Future<bool> checkMaster();
  Future<bool> validateCredentials();
  Future<Map<String, int>> syncPending({
    required SyncQueueRepository queue,
    int batchSize = 50,
  });
  void close({bool force = false});
}

class LanSyncClient implements TerminalSyncClient {
  LanSyncClient({
    required this.masterUri,
    required this.deviceId,
    required this.pairingToken,
    required this.certificateFingerprint,
  }) : _httpClient = HttpClient(
          // Disable platform CA roots so every peer certificate is checked by
          // badCertificateCallback, including certificates a public CA trusts.
          context: SecurityContext(withTrustedRoots: false),
        ) {
    _httpClient.connectionTimeout = const Duration(seconds: 10);
    if (masterUri.scheme != 'https') {
      throw ArgumentError('LAN sync requires HTTPS; HTTP downgrade is not permitted.');
    }
    final pin = certificateFingerprint.replaceAll(':', '').toLowerCase();
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(pin)) {
      throw ArgumentError('A valid SHA-256 master certificate fingerprint is required.');
    }
    _httpClient.badCertificateCallback = (certificate, host, port) =>
        sha256.convert(certificate.der).toString() == pin;
  }

  final Uri masterUri;
  final String deviceId;
  final String pairingToken;
  final String certificateFingerprint;
  final HttpClient _httpClient;

  @override
  Future<bool> checkMaster() async {
    final request = await _httpClient.getUrl(masterUri.resolve('/v1/health'));
    request.followRedirects = false;
    final response = await request.close();
    final body = await utf8.decoder.bind(response).join();
    if (response.statusCode != HttpStatus.ok) return false;
    final decoded = jsonDecode(body);
    return decoded is Map<String, dynamic> &&
        decoded['status'] == 'ok' && decoded['protocol'] == 1;
  }

  @override
  Future<bool> validateCredentials() async {
    final request = await _httpClient.postUrl(
      masterUri.resolve('/v1/pairing/validate'),
    );
    request.followRedirects = false;
    request.headers.set('x-device-id', deviceId);
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $pairingToken');
    final response = await request.close();
    final body = await utf8.decoder.bind(response).join();
    if (response.statusCode != HttpStatus.ok) return false;
    final decoded = jsonDecode(body);
    return decoded is Map<String, dynamic> &&
        decoded['paired'] == true && decoded['protocol'] == 1;
  }

  /// Authenticates staff against the authoritative users table on the paired Master POS.
  /// The PIN is sent only over certificate-pinned HTTPS and is never stored on this terminal.
  Future<AuthSession> authenticateStaff({
    required String displayName,
    required String pin,
  }) async {
    final request = await _httpClient.postUrl(masterUri.resolve('/v1/auth/sign-in'));
    request.followRedirects = false;
    request.headers.contentType = ContentType.json;
    request.headers.set('x-device-id', deviceId);
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $pairingToken');
    request.write(jsonEncode({'display_name': displayName.trim(), 'pin': pin}));
    final response = await request.close();
    final body = await utf8.decoder.bind(response).join();
    final decoded = body.isEmpty ? null : jsonDecode(body);
    if (response.statusCode != HttpStatus.ok ||
        decoded is! Map<String, dynamic> || decoded['authenticated'] != true ||
        decoded['user'] is! Map<String, dynamic>) {
      final message = decoded is Map<String, dynamic> && decoded['error'] is String
          ? decoded['error'] as String
          : 'Master POS sign-in failed (HTTP ${response.statusCode}).';
      throw AuthException(message);
    }
    final user = decoded['user'] as Map<String, dynamic>;
    final rawPermissions = user['permissions'];
    if (user['id'] is! String || user['display_name'] is! String ||
        user['role'] is! String || rawPermissions is! List ||
        rawPermissions.any((value) => value is! String)) {
      throw const FormatException('Master POS returned an invalid staff session.');
    }
    final granted = rawPermissions.cast<String>().toSet();
    final permissions = PosPermission.values
        .where((permission) => granted.contains(permission.name))
        .toSet();
    return AuthSession(AuthenticatedUser(
      id: user['id'] as String,
      displayName: user['display_name'] as String,
      role: user['role'] as String,
      permissions: permissions,
    ));
  }

  /// Pulls the authoritative Master POS categories and menu items.
  /// Upserts by stable ID (or SKU for legacy local rows) and disables stale
  /// local entries without deleting rows referenced by orders or stock ledgers.
  Future<void> syncMenuCatalogueSnapshot({AppDatabase? database}) async {
    final request = await _httpClient.getUrl(masterUri.resolve('/v1/menu-catalogue'));
    request.followRedirects = false;
    request.headers.set('x-device-id', deviceId);
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $pairingToken');
    final response = await request.close();
    final body = await utf8.decoder.bind(response).join();
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('Master menu catalogue request failed (HTTP ${response.statusCode}).');
    }
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic> || decoded['protocol'] != 1 ||
        decoded['catalogue'] is! Map<String, dynamic>) {
      throw const FormatException('Master returned an invalid menu catalogue.');
    }
    final catalogue = decoded['catalogue'] as Map<String, dynamic>;
    final rawCategories = catalogue['categories'];
    final rawItems = catalogue['items'];
    if (rawCategories is! List || rawItems is! List ||
        rawCategories.length > 5000 || rawItems.length > 50000) {
      throw const FormatException('Master menu catalogue exceeds supported limits.');
    }

    final categories = <Map<String, Object?>>[];
    final categoryIds = <String>{};
    for (final raw in rawCategories) {
      if (raw is! Map<String, dynamic> || raw['id'] is! String ||
          (raw['id'] as String).isEmpty || !categoryIds.add(raw['id'] as String) ||
          raw['name'] is! String || (raw['name'] as String).trim().isEmpty ||
          raw['sort_order'] is! int || raw['is_active'] is! int ||
          !const {0, 1}.contains(raw['is_active']) ||
          raw['created_at_utc_ms'] is! int || raw['updated_at_utc_ms'] is! int) {
        throw const FormatException('Master menu category is invalid or duplicated.');
      }
      categories.add(Map<String, Object?>.from(raw));
    }

    final items = <Map<String, Object?>>[];
    final itemIds = <String>{};
    final skus = <String>{};
    for (final raw in rawItems) {
      if (raw is! Map<String, dynamic> || raw['id'] is! String ||
          (raw['id'] as String).isEmpty || !itemIds.add(raw['id'] as String) ||
          raw['name'] is! String || (raw['name'] as String).trim().isEmpty ||
          (raw['category_id'] != null &&
              (raw['category_id'] is! String || !categoryIds.contains(raw['category_id']))) ||
          raw['description'] != null && raw['description'] is! String ||
          raw['sku'] != null && raw['sku'] is! String ||
          raw['price_paise'] is! int || (raw['price_paise'] as int) < 0 ||
          raw['tax_rate_basis_points'] is! int ||
          (raw['tax_rate_basis_points'] as int) < 0 ||
          (raw['tax_rate_basis_points'] as int) > 10000 ||
          !const {0, 1}.contains(raw['is_vegetarian']) ||
          !const {0, 1}.contains(raw['is_available']) ||
          raw['sort_order'] is! int || !const {0, 1}.contains(raw['needs_review']) ||
          raw['created_at_utc_ms'] is! int || raw['updated_at_utc_ms'] is! int) {
        throw const FormatException('Master menu item is invalid.');
      }
      final sku = raw['sku'] as String?;
      if (sku != null && sku.trim().isNotEmpty && !skus.add(sku.toUpperCase())) {
        throw const FormatException('Master menu catalogue contains a duplicate SKU.');
      }
      items.add(Map<String, Object?>.from(raw));
    }

    final db = await (database ?? AppDatabase.instance).database;
    await db.transaction((txn) async {
      for (final category in categories) {
        final existing = await txn.query('categories', columns: ['id'],
          where: 'id = ?', whereArgs: [category['id']], limit: 1);
        if (existing.isEmpty) {
          await txn.insert('categories', category);
        } else {
          await txn.update('categories', {
            'name': category['name'], 'sort_order': category['sort_order'],
            'is_active': category['is_active'],
            'updated_at_utc_ms': category['updated_at_utc_ms'],
          }, where: 'id = ?', whereArgs: [category['id']]);
        }
      }

      final syncedLocalIds = <String>{};
      for (final item in items) {
        var existing = await txn.query('menu_items', columns: ['id'],
          where: 'id = ?', whereArgs: [item['id']], limit: 1);
        final sku = item['sku'] as String?;
        if (existing.isEmpty && sku != null && sku.trim().isNotEmpty) {
          existing = await txn.query('menu_items', columns: ['id'],
            where: 'UPPER(sku) = ?', whereArgs: [sku.toUpperCase()], limit: 2);
          if (existing.length > 1) {
            throw StateError('Local menu has duplicate SKU $sku; resolve it before syncing.');
          }
        }
        final localId = existing.isEmpty ? item['id'] as String : existing.single['id'] as String;
        syncedLocalIds.add(localId);
        final values = <String, Object?>{
          'category_id': item['category_id'], 'name': item['name'],
          'description': item['description'], 'sku': item['sku'],
          'price_paise': item['price_paise'],
          'tax_rate_basis_points': item['tax_rate_basis_points'],
          'is_vegetarian': item['is_vegetarian'], 'is_available': item['is_available'],
          'sort_order': item['sort_order'], 'source_page': item['source_page'],
          'needs_review': item['needs_review'],
          'updated_at_utc_ms': item['updated_at_utc_ms'],
        };
        if (existing.isEmpty) {
          await txn.insert('menu_items', {
            'id': localId, ...values,
            'created_at_utc_ms': item['created_at_utc_ms'],
          });
        } else {
          await txn.update('menu_items', values,
            where: 'id = ?', whereArgs: [localId]);
        }
      }

      // Removed master items must not remain orderable on a terminal. Keep
      // their rows so historical orders, stock movements and audit links survive.
      final localItems = await txn.query('menu_items', columns: ['id']);
      for (final row in localItems) {
        final id = row['id'] as String;
        if (!syncedLocalIds.contains(id)) {
          await txn.update('menu_items', {'is_available': 0},
            where: 'id = ?', whereArgs: [id]);
        }
      }
      final localCategories = await txn.query('categories', columns: ['id']);
      for (final row in localCategories) {
        final id = row['id'] as String;
        if (!categoryIds.contains(id)) {
          await txn.update('categories', {'is_active': 0},
            where: 'id = ?', whereArgs: [id]);
        }
      }
    });
  }

  /// Pulls the master-owned ingredient definitions and recipe components.
  /// Existing local stock balances are retained; only newly seen ingredients
  /// are seeded from the master's snapshot quantity.
  Future<void> syncIngredientRecipeSnapshot({AppDatabase? database}) async {
    final request = await _httpClient.getUrl(masterUri.resolve('/v1/ingredient-recipes'));
    request.followRedirects = false;
    request.headers.set('x-device-id', deviceId);
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $pairingToken');
    final response = await request.close();
    final body = await utf8.decoder.bind(response).join();
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('Master ingredient/recipe request failed (HTTP ${response.statusCode}).');
    }
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic> || decoded['protocol'] != 1 ||
        decoded['catalogue'] is! Map<String, dynamic>) {
      throw const FormatException('Master returned an invalid ingredient/recipe catalogue.');
    }
    final catalogue = decoded['catalogue'] as Map<String, dynamic>;
    final rawIngredients = catalogue['ingredients'];
    final rawMenuSkus = catalogue['menu_skus'];
    final rawRecipes = catalogue['recipes'];
    if (rawIngredients is! List || rawMenuSkus is! List || rawRecipes is! List ||
        rawIngredients.length > 10000 || rawMenuSkus.length > 50000 ||
        rawRecipes.length > 50000) {
      throw const FormatException('Master ingredient/recipe catalogue exceeds supported limits.');
    }
    final menuSkus = <String>{};
    for (final rawSku in rawMenuSkus) {
      if (rawSku is! String || rawSku.trim().isEmpty ||
          rawSku != rawSku.trim().toUpperCase() || !menuSkus.add(rawSku)) {
        throw const FormatException('Master menu SKU list is invalid or duplicated.');
      }
    }
    final ingredients = <Map<String, Object?>>[];
    final ingredientIds = <String>{};
    for (final raw in rawIngredients) {
      if (raw is! Map<String, dynamic> || raw['id'] is! String ||
          (raw['id'] as String).isEmpty || !ingredientIds.add(raw['id'] as String) ||
          raw['name'] is! String || (raw['name'] as String).trim().isEmpty ||
          !const {'g', 'ml', 'each'}.contains(raw['unit_code']) ||
          raw['stock_quantity_milli'] is! int || (raw['stock_quantity_milli'] as int) < 0 ||
          raw['low_stock_threshold_milli'] is! int ||
          (raw['low_stock_threshold_milli'] as int) < 0 ||
          raw['is_active'] is! int || !const {0, 1}.contains(raw['is_active']) ||
          raw['created_at_utc_ms'] is! int || raw['updated_at_utc_ms'] is! int) {
        throw const FormatException('Master ingredient entry is invalid.');
      }
      ingredients.add(Map<String, Object?>.from(raw));
    }
    final recipes = <Map<String, Object?>>[];
    final recipeKeys = <String>{};
    for (final raw in rawRecipes) {
      if (raw is! Map<String, dynamic> || raw['sku'] is! String ||
          !menuSkus.contains(raw['sku']) || raw['id'] is! String ||
          raw['ingredient_id'] is! String || !ingredientIds.contains(raw['ingredient_id']) ||
          raw['quantity_per_menu_unit_milli'] is! int ||
          (raw['quantity_per_menu_unit_milli'] as int) <= 0 ||
          !recipeKeys.add('${raw['sku']}:${raw['ingredient_id']}')) {
        throw const FormatException('Master recipe component is invalid.');
      }
      recipes.add(Map<String, Object?>.from(raw));
    }

    final db = await (database ?? AppDatabase.instance).database;
    await db.transaction((txn) async {
      for (final ingredient in ingredients) {
        final existing = await txn.query('ingredients', columns: ['id', 'updated_at_utc_ms'],
          where: 'id = ?', whereArgs: [ingredient['id']], limit: 1);
        if (existing.isEmpty) {
          await txn.insert('ingredients', ingredient);
        } else if ((ingredient['updated_at_utc_ms'] as int) >=
            (existing.single['updated_at_utc_ms'] as int)) {
          // Do not copy a stale master stock snapshot over terminal sales made
          // while offline. Stock changes travel as additive ledger movements.
          await txn.update('ingredients', {
            'name': ingredient['name'], 'unit_code': ingredient['unit_code'],
            'low_stock_threshold_milli': ingredient['low_stock_threshold_milli'],
            'is_active': ingredient['is_active'],
            'updated_at_utc_ms': ingredient['updated_at_utc_ms'],
          }, where: 'id = ?', whereArgs: [ingredient['id']]);
        }
      }
      final menuItemIdsBySku = <String, String>{};
      for (final sku in menuSkus) {
        final menuRows = await txn.query('menu_items', columns: ['id'],
          where: 'sku = ?', whereArgs: [sku], limit: 2);
        if (menuRows.length != 1) {
          throw StateError('Master menu SKU $sku is missing or ambiguous on this terminal.');
        }
        menuItemIdsBySku[sku] = menuRows.single['id'] as String;
      }
      final bySku = <String, List<Map<String, Object?>>>{};
      for (final component in recipes) {
        bySku.putIfAbsent(component['sku'] as String, () => []).add(component);
      }
      // Reconcile every master SKU, including menu items whose recipe was
      // removed or intentionally cleared. This prevents stale terminal recipes.
      for (final entry in menuItemIdsBySku.entries) {
        await txn.delete('recipe_components',
          where: 'menu_item_id = ?', whereArgs: [entry.value]);
        for (final component in bySku[entry.key] ?? const <Map<String, Object?>>[]) {
          await txn.insert('recipe_components', {
            'id': component['id'], 'menu_item_id': entry.value,
            'ingredient_id': component['ingredient_id'],
            'quantity_per_menu_unit_milli': component['quantity_per_menu_unit_milli'],
          });
        }
      }
    });
  }

  /// Pulls master-owned kitchen stations and routes, remapping menu rows by SKU.
  Future<void> syncKitchenStationSnapshot({AppDatabase? database}) async {
    final request = await _httpClient.getUrl(masterUri.resolve('/v1/kitchen-stations'));
    request.followRedirects = false;
    request.headers.set('x-device-id', deviceId);
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $pairingToken');
    final response = await request.close();
    final body = await utf8.decoder.bind(response).join();
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('Master kitchen station request failed (HTTP ${response.statusCode}).');
    }
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic> || decoded['protocol'] != 1 ||
        decoded['catalogue'] is! Map<String, dynamic>) {
      throw const FormatException('Master returned an invalid kitchen station catalogue.');
    }
    final catalogue = decoded['catalogue'] as Map<String, dynamic>;
    final rawStations = catalogue['stations'];
    final rawAssignments = catalogue['assignments'];
    if (rawStations is! List || rawAssignments is! List ||
        rawStations.isEmpty || rawStations.length > 1000 ||
        rawAssignments.length > 50000) {
      throw const FormatException('Master kitchen station catalogue exceeds supported limits.');
    }
    final stations = <Map<String, Object?>>[];
    final stationIds = <String>{};
    final stationNames = <String>{};
    for (final raw in rawStations) {
      if (raw is! Map<String, dynamic> || raw['id'] is! String ||
          (raw['id'] as String).isEmpty || !stationIds.add(raw['id'] as String) ||
          raw['name'] is! String || (raw['name'] as String).trim().isEmpty ||
          !stationNames.add((raw['name'] as String).trim().toLowerCase()) ||
          raw['is_active'] is! int || !const {0, 1}.contains(raw['is_active']) ||
          raw['sort_order'] is! int || raw['created_at_utc_ms'] is! int ||
          raw['updated_at_utc_ms'] is! int) {
        throw const FormatException('Master kitchen station entry is invalid or duplicated.');
      }
      stations.add(Map<String, Object?>.from(raw));
    }
    final assignments = <Map<String, Object?>>[];
    final assignedSkus = <String>{};
    for (final raw in rawAssignments) {
      if (raw is! Map<String, dynamic> || raw['sku'] is! String ||
          (raw['sku'] as String).trim().isEmpty ||
          !assignedSkus.add(raw['sku'] as String) ||
          raw['station_id'] is! String || !stationIds.contains(raw['station_id']) ||
          raw['updated_at_utc_ms'] is! int) {
        throw const FormatException('Master menu-to-kitchen assignment is invalid or duplicated.');
      }
      assignments.add(Map<String, Object?>.from(raw));
    }

    final db = await (database ?? AppDatabase.instance).database;
    await db.transaction((txn) async {
      for (final station in stations) {
        final conflict = await txn.query('kitchen_stations', columns: ['id'],
          where: 'name = ? COLLATE NOCASE AND id != ?',
          whereArgs: [station['name'], station['id']], limit: 1);
        if (conflict.isNotEmpty) {
          throw StateError('Kitchen station name conflicts with a different local station ID.');
        }
        final existing = await txn.query('kitchen_stations',
          columns: ['created_at_utc_ms', 'updated_at_utc_ms'],
          where: 'id = ?', whereArgs: [station['id']], limit: 1);
        if (existing.isEmpty) {
          await txn.insert('kitchen_stations', station);
        } else if ((existing.single['updated_at_utc_ms'] as int) <=
            (station['updated_at_utc_ms'] as int)) {
          await txn.update('kitchen_stations', {
            'name': station['name'], 'printer_id': station['printer_id'],
            'is_active': station['is_active'], 'sort_order': station['sort_order'],
            'updated_at_utc_ms': station['updated_at_utc_ms'],
          }, where: 'id = ?', whereArgs: [station['id']]);
        }
      }
      final resolved = <Map<String, Object?>>[];
      for (final assignment in assignments) {
        final menuRows = await txn.query('menu_items', columns: ['id'],
          where: 'sku = ?', whereArgs: [assignment['sku']], limit: 2);
        if (menuRows.length != 1) {
          throw StateError('Kitchen route SKU ${assignment['sku']} is missing or ambiguous on this terminal.');
        }
        resolved.add({
          'menu_item_id': menuRows.single['id'],
          'station_id': assignment['station_id'],
          'updated_at_utc_ms': assignment['updated_at_utc_ms'],
        });
      }
      await txn.delete('menu_item_kitchen_stations');
      for (final assignment in resolved) {
        await txn.insert('menu_item_kitchen_stations', assignment);
      }
    });
  }

  /// Pulls the authoritative modifier catalogue from the master after
  /// terminal outbox delivery. SKU links are remapped to local menu row IDs.
  Future<void> syncMenuCustomizationSnapshot({AppDatabase? database}) async {
    final request = await _httpClient.getUrl(
      masterUri.resolve('/v1/menu-customizations'),
    );
    request.followRedirects = false;
    request.headers.set('x-device-id', deviceId);
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $pairingToken');
    final response = await request.close();
    final body = await utf8.decoder.bind(response).join();
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('Master modifier catalogue request failed (HTTP ${response.statusCode}).');
    }
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic> || decoded['protocol'] != 1 ||
        decoded['catalogue'] is! Map<String, dynamic>) {
      throw const FormatException('Master returned an invalid modifier catalogue.');
    }
    final catalogue = decoded['catalogue'] as Map<String, dynamic>;
    final groups = catalogue['groups'];
    final options = catalogue['options'];
    final assignments = catalogue['assignments'];
    if (groups is! List || options is! List || assignments is! List ||
        groups.length > 5000 || options.length > 20000 || assignments.length > 20000) {
      throw const FormatException('Master modifier catalogue exceeds supported limits.');
    }
    final parsedGroups = <Map<String, Object?>>[];
    final parsedOptions = <Map<String, Object?>>[];
    final parsedAssignments = <Map<String, Object?>>[];
    for (final raw in groups) {
      if (raw is! Map<String, dynamic> || raw['id'] is! String ||
          raw['name'] is! String || !['variant', 'addon'].contains(raw['modifier_type']) ||
          raw['selection_min'] is! int || raw['selection_max'] is! int ||
          raw['is_active'] is! int || raw['created_at_utc_ms'] is! int ||
          raw['updated_at_utc_ms'] is! int) {
        throw const FormatException('Master modifier group is invalid.');
      }
      parsedGroups.add(Map<String, Object?>.from(raw));
    }
    final groupIds = parsedGroups.map((g) => g['id'] as String).toSet();
    for (final raw in options) {
      if (raw is! Map<String, dynamic> || raw['id'] is! String ||
          raw['group_id'] is! String || !groupIds.contains(raw['group_id']) ||
          raw['name'] is! String || raw['price_delta_paise'] is! int ||
          raw['is_available'] is! int || raw['sort_order'] is! int ||
          raw['created_at_utc_ms'] is! int || raw['updated_at_utc_ms'] is! int) {
        throw const FormatException('Master modifier option is invalid.');
      }
      parsedOptions.add(Map<String, Object?>.from(raw));
    }
    for (final raw in assignments) {
      if (raw is! Map<String, dynamic> || raw['sku'] is! String ||
          (raw['sku'] as String).trim().isEmpty || raw['group_id'] is! String ||
          !groupIds.contains(raw['group_id']) || raw['sort_order'] is! int) {
        throw const FormatException('Master modifier assignment is invalid.');
      }
      parsedAssignments.add(Map<String, Object?>.from(raw));
    }

    final db = await (database ?? AppDatabase.instance).database;
    await db.transaction((txn) async {
      await txn.delete('menu_item_modifier_groups');
      await txn.delete('menu_modifier_options');
      await txn.delete('menu_modifier_groups');
      for (final group in parsedGroups) {
        await txn.insert('menu_modifier_groups', group);
      }
      for (final option in parsedOptions) {
        await txn.insert('menu_modifier_options', option);
      }
      for (final assignment in parsedAssignments) {
        final menuRows = await txn.query('menu_items', columns: ['id'],
          where: 'sku = ?', whereArgs: [assignment['sku']], limit: 1);
        if (menuRows.isEmpty) continue;
        await txn.insert('menu_item_modifier_groups', {
          'menu_item_id': menuRows.single['id'],
          'group_id': assignment['group_id'],
          'sort_order': assignment['sort_order'],
        });
      }
    });
  }

  @override
  Future<Map<String, int>> syncPending({
    required SyncQueueRepository queue,
    int batchSize = 50,
  }) async {
    // Catalogue entities are delivered by the authenticated snapshot endpoints
    // below; sending their cloud outbox rows through the order/event LAN channel
    // would duplicate the snapshot and apply incompatible event envelopes.
    final events = await queue.claimBatch(
      limit: batchSize,
      excludeEntityTypes: const [
        'menu_category', 'menu_item', 'menu_option_group', 'menu_item_option',
      ],
    );
    var sent = 0;
    var duplicates = 0;
    var failed = 0;
    for (final event in events) {
      final key = event['idempotency_key'] as String;
      try {
        final request = await _httpClient.postUrl(masterUri.resolve('/v1/events'));
        request.followRedirects = false;
        request.headers.contentType = ContentType.json;
        request.headers.set('x-device-id', deviceId);
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $pairingToken');
        request.write(jsonEncode({
          'entity_type': event['entity_type'],
          'entity_id': event['entity_id'],
          'operation': event['operation'],
          'idempotency_key': key,
          'payload': event['payload'],
        }));
        final response = await request.close();
        final responseBody = await utf8.decoder.bind(response).join();
        final decoded = responseBody.isEmpty ? null : jsonDecode(responseBody);
        if (response.statusCode == HttpStatus.unprocessableEntity &&
            decoded is Map<String, dynamic> && decoded['rejected'] == true) {
          final reason = decoded['error'] is String
              ? decoded['error'] as String : 'Master permanently rejected this event.';
          await queue.reject(key, reason: reason);
          failed++;
          continue;
        }
        if (response.statusCode != HttpStatus.ok ||
            decoded is! Map<String, dynamic> || decoded['accepted'] != true ||
            decoded['status'] != 'processed') {
          throw HttpException('Master did not process event (HTTP ${response.statusCode}).');
        }
        if (!await queue.acknowledge(key)) {
          throw StateError('Master accepted event but local acknowledgement failed.');
        }
        sent++;
        if (decoded['duplicate'] == true) duplicates++;
      } catch (error) {
        await queue.recordFailure(key, error: error.toString());
        failed++;
      }
    }
    return {'sent': sent, 'duplicates': duplicates, 'failed': failed};
  }

  @override
  void close({bool force = false}) => _httpClient.close(force: force);
}
