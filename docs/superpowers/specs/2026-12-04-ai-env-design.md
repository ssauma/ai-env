# AIEnv Design Specification

**Date:** 2026-12-04
**Platform:** macOS 14+ (Native SwiftUI, Swift 6.0+)
**Goal:** Inspect, compare across providers, edit safely, backup, and restore fragmented local AI configurations from a single native macOS desktop app driven by a versioned declarative Ruleset.

---

## 1. Module Architecture

AIEnv is organized as a zero-external-dependency SwiftPM multi-target project:

- **`AIEnvCore` (Library Target)**
  - Pure, testable domain engine using only `Foundation` and `CryptoKit`.
  - Strict Swift 6 concurrency compliance: all public models conform to `Sendable` and avoid untyped `[String: Any]` dictionaries via a typed recursive `ConfigValue` enum.
  - Subsystems:
    - `ConfigValue`, `JSONCodec`, `PlistCodec`, `TOMLCodec` (+ `TOMLSectionEditor`), `LineDiffEngine`
    - `Ruleset` models & `RulesetManager` (3-layer merge, SemVer update, diff preview, history & rollback)
    - `PathUtilities` (tilde expansion/contraction, glob matching, symlink inspection without dereferencing, atomic write + `cfprefsd` sync)
    - `SecretRedactor` (key patterns + token heuristics + redacted-safe merge on restore)
    - `ScannerService` (per-item error isolation, directory child scanning, MCP extraction)
    - `CrossProviderComparator` (Settings & Models matrix, MCP Hub & Drift matrix, Skills/Rules/Hooks matrix)
    - `ConfigEditorService` (Structured/Raw load, syntax validation, diff preview, atomic save with pre-edit backup, JSON & TOML MCP CRUD/copy)
    - `SnapshotService` (Full/Redacted snapshots, SHA-256 manifest, symlink preservation, diff vs local, selective restore with automatic `pre-restore-*` safety snapshot)
- **`AIEnvApp` (macOS SwiftUI Executable Target)**
  - `@MainActor @Observable` `AppStore` delegating I/O off the main actor.
  - `NavigationSplitView` UI across 5 primary sections: `Overview`, `Compare`, `Tools`, `Backups`, `Rulesets`.
- **`AIEnvCoreTests` (XCTest Target)**
  - Comprehensive sandboxed unit & integration tests for every subsystem.
- **`scripts/build-app.sh`**
  - Builds release binary and packages `build/AIEnv.app` with `Info.plist` and `AIEnv_AIEnvCore.bundle`.

---

## 2. Declarative Ruleset & Versioning Model

Tool definitions are decoupled from application code in a 3-layer merge stack:

1. **Bundled Ruleset** (`Resources/rulesets/builtin-ruleset.json`, `schemaVersion: 1`, `rulesetVersion: "1.0.0"`)
2. **Installed Active Ruleset** (`~/.ai-env/rulesets/active.json` + timestamped `history/` snapshots + optional `pinned.json` marker when rolled back)
3. **User Overrides** (`~/.ai-env/rulesets/user-overrides.json`: `disabledToolIds`, `customTools`, `extraItemsByToolId`)

### Merge & Update Policy
- If `active.json` exists and is pinned (from rollback) or has a `SemVer >= bundled`, `active.json` is used as the base layer; otherwise the newer bundled ruleset wins.
- `UserRulesetOverrides` always applies on top so user customizations survive ruleset upgrades.
- Updates can be imported from a local JSON file or fetched from a remote URL, validated against `schemaVersion == 1`, previewed via `RulesetDiffSummary`, and rolled back via `history/`.

### Supported Formats & Initial Coverage (22 Tools)
- Formats: `json`, `toml`, `plist` (binary & XML via `PropertyListSerialization`), `yaml`, `markdown`, `text`, `directory`.
- Built-in v1.0.0 tools: Claude Code, Claude Desktop, Codex, ChatGPT Desktop, Gemini CLI, Antigravity, Devin, Cursor, Windsurf, GitHub Copilot, Kiro, Roo Code, Cline, Aider, OpenCode, Amp, Continue, Zed AI, VS Code MCP, LM Studio, Ollama, Shared `~/.agents`.

---

## 3. Cross-Provider Comparison (`CompareView`)

To directly address fragmented provider configurations:
1. **Settings & Models Matrix**: Extracts normalized fields (`model`, `reasoningEffort`, `approvalPolicy`, `sandboxMode`, `theme`, `language`, `autoUpdate`, plus global instruction file presence) across all detected tools and highlights differences.
2. **MCP Hub & Drift Matrix**: Aggregates all MCP servers across MCP-capable tools, computes a normalized config signature (`command + args + url + disabled`), flags partial coverage or config drift, and supports 1-click copy/sync and CRUD across JSON & TOML tools.
3. **Skills, Rules & Hooks Matrix**: Maps shared `~/.agents` assets and per-tool skills/rules/agents/hooks, distinguishing `.linked(target)`, `.localCopy`, `.brokenLink(target)`, and `.missing`.

---

## 4. Safe Editing, Backup & Restore

- **Editing**: Structured key-value view (with `volatileKeys` cache filter & secret masking) + Raw editor with live syntax validation, LCS line-diff preview, pre-edit mini backup, atomic write, and `defaults import` sync for `.plist` domains.
- **Snapshots (`<backupRoot>/<timestamp>-<id>/`)**:
  - `manifest.json` + `payload/`
  - `full` mode (default, `0700` directory permissions) vs `redacted` mode (skips `auth` items, replaces sensitive values with `"<REDACTED>"`).
  - Symlinks are recorded verbatim (`entryKind: symlink`, `symlinkTarget`) and never dereferenced.
  - Every payload file stores its SHA-256 digest (`CryptoKit`).
- **Restore Pipeline**:
  1. Verify SHA-256 integrity of all selected entries.
  2. Display file-by-file diff against current local files and allow selective entry checkboxes.
  3. Automatically create a `pre-restore-<timestamp>` safety snapshot of current local files before modifying anything.
  4. Apply entries atomically (preserving local secrets when restoring a `redacted` snapshot if enabled) and sync `cfprefsd` for `.plist` entries.

---

## 5. Error Isolation & Testing Strategy

- Malformed JSON/TOML/Plist files, broken symlinks, or permission errors never abort a scan or backup; each failure is isolated to its `ScannedItem` / `DiagnosticIssue` / `RestoreReport`.
- All core services accept injectable `homeDirectory` and storage URLs so `AIEnvCoreTests` runs hermetically in temporary directories without touching real user configuration files.
