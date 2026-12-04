# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

- GitHub community health standards (`LICENSE`, `CODE_OF_CONDUCT.md`, `CONTRIBUTING.md`, `SECURITY.md`, issue & PR templates)
- GitHub Actions macOS CI workflow (`swift test`, release bundle build, CLI smoke test) and Dependabot configuration

## [1.0.0] - 2026-12-05

### Added
- Native macOS SwiftUI application (`AIEnvApp`) with `Overview`, `Compare`, `Assess`, `Tools`, `Backups`, `Rulesets`, and `LLM Bridge` views.
- Zero-dependency `AIEnvCore` Swift 6 engine supporting JSON, TOML (`TOMLSectionEditor`), macOS binary/XML `.plist`, and Markdown configs.
- 3-layer versioned declarative ruleset (`builtin-ruleset.json` v1.0.0) covering 22 AI CLI agents, IDEs, desktop apps, local model runners, and `~/.agents`.
- Cross-provider comparison matrices for Settings/Models, MCP Hub & Drift (with 1-click copy), and Skills/Rules/Hooks.
- CLI-powered system assessment and instruction optimizer (`CLAUDE.md`, `AGENTS.md`, `GEMINI.md`, `rules/*`) with diff-previewed application.
- SHA-256 verified snapshot backup/restore (`Full` and `Redacted` modes), symlink preservation, and automatic `pre-restore-*` safety snapshots.
- Built-in `ai-env-mcp` stdio MCP server (8 tools, 6 resources) with `--cli` mode and companion `ai-env` agent skill.
- One-command clone, build, and run script (`./scripts/run.sh`).
