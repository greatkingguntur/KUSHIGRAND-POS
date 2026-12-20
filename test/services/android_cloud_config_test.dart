import 'package:flutter_test/flutter_test.dart';
import 'package:kushigrand_pos/services/cloud_config.dart';
import 'package:kushigrand_pos/services/cloud_owner_auth_service.dart';
import 'dart:io';

void main() {
  test('default build can authenticate and sync with the same endpoint', () {
    expect(Uri.parse(cloudUrl).scheme, 'https');
    expect(cloudKey, isNotEmpty);
    expect(cloudKey, isNot(startsWith('sb_secret_')));
  });

  test('release manifest supports network and Supabase callback on regeneration', () async {
    final directory = await Directory.systemTemp.createTemp('pos_android_');
    addTearDown(() => directory.delete(recursive: true));
    final manifest = File('${directory.path}/android/app/src/main/AndroidManifest.xml');
    await manifest.create(recursive: true);
    await manifest.writeAsString('''<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <application android:label="pos">
        <activity android:name=".MainActivity">
        </activity>
    </application>
</manifest>''');
    final script = File('tool/ensure_android_platform.sh').absolute.path;
    for (var run = 0; run < 2; run++) {
      final result = await Process.run('bash', [script], workingDirectory: directory.path);
      expect(result.exitCode, 0, reason: result.stderr.toString());
    }
    final xml = await manifest.readAsString();
    final uri = Uri.parse(CloudOwnerAuthService.redirectUrl);
    expect('android.permission.INTERNET'.allMatches(xml), hasLength(1));
    expect('android:scheme="${uri.scheme}" android:host="${uri.host}"'.allMatches(xml), hasLength(1));
    expect(xml, contains('android:name="flutter_deeplinking_enabled" android:value="false"'));
  }, skip: Platform.isWindows);
}
