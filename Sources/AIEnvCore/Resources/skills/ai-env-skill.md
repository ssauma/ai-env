---
name: ai-env
description: "Inspect fragmented local AI configurations, compare settings/MCP/skills drift across providers (Claude, Codex, Gemini, Antigravity, Cursor, Devin, ChatGPT, LM Studio, etc.), inspect and assess per-project AI harnesses, apply goal-aligned improvements with rollback backups, and create/diff safe backup snapshots via AIEnv MCP or CLI."
---

# AIEnv Configuration Inspector

Use this skill whenever the user asks about their local AI environment, settings across multiple AI tools, MCP server mismatches/drift, broken skill symlinks, per-project AI harness structure/health/goal alignment, or backing up/diffing local AI configs.

## Preferred Access: `ai-env` MCP Server

If the `ai-env` MCP server is connected, call its tools directly (all outputs automatically redact secrets and block raw `auth` files):

1. `aienv_overview` — Start here for a complete summary: detected tools, ruleset version, MCP server count, skill/rule count, health diagnostics, and latest backup snapshot.
2. `aienv_compare_providers` — Compare providers side-by-side:
   - `scope`: `"all"` | `"settings"` | `"mcp"` | `"assets"`
   - `onlyDifferences`: `true` to focus only on mismatched/drifting items.
3. `aienv_get_tool_config` — Inspect a specific tool (e.g. `claude-code`, `codex`, `antigravity`, `cursor`, `chatgpt-desktop`, `devin`, `lm-studio`):
   - `toolId` (required), optional `itemId`, `includeVolatile` (default `false` hides noisy caches like `cachedFeatureFlags` or `NSWindow*`).
4. `aienv_list_mcp_servers` — List all MCP servers across tools, showing transport/command/url, drift/conflict status, and env key names (values stay masked).
5. `aienv_list_snapshots` / `aienv_diff_snapshot` — Inspect existing backups and compare against current local configs.
6. `aienv_create_snapshot` — Create a safety snapshot (`secretMode: "redacted"` by default, or `"full"`) before modifying any local AI config.
7. `aienv_instruction_audit` — Audit global `CLAUDE.md`, `AGENTS.md`, `GEMINI.md`, and `rules/*` for line/token counts, heading overlap across providers, redacted contents, and detected local AI CLIs.
8. `aienv_list_projects` — List discovered and manually registered projects with registration sources, detected AI tools, item/MCP counts, and error status (also exposed as resource `aienv://projects`).
9. `aienv_get_project_harness` — Inspect a project's applied harness structure (`projectPath`): instructions, MCP servers (env key names only), skills/prompts/agents, hooks/settings, user-vs-project overrides, and diagnostics.
10. `aienv_assess_project` — Run deterministic assessment (`projectPath`) across `integrity`, `security`, `mcpAndHooks`, `instructions`, `coverage`, and `goalAlignment` with redacted findings.
11. `aienv_improve_project` — Generate a goal-aligned improvement plan with redacted line diffs (`projectPath`, optional `goalSummary`), or atomically apply validated changes with rollback backup when `apply: true`.

## Fallback: `ai-env-mcp --cli`

If the `ai-env` MCP server is not registered in the current client, run the bundled CLI in JSON mode:

```bash
# Common binary locations:
#   ./build/AIEnv.app/Contents/MacOS/ai-env-mcp
#   /Applications/AIEnv.app/Contents/MacOS/ai-env-mcp

ai-env-mcp --cli overview
ai-env-mcp --cli compare --scope all --only-diff
ai-env-mcp --cli tool <toolId>
ai-env-mcp --cli mcp --only-diff
ai-env-mcp --cli instructions
ai-env-mcp --cli snapshots
ai-env-mcp --cli diff <snapshotId>
ai-env-mcp --cli projects
ai-env-mcp --cli project <path>
ai-env-mcp --cli assess-project <path>
ai-env-mcp --cli improve-project <path> [--apply]
```

## Guardrails

- Never attempt to read raw `auth` files (`~/.codex/auth.json`, `~/.lmstudio/credentials`, etc.) or bypass secret redaction.
- Always recommend or create a snapshot (`aienv_create_snapshot`) before making destructive changes to global AI configs, and preview `aienv_improve_project` (`apply: false`) before applying project harness changes (`apply: true`, which also creates a rollback batch).
- Prefer comparing providers with `aienv_compare_providers` or assessing a project with `aienv_assess_project` before proposing changes so drift and findings are surfaced accurately.
