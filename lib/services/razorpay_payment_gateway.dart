import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:razorpay_flutter/razorpay_flutter.dart';

import 'cloud_terminal_secure_store.dart';

const _supabaseUrl = String.fromEnvironment('SUPABASE_URL');
const _supabasePublishableKey = String.fromEnvironment('SUPABASE_PUBLISHABLE_KEY');

class RazorpayVerifiedPayment {
  const RazorpayVerifiedPayment({required this.paymentId, required this.orderId,
    required this.amountPaise, required this.localOrderId, required this.intentId, this.localBillId});
  final String paymentId;
  final String orderId;
  final int amountPaise;
  final String localOrderId;
  final String intentId;
  final String? localBillId;
}

/// Native Checkout wrapper. Checkout success is not trusted until the server
/// verifies the signature and independently confirms captured status and amount.
class RazorpayPaymentGateway {
  RazorpayPaymentGateway({CloudTerminalSecureStore? secureStore})
      : _secureStore = secureStore ?? CloudTerminalSecureStore() {
    _razorpay.on(Razorpay.EVENT_PAYMENT_SUCCESS, _onPaymentSuccess);
    _razorpay.on(Razorpay.EVENT_PAYMENT_ERROR, _onPaymentError);
  }

  final CloudTerminalSecureStore _secureStore;
  final Razorpay _razorpay = Razorpay();
  Completer<RazorpayVerifiedPayment>? _pending;
  String? _intentId;
  String? _expectedOrderId;
  bool _disposed = false;

  Future<void> ensureReady() async {
    if (_disposed) throw StateError('Razorpay gateway is disposed.');
    if (_supabaseUrl.isEmpty || _supabasePublishableKey.isEmpty) {
      throw StateError('Cloud payment configuration is missing.');
    }
    final credential = await _secureStore.readDeviceCredential();
    if (credential == null) {
      throw StateError('Pair this terminal with Master POS before accepting online payments.');
    }
    if (await _secureStore.isDeviceCredentialBlocked()) {
      throw StateError('Cloud terminal access is blocked. Re-enroll this terminal.');
    }
  }

  Future<RazorpayVerifiedPayment> pay({
    required int amountPaise,
    required String localOrderId,
    String? localBillId,
    required String idempotencyKey,
    required String businessName,
    String? description,
    String? customerName,
    String? customerEmail,
    String? customerPhone,
  }) async {
    if (_disposed) throw StateError('Razorpay gateway is disposed.');
    if (_pending != null) throw StateError('A Razorpay checkout is already active.');
    if (amountPaise < 100 || localOrderId.trim().isEmpty ||
        idempotencyKey.trim().length < 16 || businessName.trim().isEmpty) {
      throw ArgumentError('Valid bill amount, order, idempotency key and business name are required.');
    }
    await ensureReady();
    final credential = await _secureStore.readDeviceCredential();
    if (credential == null) throw StateError('Terminal credential is unavailable.');
    final created = await _request({
      'action': 'create_order',
      'restaurant_id': credential.restaurantId,
      'device_id': credential.deviceId,
      'amount_paise': amountPaise,
      'local_order_id': localOrderId,
      'local_bill_id': localBillId,
      'idempotency_key': idempotencyKey,
    }, credential.token);
    final keyId = created['key_id'];
    final orderId = created['razorpay_order_id'];
    final intentId = created['intent_id'];
    if (keyId is! String || orderId is! String || intentId is! String ||
        created['amount_paise'] != amountPaise) {
      throw const FormatException('Payment gateway returned an invalid order.');
    }

    // A prior checkout may already be captured remotely while the app failed
    // before writing its local ledger entry. Reuse the server-verified result
    // instead of opening Checkout and charging the customer a second time.
    if (created['status'] == 'captured' && created['payment_id'] is String &&
        created['local_order_id'] is String) {
      return RazorpayVerifiedPayment(
        paymentId: created['payment_id'] as String,
        orderId: orderId,
        amountPaise: amountPaise,
        localOrderId: created['local_order_id'] as String,
        intentId: intentId,
        localBillId: created['local_bill_id'] as String?,
      );
    }

    final completer = Completer<RazorpayVerifiedPayment>();
    _pending = completer;
    _intentId = intentId;
    _expectedOrderId = orderId;
    try {
      _razorpay.open({
        'key': keyId,
        'amount': amountPaise,
        'currency': 'INR',
        'order_id': orderId,
        'name': businessName,
        'description': description ?? 'POS bill payment',
        'prefill': {
          if (customerName != null && customerName.isNotEmpty) 'name': customerName,
          if (customerEmail != null && customerEmail.isNotEmpty) 'email': customerEmail,
          if (customerPhone != null && customerPhone.isNotEmpty) 'contact': customerPhone,
        },
        'notes': {
          'local_order_id': localOrderId,
          if (localBillId != null) 'local_bill_id': localBillId,
        },
      });
      return await completer.future;
    } finally {
      _pending = null;
      _intentId = null;
      _expectedOrderId = null;
    }
  }

