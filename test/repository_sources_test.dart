import 'package:flutter_test/flutter_test.dart';

import 'package:vesper_player/core/catalogue/catalogue_client.dart';
import 'package:vesper_player/core/catalogue/repository_source.dart';
import 'package:vesper_player/core/models.dart';

void main() {
  test('normalizes repository URLs', () {
    expect(
      normalizeRepositoryUrl('https://github.com/owner/repo/'),
      'https://github.com/owner/repo',
    );
    expect(
      normalizeRepositoryUrl('https://github.com/owner/repo.git'),
      'https://github.com/owner/repo',
    );
  });

  test('validates GitHub repository URLs', () {
    expect(isValidRepositoryUrl('https://github.com/owner/repo'), isTrue);
    expect(isValidRepositoryUrl('http://github.com/owner/repo'), isFalse);
    expect(isValidRepositoryUrl('https://example.com/owner/repo'), isFalse);
    expect(isValidRepositoryUrl('not a url'), isFalse);
  });

  test('decodes repository sources defensively', () {
    expect(decodeRepositorySources(null), isEmpty);
    expect(decodeRepositorySources('not json'), isEmpty);
    final sources = decodeRepositorySources(
      '[{"url":"https://github.com/a/b","enabled":false}]',
    );
    expect(sources, hasLength(1));
    expect(sources.first.enabled, isFalse);
  });

  test('merges sources and retains duplicate module ids', () {
    final primaryModule = CatalogueModule(
      release: ModuleRelease(
        moduleId: 'same-plugin',
        familyId: 'same-plugin',
        identity: 'same-plugin',
        contentType: 'video',
        version: '1.0.0',
        minAppVersion: '0',
        packageUrl: 'https://example.com/a.zip',
        packagePath: 'a.zip',
        sha256: 'a',
      ),
      sourceUrl: 'https://github.com/owner/primary',
      sourceName: 'Primary',
      sourceIsPrimary: true,
    );
    final secondaryModule = CatalogueModule(
      release: ModuleRelease(
        moduleId: 'same-plugin',
        familyId: 'same-plugin',
        identity: 'same-plugin',
        contentType: 'video',
        version: '1.1.0',
        minAppVersion: '0',
        packageUrl: 'https://example.com/b.zip',
        packagePath: 'b.zip',
        sha256: 'b',
      ),
      sourceUrl: 'https://github.com/owner/secondary',
      sourceName: 'Secondary',
      sourceIsPrimary: false,
    );

    final primary = CatalogueSnapshot(
      repositoryUrl: 'https://github.com/owner/primary',
      repository: const RepositoryIndex(
        schemaVersion: 1,
        repositoryId: 'primary',
        name: 'Primary',
        enabled: true,
        modules: <ModuleRelease>[],
      ),
      modules: <CatalogueModule>[primaryModule],
    );
    final secondary = CatalogueSnapshot(
      repositoryUrl: 'https://github.com/owner/secondary',
      repository: const RepositoryIndex(
        schemaVersion: 1,
        repositoryId: 'secondary',
        name: 'Secondary',
        enabled: true,
        modules: <ModuleRelease>[],
      ),
      modules: <CatalogueModule>[secondaryModule],
    );

    final merged = CatalogueClient.mergeCatalogueSources(
      <CatalogueSnapshot>[primary, secondary],
      const <RepositorySourceStatus>[],
    );

    expect(merged.modules, hasLength(2));
    expect(merged.warnings.join('\\n'), contains('Duplicate module ids'));
  });
}