#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SKILL_SRC="$ROOT_DIR/skills/ai-env/SKILL.md"
MCP_BIN="$ROOT_DIR/build/AIEnv.app/Contents/MacOS/ai-env-mcp"

if [[ ! -f "$MCP_BIN" ]]; then
  echo "ai-env-mcp not built yet. Building bundle first..."
  "$ROOT_DIR/scripts/build-app.sh"
fi

SHARED_SKILL_DIR="$HOME/.agents/skills/ai-env"
mkdir -p "$SHARED_SKILL_DIR"
cp "$SKILL_SRC" "$SHARED_SKILL_DIR/SKILL.md"
echo "Installed skill: $SHARED_SKILL_DIR/SKILL.md"

for tool_dir in ".claude" ".codex" ".cursor"; do
  if [[ -d "$HOME/$tool_dir" ]]; then
    mkdir -p "$HOME/$tool_dir/skills"
    target="$HOME/$tool_dir/skills/ai-env"
    if [[ -L "$target" ]]; then
      rm -f "$target"
    fi
    if [[ ! -e "$target" ]]; then
      ln -s "../../.agents/skills/ai-env" "$target"
      echo "Linked skill: $target -> ../../.agents/skills/ai-env"
    fi
  fi
done

cat <<EOF

MCP Server Binary:
  $MCP_BIN

Add to JSON MCP configs (~/.claude.json, ~/.cursor/mcp.json, ~/.gemini/config/mcp_config.json, Claude Desktop):
{
  "mcpServers": {
    "ai-env": {
      "command": "$MCP_BIN"
    }
  }
}

Add to Codex (~/.codex/config.toml):
[mcp_servers.ai-env]
command = "$MCP_BIN"

Or register in one click inside AIEnv.app -> LLM Bridge!
EOF