  Future<void> _onPaymentSuccess(PaymentSuccessResponse response) async {
    final completer = _pending;
    final intentId = _intentId;
    if (completer == null || completer.isCompleted) return;
    try {
      final paymentId = response.paymentId;
      final signature = response.signature;
      if (paymentId == null || signature == null ||
          response.orderId != _expectedOrderId || intentId == null) {
        throw const FormatException('Checkout response does not match the active payment order.');
      }
      final credential = await _secureStore.readDeviceCredential();
      if (credential == null) throw StateError('Terminal credential is unavailable.');
      final verified = await _request({
        'action': 'verify_payment',
        'restaurant_id': credential.restaurantId,
        'device_id': credential.deviceId,
        'intent_id': intentId,
        'razorpay_payment_id': paymentId,
        'razorpay_signature': signature,
      }, credential.token);
      if (verified['status'] != 'captured' || verified['payment_id'] != paymentId ||
          verified['amount_paise'] is! int || verified['local_order_id'] is! String) {
        throw const FormatException('Server did not confirm a captured payment.');
      }
      completer.complete(RazorpayVerifiedPayment(
        paymentId: paymentId,
        orderId: response.orderId!,
        amountPaise: verified['amount_paise'] as int,
        localOrderId: verified['local_order_id'] as String,
        intentId: intentId,
        localBillId: verified['local_bill_id'] as String?,
      ));
    } catch (error, stack) {
      completer.completeError(error, stack);
    }
  }

  void _onPaymentError(PaymentFailureResponse response) {
    final completer = _pending;
    if (completer == null || completer.isCompleted) return;
    final message = response.message;
    completer.completeError(StateError(
      message != null && message.trim().isNotEmpty
          ? message
          : 'Razorpay checkout failed (code ${response.code?.toString() ?? 'unknown'}).',
    ));
  }

  /// Starts a server-reserved Razorpay refund. Retry pending requests with
  /// the same idempotency key and identical amount/reason.
  Future<Map<String, dynamic>> refund({
    required String intentId,
    required int amountPaise,
    required String reason,
    required String idempotencyKey,
  }) async {
    if (_disposed) throw StateError('Razorpay gateway is disposed.');
    if (intentId.trim().isEmpty || amountPaise < 100 ||
        reason.trim().isEmpty || reason.trim().length > 500 ||
        !RegExp(r'^[A-Za-z0-9_-]{10,128}
    final client = HttpClient();
    try {
      final base = _supabaseUrl.replaceFirst(RegExp(r'/+$'), '');
      final request = await client.postUrl(Uri.parse('$base/functions/v1/razorpay-payments'))
          .timeout(const Duration(seconds: 15));
      request.headers
        ..set(HttpHeaders.acceptHeader, 'application/json')
        ..set(HttpHeaders.contentTypeHeader, 'application/json')
        ..set(HttpHeaders.authorizationHeader, 'Bearer $_supabasePublishableKey')
        ..set('apikey', _supabasePublishableKey)
        ..set('x-pos-device-token', deviceToken);
      request.write(jsonEncode(body));
      final response = await request.close().timeout(const Duration(seconds: 30));
      final responseText = await response.transform(utf8.decoder).join()
          .timeout(const Duration(seconds: 15));
      final decoded = jsonDecode(responseText);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Payment server returned an invalid response.');
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        final code = decoded['error'];
        throw HttpException('Payment request failed: ${code is String ? code : 'unknown_error'}');
      }
      return decoded;
    } finally {
      client.close(force: true);
    }
  }

  static String newIdempotencyKey() {
    final random = Random.secure();
    return List.generate(32, (_) => random.nextInt(16).toRadixString(16)).join();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _razorpay.clear();
    final pending = _pending;
    if (pending != null && !pending.isCompleted) {
      pending.completeError(StateError('Payment checkout was closed.'));
    }
    _pending = null;
  }
}
).hasMatch(idempotencyKey)) {
      throw ArgumentError('A valid payment, refund amount, reason and idempotency key are required.');
    }
    await ensureReady();
    final credential = await _secureStore.readDeviceCredential();
    if (credential == null) throw StateError('Terminal credential is unavailable.');
    return _request({
      'action': 'refund_payment',
      'restaurant_id': credential.restaurantId,
      'device_id': credential.deviceId,
      'intent_id': intentId,
      'amount_paise': amountPaise,
      'reason': reason.trim(),
      'idempotency_key': idempotencyKey,
    }, credential.token);
  }

  Future<Map<String, dynamic>> _request(Map<String, Object?> body, String deviceToken) async {
    final client = HttpClient();
    try {
      final base = _supabaseUrl.replaceFirst(RegExp(r'/+$'), '');
      final request = await client.postUrl(Uri.parse('$base/functions/v1/razorpay-payments'))
          .timeout(const Duration(seconds: 15));
      request.headers
        ..set(HttpHeaders.acceptHeader, 'application/json')
        ..set(HttpHeaders.contentTypeHeader, 'application/json')
        ..set(HttpHeaders.authorizationHeader, 'Bearer $_supabasePublishableKey')
        ..set('apikey', _supabasePublishableKey)
        ..set('x-pos-device-token', deviceToken);
      request.write(jsonEncode(body));
      final response = await request.close().timeout(const Duration(seconds: 30));
      final responseText = await response.transform(utf8.decoder).join()
          .timeout(const Duration(seconds: 15));
      final decoded = jsonDecode(responseText);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Payment server returned an invalid response.');
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        final code = decoded['error'];
        throw HttpException('Payment request failed: ${code is String ? code : 'unknown_error'}');
      }
      return decoded;
    } finally {
      client.close(force: true);
    }
  }

  static String newIdempotencyKey() {
    final random = Random.secure();
    return List.generate(32, (_) => random.nextInt(16).toRadixString(16)).join();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _razorpay.clear();
    final pending = _pending;
    if (pending != null && !pending.isCompleted) {
      pending.completeError(StateError('Payment checkout was closed.'));
    }
    _pending = null;
  }
}
