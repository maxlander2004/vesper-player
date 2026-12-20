# Repository sources

Vesper can merge modules from more than one repository. The primary
repository is always loaded first. Additional sources are configured in
Settings -> Catalogue -> Additional module sources.

## Workflow

1. Install from the primary repository as before.
2. Add an additional repository URL.
3. Vesper loads every enabled source and merges the catalogues.
4. Duplicate module ids are retained when they come from different sources, so
   the same plugin from two repositories can back each other up. Each source is
   installed under a source-specific module id, allowing both copies to be
   installed and queried during search.
5. Disable or remove a source at any time; the catalogue reloads.
6. Use "Test a repository" to validate a URL without changing settings.

## Trust considerations

- Repository URLs must use HTTPS and point at GitHub.
- Modules are verified with SHA-256 before installation.
- The release signature (ECDSA P-256 over the release fields and checksum) is
  verified before installation against the pinned key of the official
  `kas021/Synthetiq-Modules` catalogue. Unsigned modules and modules signed by
  another key are refused, so a third-party source needs a key pinned in a new
  app release. Already installed modules are not changed.
- Additional repositories can publish modules with the same id as the primary
  repository. Review warnings before installing.
- Source diagnostics and diagnostic bundles include per-source load status and
  errors.
- If every source fails, Vesper keeps the last successful merged catalogue.