# AIEnv

Native macOS SwiftUI desktop app (`AIEnvApp`) + built-in MCP server & CLI (`ai-env-mcp`) to inspect, compare across providers, assess & optimize instructions, safely edit, backup, and restore fragmented local AI configurations.

## Quick Start (One-Command Clone, Build & Run)

Requires **macOS 14+** and **Xcode Command Line Tools** (Swift 6.0+).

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
