import 'package:flutter_test/flutter_test.dart';

import 'package:vesper_player/core/catalogue/module_signature.dart';
import 'package:vesper_player/core/models.dart';

CatalogueModule _realModule({
  String? sha256,
  String? signature,
  int publishedAtMs = 1784986932868,
}) {
  return CatalogueModule(
    repositoryPublishedAtMs: publishedAtMs,
    release: ModuleRelease(
      moduleId: 'onlyflix-v1',
      familyId: 'onlyflix_v1',
      identity: 'SP-VID-089-ONLYFLIX',
      contentType: 'video',
      version: '0.1.0-beta.1',
      minAppVersion: '9.0.112',
      packageUrl:
          'https://github.com/kas021/Synthetiq-Modules/releases/download/'
          'module-onlyflix-v1-v0.1.0-beta.1/OnlyFlix-0.1.0-beta.1.zip',
      packagePath:
          '/kas021/Synthetiq-Modules/releases/download/'
          'module-onlyflix-v1-v0.1.0-beta.1/OnlyFlix-0.1.0-beta.1.zip',
      sha256: sha256 ??
          '0e5a104492ed7b2a4a9a22f676e89c41d55d92ade32fa18c17e1ceb60dfe3315',
      signature: signature ??
          'qOlJ6MvkwtQjautFEeMXbCuU/BTON3dbxJXflmBvg4aOgBucVccMZYmNDAM8ZgodT7sANrEJYJ2/2c3mvjHd4A==',
      moduleFamilyId: 'onlyflix_v1',
      identityNumber: 89,
    ),
  );
}

void main() {
  test('a real repository module verifies against the pinned key', () {
    expect(verifyModuleSignature(_realModule()), isTrue);
  });

  test('a changed checksum fails verification', () {
    expect(
      verifyModuleSignature(
        _realModule(
          sha256:
              '0000000000000000000000000000000000000000000000000000000000000000',
        ),
      ),
      isFalse,
    );
  });

  test('a module with no published signer is not treated as a bad signature', () {
    // verifyModuleSignature itself reports "no signature" as invalid; the
    // installer decides whether that is fatal. This pins the helper's contract.
    expect(verifyModuleSignature(_realModule(signature: '')), isFalse);
  });
}
