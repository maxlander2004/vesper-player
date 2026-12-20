import 'package:flutter_test/flutter_test.dart';

import 'package:vesper_player/core/catalogue/module_signature.dart';
import 'package:vesper_player/core/models.dart';

/// A real release from kas021/Synthetiq-Modules repository.json, signed with
/// the publisher key. The message fields must stay byte-identical to the
/// signed text or this test catches a format drift.
CatalogueModule _signedModule({
  String? sha256,
  String? signature,
  int publishedAtMs = 1784986932868,
}) {
  return CatalogueModule(
    repositoryPublishedAtMs: publishedAtMs,
    release: ModuleRelease(
      moduleId: 'synthetiq-anime-v1',
      familyId: 'synthetiq_anime_v1',
      identity: 'SP-VID-074-SYNTHETIQ-ANIME',
      contentType: 'video',
      version: '1.0.5-beta.10',
      minAppVersion: '9.0.112',
      packageUrl:
          'https://github.com/kas021/Synthetiq-Modules/releases/download/'
          'module-synthetiq-anime-v1-v1.0.5-beta.10/'
          'Synthetiq-Anime-1.0.5-beta.10.zip',
      packagePath:
          '/kas021/Synthetiq-Modules/releases/download/'
          'module-synthetiq-anime-v1-v1.0.5-beta.10/'
          'Synthetiq-Anime-1.0.5-beta.10.zip',
      sha256: sha256 ??
          'f8f5fd28ee5b03d287e88c9db0dd89c076d966a49442cd642a03fdec4dd2cd0d',
      signature: signature ??
          'v4RB4DmT84V4LUMpfbT7RvhEqR61rI26yihUOANqBDyQiQCiH2G353HxOgLk4KKbI5'
              'XXCmm0RJjazB0jt7w9XQ==',
      moduleFamilyId: 'synthetiq_anime_v1',
      identityNumber: 74,
    ),
  );
}

void main() {
  test('a real catalogue release verifies against the pinned key', () {
    expect(verifyModuleSignature(_signedModule()), isTrue);
  });

  test('a changed checksum fails verification', () {
    final module = _signedModule(
      sha256:
          '0000000000000000000000000000000000000000000000000000000000000000',
    );
    expect(verifyModuleSignature(module), isFalse);
  });

  test('a changed published time fails verification', () {
    final module = _signedModule(publishedAtMs: 1784986932869);
    expect(verifyModuleSignature(module), isFalse);
  });

  test('a missing or malformed signature fails verification', () {
    expect(_signedModule(signature: '').release.signature, isEmpty);
    expect(verifyModuleSignature(_signedModule(signature: '')), isFalse);
    expect(verifyModuleSignature(_signedModule(signature: 'not-base64!')), isFalse);
  });

  test('signature verification rejects a different public key', () {
    // A valid signature for the real key must not pass with another key.
    final message = moduleSignatureMessage(_signedModule());
    final ok = verifyP256Signature(
      message: message,
      signatureBase64: _signedModule().release.signature!,
      publicKeyX: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
      publicKeyY: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
    );
    expect(ok, isFalse);
  });
}
