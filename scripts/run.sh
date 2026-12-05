#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

INSTALL_TO_APPS=false
NO_OPEN=false

for arg in "$@"; do
  case "$arg" in
    --install)
      INSTALL_TO_APPS=true
      ;;
    --no-open)
      NO_OPEN=true
      ;;
    -h|--help)
      cat <<'USAGE'
Usage: ./scripts/run.sh [options]

Builds AIEnv.app (release) and launches it.

Options:
  --install   Copy built AIEnv.app into /Applications/AIEnv.app before launching
  --no-open   Build and package only without opening the GUI window
  -h, --help  Show this help
USAGE
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 1
      ;;
  esac
done

"$ROOT_DIR/scripts/build-app.sh"

TARGET_APP="$ROOT_DIR/build/AIEnv.app"
if [[ "$INSTALL_TO_APPS" == "true" ]]; then
  echo "Installing to /Applications/AIEnv.app..."
  osascript -e 'tell application id "io.github.ssauma.ai-env" to quit' >/dev/null 2>&1 || true
  sleep 0.4
  pkill -x AIEnvApp >/dev/null 2>&1 || true
  rm -rf "/Applications/AIEnv.app"
  cp -R "$TARGET_APP" "/Applications/AIEnv.app"
  TARGET_APP="/Applications/AIEnv.app"
  touch "$TARGET_APP"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$TARGET_APP" >/dev/null 2>&1 || true
fi

if [[ "$NO_OPEN" == "false" ]]; then
  echo "Launching $TARGET_APP..."
  open "$TARGET_APP"
fi
