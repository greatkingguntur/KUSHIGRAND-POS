import 'dart:async';
import 'dart:ui' show PlatformDispatcher;
import 'package:flutter/foundation.dart' show FlutterError, kIsWeb;
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class ProductionTelemetry {
  ProductionTelemetry._();
  static final ProductionTelemetry instance = ProductionTelemetry._();
  bool _installed = false;

  void install() {
    if (_installed) return;
    _installed = true;
    FlutterError.onError = (details) {
      FlutterError.presentError(details);
      unawaited(_send('flutter_error', details.exceptionAsString(), 'fatal'));
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      unawaited(_send('platform_error', error.toString(), 'fatal'));
      return true;
    };
  }

  Future<void> _send(String code, String message, String severity) async {
    try {
      final client = Supabase.instance.client;
      if (client.auth.currentSession == null) return;
      final safeMessage = message.replaceAll(RegExp(r'\\s+'), ' ');\n      final bytes = safeMessage.codeUnits;
      final fingerprint = bytes.fold<int>(2166136261, (h, b) => ((h ^ b) * 16777619) & 0xffffffff).toRadixString(16).padLeft(8, '0');
      await client.functions.invoke('production-telemetry', body: {
        'source': kIsWeb ? 'flutter_web' : 'android',
        'platform': kIsWeb ? 'web' : 'android',
        'app_version': '0.1.0',
        'severity': severity,
        'event_code': code,
        'fingerprint': fingerprint + fingerprint,
        'message': safeMessage.substring(0, safeMessage.length > 500 ? 500 : safeMessage.length),
      }).timeout(const Duration(seconds: 4));
    } catch (_) {
      // Telemetry is best-effort and must never interrupt billing or sync.
    }
  }
}
