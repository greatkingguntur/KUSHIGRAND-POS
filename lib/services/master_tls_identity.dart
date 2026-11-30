import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Long-lived self-signed identity for the master LAN listener.
///
/// The certificate and private key are generated once and retained in
/// encrypted platform storage. They must never be committed or regenerated
/// on each app launch, because terminals pin the certificate fingerprint.
class MasterTlsIdentity {
  const MasterTlsIdentity({
    required this.certificatePem,
    required this.privateKeyPem,
    required this.fingerprint,
  });

  final String certificatePem;
  final String privateKeyPem;
  final String fingerprint;

  static Future<MasterTlsIdentity> generateEphemeral() async {
    // RSA is broadly supported by the Dart/Android TLS stacks used by this app.
    final pair = CryptoUtils.generateRSAKeyPair(keySize: 2048);
    final privateKey = pair.privateKey as RSAPrivateKey;
    final publicKey = pair.publicKey as RSAPublicKey;
    final privatePem = CryptoUtils.encodeRSAPrivateKeyToPem(privateKey);
    final csr = X509Utils.generateRsaCsrPem(
      {'CN': 'KUSHIGRAND POS Master'},
      privateKey,
      publicKey,
      signingAlgorithm: 'SHA-256',
    );
    // Keep the certificate profile minimal and standards-compatible. The
    // exact DER certificate is pinned by terminals, so no public CA is needed.
    final certificate = X509Utils.generateSelfSignedCertificate(
      privateKey,
      csr,
      3650,
    );
    final der = CryptoUtils.getBytesFromPEMString(certificate);
    return MasterTlsIdentity(
      certificatePem: certificate,
      privateKeyPem: privatePem,
      fingerprint: sha256.convert(der).toString(),
    );
  }

  SecurityContext createSecurityContext() {
    final context = SecurityContext();
    context.useCertificateChainBytes(utf8.encode(certificatePem));
    context.usePrivateKeyBytes(utf8.encode(privateKeyPem));
    return context;
  }
}

class MasterTlsIdentityStore {
  MasterTlsIdentityStore({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  static const _certificateKey = 'kushigrand.master.tls.certificate.v1';
  static const _privateKeyKey = 'kushigrand.master.tls.private_key.v1';
  final FlutterSecureStorage _storage;

  Future<MasterTlsIdentity> loadOrCreate() async {
    final certificate = await _storage.read(key: _certificateKey);
    final privateKey = await _storage.read(key: _privateKeyKey);
    if (certificate != null && certificate.isNotEmpty &&
        privateKey != null && privateKey.isNotEmpty) {
      return _identity(certificate, privateKey);
    }
    if ((certificate?.isNotEmpty ?? false) || (privateKey?.isNotEmpty ?? false)) {
      throw StateError(
        'The saved master TLS identity is incomplete. Restore both secure '
        'identity values from backup before starting sync; do not silently '
        'generate a replacement because paired terminals would reject it.',
      );
    }

    final generated = await MasterTlsIdentity.generateEphemeral();
    final privatePem = generated.privateKeyPem;
    final certificatePem = generated.certificatePem;

    // Persist the key first. If the second write fails, the next launch will
    // fail closed rather than generating a different certificate silently.
    await _storage.write(key: _privateKeyKey, value: privatePem);
    await _storage.write(key: _certificateKey, value: certificatePem);
    return _identity(certificatePem, privatePem);
  }

  MasterTlsIdentity _identity(String certificate, String privateKey) {
    final certBytes = CryptoUtils.getBytesFromPEMString(certificate);
    final fingerprint = sha256.convert(Uint8List.fromList(certBytes)).toString();
    return MasterTlsIdentity(
      certificatePem: certificate,
      privateKeyPem: privateKey,
      fingerprint: fingerprint,
    );
  }
}
