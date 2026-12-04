# AIEnv

[![CI](https://github.com/ssauma/ai-env/actions/workflows/ci.yml/badge.svg)](https://github.com/ssauma/ai-env/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
![Platform: macOS 14+](https://img.shields.io/badge/Platform-macOS%2014%2B-black.svg)
![Swift: 6.0+](https://img.shields.io/badge/Swift-6.0%2B-orange.svg)

Native macOS SwiftUI desktop app (`AIEnvApp`) + built-in MCP server & CLI (`ai-env-mcp`) to inspect, compare across providers, assess & optimize instructions, safely edit, backup, and restore fragmented local AI configurations.

## Quick Start (One-Command Clone, Build & Run)

Requires **macOS 14+** and **Xcode / Command Line Tools** (Swift 6.0+, zero external SwiftPM dependencies).

```bash
git clone https://github.com/ssauma/ai-env.git && cd ai-env && ./scripts/run.sh
```

Using GitHub CLI:

```bash
gh repo clone ssauma/ai-env && cd ai-env && ./scripts/run.sh
```

Build and install directly to `/Applications/AIEnv.app`:

```bash
git clone https://github.com/ssauma/ai-env.git && cd ai-env && ./scripts/run.sh --install
```

## Features

- **Overview**: Detects installed AI tools (`22` built-in declarative definitions including Claude Code, Claude Desktop, Codex, ChatGPT Desktop, Gemini CLI, Antigravity, Devin, Cursor, Windsurf, GitHub Copilot, Kiro, Roo Code, Cline, Aider, OpenCode, Amp, Continue, Zed AI, VS Code, LM Studio, Ollama, and shared `~/.agents`), summarizes MCP servers and skills, and flags broken symlinks, syntax errors, and cross-provider MCP drift.
- **Compare**: Side-by-side matrices for **Settings & Models**, **MCP Hub & Drift** (with 1-click cross-provider copy/edit), and **Skills & Rules** (symlink vs local copy vs broken link).
- **Assess & Optimize**: Uses locally installed AI CLIs (`claude`, `codex`, `agy`, `gemini`, `ollama`) in non-interactive read-only mode (single or parallel) to audit security/drift and generate diff-previewed optimization proposals for `CLAUDE.md`, `AGENTS.md`, `GEMINI.md`, and `rules/*`.
- **Tools**: Structured key-value view (with volatile cache filtering & secret masking) and Raw editor with live syntax validation (`JSON`, `TOML`, `.plist`, `Markdown`), pre-save line diff preview, atomic writes, and `cfprefsd` sync.
- **Backups**: Versioned local snapshots in `Full` (`0700`) or `Redacted` (auth excluded, secrets masked as `<REDACTED>`) modes with SHA-256 verification, symlink preservation, selective diff restore, and automatic `pre-restore-*` safety snapshots.
- **Rulesets**: 3-layer versioned declarative ruleset (`Bundled` → `Installed Active` → `User Overrides`) with SemVer updates, diff previews, history rollback, and custom tool overrides.
- **LLM Bridge (`ai-env-mcp` + `ai-env` skill)**: Register the built-in MCP server (`8` tools, `6` resources) or install the companion `~/.agents/skills/ai-env/SKILL.md` in one click.

## Architecture

- `Sources/AIEnvCore`: Zero-dependency Swift 6 library (`Foundation` + `CryptoKit`) containing codecs (`JSONCodec`, `TOMLCodec`, `PlistCodec`), `LineDiffEngine`, `RulesetManager`, `ScannerService`, `CrossProviderComparator`, `InstructionAnalyzer`, `CLIAssessmentService`, `ConfigEditorService`, `SnapshotService`, `AIEnvMCPServer`, and `LLMIntegrationService`.
- `Sources/AIEnvApp`: Native macOS SwiftUI app powered by `@MainActor @Observable AppStore`.
- `Sources/AIEnvMCP`: Standalone stdio JSON-RPC 2.0 MCP server and `--cli` fallback binary packaged inside `AIEnv.app/Contents/MacOS/ai-env-mcp`.
- `docs/superpowers/specs/2026-12-04-ai-env-design.md`: Architecture and design specification.

## Security & Privacy Guarantees

- **Secret Redaction for LLMs**: `ai-env-mcp` and `CLIAssessmentService` mask sensitive keys/tokens via `SecretRedactor` and block reading `kind == .auth` credential files. `aienv_list_mcp_servers` returns environment key names only.
- **Safe Editing & Restore**: Syntax validation runs before atomic writes, pre-edit backups are saved in `~/.ai-env/edit-backups`, and snapshot restores verify SHA-256 checksums and create an automatic `pre-restore-*` safety snapshot first.
- See [SECURITY.md](SECURITY.md) for vulnerability reporting and full security details.

## CLI & Tests

```bash
# Run unit & integration test suite
swift test

# Build release app bundle without launching
./scripts/run.sh --no-open

# Query local AI environment as redacted JSON via CLI
./build/AIEnv.app/Contents/MacOS/ai-env-mcp --cli overview
./build/AIEnv.app/Contents/MacOS/ai-env-mcp --cli instructions
```

## Contributing & Community

- Contributions are welcome! Please read [CONTRIBUTING.md](CONTRIBUTING.md) and our [Code of Conduct](CODE_OF_CONDUCT.md).
- See [CHANGELOG.md](CHANGELOG.md) for release history.

## License

Licensed under the [MIT License](LICENSE).
