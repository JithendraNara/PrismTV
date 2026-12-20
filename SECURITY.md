# Security & Privacy Policy

## Privacy Model
- **Local-only data:** Portals, playlists, watch history, favorites, EPG caches, and preferences are stored locally in `~/Library/Application Support/PrismTV/`.
- **Zero telemetry:** PrismTV sends no analytics, crash beacons, or usage telemetry to third-party servers.
- **Redacted diagnostics:** Built-in diagnostic logs redact sensitive query tokens and authentication headers.
- **Encrypted backups:** Exported `.prismtv` backups support optional AES-256-GCM passphrase encryption.
- **Direct connections:** Streams and optional metadata lookups (TMDB, OpenSubtitles) connect directly from your Mac to the configured provider or API endpoint.

## Reporting a Vulnerability
Please do **not** open public GitHub issues for security vulnerabilities or credential-handling bugs.

Instead, report privately via **GitHub Security Advisories** (**Security** tab -> **Report a vulnerability**). Include:
- Affected PrismTV commit or release version and macOS version
- Steps to reproduce (using redacted URLs, dummy MACs, or the mock server)
- Impact assessment and suggested fix, if available
