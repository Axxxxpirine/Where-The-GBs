# Security policy

Where The GBs? needs Full Disk Access to measure the whole disk. Its design keeps that privilege as narrow as possible:

- read-only: it never deletes, moves or modifies the files it analyses
- no network access, no telemetry, no automatic updates
- hardened runtime, so injected libraries (`DYLD_INSERT_LIBRARIES`) cannot inherit Full Disk Access
- cloud placeholders are never downloaded
- the contents of protected personal folders (Mail, Messages, Safari, Contacts…) are measured but not listed in the history
- the history database and JSON exports are readable by the current user account only
- the optional MCP server (`--mcp`) talks over stdio only, opens the history read-only and offers no tool that deletes, exports or changes settings
- background scans (`--background-scan`) are started through LaunchServices so that they run as the app, with its Full Disk Access; AI tools never need that access
- scans coordinate through files next to the history (`scan.lock`, `scan-status.json`, `scan.cancel`), readable by the current user account only; the status file never contains paths

## Reporting a vulnerability

Report vulnerabilities privately through GitHub (**Security → Report a vulnerability** on this repository) or by email to [info@xprn.dev](mailto:info@xprn.dev). Please do not post exploitable details or personal file listings in a public issue.

Include the affected version, your macOS version, the steps to reproduce and the impact.

## Supported versions

Only the latest release is supported.
