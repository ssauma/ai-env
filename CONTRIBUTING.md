# Contributing to AIEnv

Thank you for contributing to **AIEnv**! Please read through these guidelines before submitting issues or pull requests.

## Development Setup

- **macOS 14+**
- **Xcode 16+ / Swift 6.0+** (no external SwiftPM dependencies required)

Clone, build, and run locally:

```bash
git clone https://github.com/ssauma/ai-env.git
cd ai-env
swift test
./scripts/run.sh
```

## Architecture & Coding Standards

- **`AIEnvCore`** (`Sources/AIEnvCore/`): Pure Swift 6 domain engine (`Foundation` + `CryptoKit`).
  - All public types MUST conform to `Sendable` under Swift 6 strict concurrency.
  - Never pass `[String: Any]` across concurrency boundaries; use `ConfigValue`.
  - All services performing filesystem I/O MUST accept injectable `homeDirectory` / storage URLs so tests remain hermetic in temporary directories.
  - Never expose raw credentials or `auth` files to MCP tools, CLI assessment prompts, or redacted backups.
- **`AIEnvApp`** (`Sources/AIEnvApp/`): Native SwiftUI macOS interface backed by `@MainActor @Observable AppStore`.
- **`AIEnvMCP`** (`Sources/AIEnvMCP/`): Stdio JSON-RPC 2.0 MCP server and `--cli` fallback binary.

## Adding or Updating AI Tool Rulesets

Tool definitions live in `Sources/AIEnvCore/Resources/rulesets/builtin-ruleset.json`.

When adding or updating a tool entry:
1. Keep `schemaVersion` consistent (`1`) and ensure `id` is unique lowercase kebab-case.
2. Specify accurate `detectPaths`, `items` (with `kind`, `format`, `excludePatterns`, and `volatileKeys` where caches mix with settings), and `secretRules` (`sensitiveFileKinds`, `sensitiveKeyPatterns`).
3. Add `mcpExtractors` / `summaryExtractors` when applicable so `Compare` matrices update automatically.
4. Run `swift test` (including `RulesetManagerTests`) to validate schema decoding and uniqueness.

## Pull Request Process

1. Branch from `main` (never commit directly to `main`).
2. Ensure `swift test` passes with zero failures and `./scripts/run.sh --no-open` builds cleanly.
3. Fill out `.github/pull_request_template.md` completely.
4. Maintainers review PRs for security, concurrency safety, test coverage, and merge with `--merge` to preserve commit history.
