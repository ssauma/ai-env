# Security Policy

## Supported Versions

| Version | Supported |
| --- | --- |
| `1.x` | Yes |
| `< 1.0` | No |

## Reporting a Vulnerability

Please **do not** open a public GitHub issue for security vulnerabilities.

Instead, report vulnerabilities privately through **GitHub Security Advisories** (**Security -> Advisories -> Report a vulnerability**) on this repository. Include:

- A clear description of the vulnerability and potential impact (e.g., secret leakage via MCP/assessment, path traversal in snapshot restore, symlink handling flaw).
- Steps to reproduce or a minimal proof-of-concept.
- Affected files or versions.

We aim to acknowledge reports within 48 hours and provide a fix or mitigation plan promptly.

## Security Design Guarantees

AIEnv operates on sensitive local developer configurations and enforces the following safeguards:

1. **Redaction by Default for LLMs**:
   - `ai-env-mcp` (`AIEnvMCPServer`) and `CLIAssessmentService` mask sensitive keys and token patterns via `SecretRedactor` and block reading `kind == .auth` credential files.
   - `aienv_list_mcp_servers` exposes environment variable **key names only**, never values.
2. **Read-Only CLI Assessment Sandboxing**:
   - Local CLI assessors (`claude`, `codex`, `agy`, `gemini`, `ollama`) are invoked with non-interactive read-only flags in an isolated temporary working directory.
3. **Safe Backup & Restore**:
   - `Full` snapshots enforce `0700` directory permissions.
   - `Redacted` snapshots exclude `auth` files and replace secret values with `<REDACTED>`, preserving local secrets when merged back.
   - Symlinks are recorded and restored verbatim without dereferencing.
   - Every restore verifies SHA-256 digests and creates an automatic `pre-restore-*` safety snapshot beforehand.
