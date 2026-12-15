# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.0.1] - 2026-12-16

### Added
- Consolidated 9 fragmented sidebar sections into 5 unified workspaces (`Overview`, `Projects`, `Environment`, `Discover`, `Settings`) with full R1 stability/security hardening traceability (`docs/AUDIT_RECORD.md`).
- Added `Projects` workspace (`ProjectRegistryService`, `ProjectScopeScanner`, `HarnessAssessmentService`, `HarnessGoalInferenceService`, `HarnessImprovementService`) with project list, at-a-glance harness structure view, 6-category harness assessment, and goal-aligned improvements with `0700` atomic rollback batches across UI, MCP, and CLI.
- Added 36 official Light/Dark bundled provider PNG icons (`ProviderIconCatalog`) across all tool and provider views.
- Added GitHub community health standards (`LICENSE`, `CODE_OF_CONDUCT.md`, `CONTRIBUTING.md`, `SECURITY.md`, issue & PR templates), macOS CI workflow, and Dependabot configuration.

### Fixed & Hardened
- Surfaced fatal CLI `stdout` failures ahead of benign `stderr` warnings (`CLIProcessOutput.combinedErrorMessage`) and enriched `PATH` for macOS GUI `.app` CLI launches (`CLIAssessmentService.enrichedEnvironment`).
- Hardened AI pre-install investigation against untrusted repository prompt-injection (`<untrusted_repository_context>`, `--strict-mcp-config`, `--disable-slash-commands`, Codex `--ignore-rules` / `mcp_servers={}`, Gemini `-s`) and flagged dangerous shell install patterns (`curl|sh`, `base64|sh`, `eval`, `sudo`, `rm -rf`).
- Enabled compact portrait HD window resizing (`640×520` minimum), flexible modal sheets, adaptive grids, and responsive horizontal-to-vertical `OverviewView` KPI cards & header (`ViewThatFits`).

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
