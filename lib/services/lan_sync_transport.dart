import 'dart:convert';
import 'dart:io';

import '../data/sync_inbox_repository.dart';
import '../data/sync_inbox_processor.dart';
import '../data/sync_queue_repository.dart';

/// HTTP transport for a terminal-to-master LAN connection.
///
/// Bind only on a trusted restaurant LAN. Pairing credentials authenticate
/// every event; use a private, isolated Wi-Fi network and do not expose this
/// listener to the public internet.
class LanSyncServer {
  LanSyncServer(this._inbox, {SyncInboxProcessor? processor})
      : _processor = processor;

  final SyncInboxRepository _inbox;
  final SyncInboxProcessor? _processor;
  HttpServer? _server;

  InternetAddress? get address => _server?.address;
  int? get port => _server?.port;
  bool get isRunning => _server != null;

  Future<Uri> start({InternetAddress? bindAddress, int port = 8765}) async {
    if (_server != null) throw StateError('LAN sync server is already running.');
    if (port < 0 || port > 65535) throw ArgumentError.value(port, 'port');
    final server = await HttpServer.bind(
      bindAddress ?? InternetAddress.anyIPv4,
      port,
      shared: false,
    );
    _server = server;
    server.listen(_handleRequest, onError: (_) {});
    return Uri(scheme: 'http', host: server.address.address, port: server.port);
  }

  Future<void> stop() async {
    final server = _server;
    _server = null;
    await server?.close(force: true);
  }

  Future<void> _handleRequest(HttpRequest request) async {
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
    if (request.method != 'POST' || request.uri.path != '/v1/events') {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }

    try {
      if (request.contentLength > 1024 * 1024) {
        throw const FormatException('Request exceeds 1 MiB.');
      }
      final deviceId = request.headers.value('x-device-id') ?? '';
      final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
      if (!authorization.startsWith('Bearer ') || authorization.length <= 7) {
        request.response.statusCode = HttpStatus.unauthorized;
        await _writeJson(request.response, {'error': 'Pairing credential is required.'});
        return;
      }
      final body = await utf8.decoder.bind(request).join();
      final decoded = jsonDecode(body);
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
      // Persist first, then apply supported events before acknowledging the
      // sender. If processing is not configured, the durable inbox remains
      // available for a separately managed processor.
      await _processor?.processReceived(limit: 50);
      request.response.statusCode = HttpStatus.ok;
      await _writeJson(request.response, {
        'accepted': true,
        'duplicate': receipt.duplicate,
        'receipt_id': receipt.id,
        'status': receipt.status,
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

  Future<void> _writeJson(HttpResponse response, Map<String, Object?> value) async {
    response.headers.contentType = ContentType.json;
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    response.write(jsonEncode(value));
    await response.close();
  }
}

/// Sends claimed outbox events and acknowledges only durable master receipts.
class LanSyncClient {
  LanSyncClient({
    required this.masterUri,
    required this.deviceId,
    required this.pairingToken,
    HttpClient? httpClient,
  }) : _httpClient = httpClient ?? HttpClient();

  final Uri masterUri;
  final String deviceId;
  final String pairingToken;
  final HttpClient _httpClient;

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
        decoded['paired'] == true &&
        decoded['protocol'] == 1;
  }

  Future<Map<String, int>> syncPending({
    required SyncQueueRepository queue,
    int batchSize = 50,
  }) async {
    final events = await queue.claimBatch(limit: batchSize);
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
        if (response.statusCode != HttpStatus.ok ||
            decoded is! Map<String, dynamic> || decoded['accepted'] != true) {
          throw HttpException('Master rejected event (HTTP ${response.statusCode}).');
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

  void close({bool force = false}) => _httpClient.close(force: force);
}
