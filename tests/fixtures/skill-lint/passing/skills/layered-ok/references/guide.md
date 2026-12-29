# Deep procedure guide

Walk through every verification step before packaging a release archive.

1. Validate checksum manifests against the signed build outputs in a clean temporary directory.
2. Confirm every shipped binary exits zero on `--version` without network access.
3. Publish release notes summarizing user-visible interface changes and migration paths.
