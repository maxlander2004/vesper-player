import 'package:flutter_test/flutter_test.dart';

import 'package:vesper_player/core/catalogue/module_signature.dart';
import 'package:vesper_player/core/models.dart';

CatalogueModule _vesperModule() {
  return const CatalogueModule(
    repositoryPublishedAtMs: 1797807745556,
    release: const ModuleRelease(
      moduleId: 'vesper-uniquestream',
      familyId: 'vesper_uniquestream_v1',
      identity: 'VP-VID-1001-UNIQUESTREAM',
      contentType: 'video',
      version: '1.0.0',
      minAppVersion: '9.0.112',
      packageUrl:
          'https://raw.githubusercontent.com/maxlander2004/vesper-providers/main/modules/uniquestream/vesper-uniquestream-1.0.0.zip',
      packagePath:
          '/maxlander2004/vesper-providers/main/modules/uniquestream/vesper-uniquestream-1.0.0.zip',
      sha256:
          '0b2095707c47c194545260111aedb2cc19d7a0a5064df221540e51a0cb6c39b9',
      signature:
          'ZH63j5aYYNFGPncVDflInPSRS5bxdZL3EO1Zj0F9rC3oTglcZcTmK6xFddUTr6GB7RgHLXA67qAgWsXLNnbvZA==',
      moduleFamilyId: 'vesper_uniquestream_v1',
      identityNumber: 1001,
    ),
  );
}

void main() {
  test('a Vesper providers release verifies against the Vesper key', () {
    expect(verifyModuleSignature(_vesperModule()), isTrue);
  });
}
