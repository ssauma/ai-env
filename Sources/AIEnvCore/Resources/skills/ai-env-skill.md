---
name: ai-env
description: "Inspect fragmented local AI configurations, compare settings/MCP/skills drift across providers (Claude, Codex, Gemini, Antigravity, Cursor, Devin, ChatGPT, LM Studio, etc.), check diagnostics, and create/diff safe backup snapshots via AIEnv MCP or CLI."
---

# AIEnv Local AI Configuration Inspector

Use this skill whenever the user asks about their local AI environment, settings across multiple AI tools, MCP server mismatches/drift, broken skill symlinks, or backing up/diffing local AI configs.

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
7. `aienv_instruction_audit` — Audit `CLAUDE.md`, `AGENTS.md`, `GEMINI.md`, and `rules/*` for line/token counts, heading overlap across providers, redacted contents, and detected local AI CLIs.

## Fallback: `ai-env-mcp --cli`

If the `ai-env` MCP server is not registered in the current client, run the bundled CLI in read-only JSON mode:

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
```

## Guardrails

- Never attempt to read raw `auth` files (`~/.codex/auth.json`, `~/.lmstudio/credentials`, etc.) or bypass secret redaction.
- Always recommend or create a snapshot (`aienv_create_snapshot`) before making destructive changes to local AI configs.
- Prefer comparing providers with `aienv_compare_providers` before proposing changes so drift is surfaced accurately.
