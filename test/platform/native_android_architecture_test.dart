import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Android native Flutter architecture', () {
    test('Flutter dependencies do not include embedded browser packages', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      expect(pubspec, isNot(contains('webview_flutter')));
      expect(pubspec, isNot(contains('flutter_inappwebview')));
    });

    test('application Dart source contains no WebView implementation or fallback', () async {
      final lib = Directory('lib');
      expect(await lib.exists(), isTrue);

      final violations = <String>[];
      await for (final entity in lib.list(recursive: true, followLinks: false)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final source = await entity.readAsString();
        final forbidden = RegExp(
          r'''package:(?:webview_flutter|flutter_inappwebview)|\b(?:WebView|WebViewWidget|InAppWebView)\b''',
          caseSensitive: false,
        );
        if (forbidden.hasMatch(source)) violations.add(entity.path);
      }

      expect(
        violations,
        isEmpty,
        reason: 'Android application screens must be native Flutter widgets. '
            'Do not embed the website or use a WebView fallback. Files: '
            '${violations.join(', ')}',
      );
    });
  });
}
